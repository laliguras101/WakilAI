"""Hybrid RAG retriever combining Qdrant dense vector search, BM25 lexical search, and RRF."""

from __future__ import annotations

import asyncio
import logging
import time
from typing import Any, Sequence

from pydantic import BaseModel

from app.cache import cache_manager, normalize_cache_text, stable_cache_key
from app.config import Settings, get_settings
from app.observability import observability
from app.rag.bm25_store import BM25Store
from app.rag.embeddings import EmbeddingProvider, create_embedding_provider
from app.rag.qdrant_sparse import QdrantSparseBM25Store
from app.rag.qdrant_store import QdrantVectorStore
from app.rag.query_enhancer import (
    build_search_variants,
    detect_query_concepts,
    rerank_score,
)
from app.rag.reranker import LocalCrossEncoderReranker
from app.rag.tokenizer import (
    expand_query_tokens,
    extract_section_numbers,
    normalize_nepali_digits,
)
from app.schemas import CategoryEnum, RAGSearchResponse, RetrievedChunk, SearchFilter

logger = logging.getLogger(__name__)


def _to_chunk_dict(chunk: dict[str, Any] | BaseModel) -> dict[str, Any]:
    if isinstance(chunk, BaseModel):
        data = chunk.model_dump(mode="python")
    else:
        data = dict(chunk)

    cat = data.get("category", CategoryEnum.OTHER)
    if hasattr(cat, "value"):
        cat = cat.value
    data["category"] = str(cat or CategoryEnum.OTHER.value)

    if data.get("section_num") is not None:
        sec = normalize_nepali_digits(str(data["section_num"])).strip()
        data["section_num"] = sec or None

    data.setdefault("act_name", "")
    data.setdefault("language", "EN")
    data.setdefault("citation_label", "")
    data.setdefault("chunk_index", 0)
    data.setdefault("metadata", {})
    return data


def _to_retrieved_chunk(
    payload: dict[str, Any],
    *,
    score: float,
    dense_score: float | None,
    bm25_score: float | None,
    retrieval_sources: list[str],
) -> RetrievedChunk:
    raw_cat = payload.get("category", CategoryEnum.OTHER.value)
    try:
        category = raw_cat if isinstance(raw_cat, CategoryEnum) else CategoryEnum(str(raw_cat))
    except ValueError:
        category = CategoryEnum.OTHER

    return RetrievedChunk(
        chunk_id=str(payload["chunk_id"]),
        doc_id=str(payload["doc_id"]),
        text=str(payload["text"]),
        act_name=str(payload.get("act_name") or ""),
        category=category,
        language=str(payload.get("language") or "EN"),
        section_num=payload.get("section_num"),
        section_title=payload.get("section_title"),
        citation_label=str(payload.get("citation_label") or ""),
        page_start=payload.get("page_start"),
        page_end=payload.get("page_end"),
        chunk_index=int(payload.get("chunk_index") or 0),
        source_path=payload.get("source_path"),
        source_url=payload.get("source_url"),
        score=round(float(score), 6),
        dense_score=round(float(dense_score), 6) if dense_score is not None else None,
        bm25_score=round(float(bm25_score), 6) if bm25_score is not None else None,
        retrieval_sources=retrieval_sources,
        metadata=dict(payload.get("metadata") or {}),
    )


class HybridRetriever:
    """Coordinates dense Qdrant embeddings, BM25 lexical search, and Reciprocal Rank Fusion (RRF)."""

    def __init__(
        self,
        settings: Settings | None = None,
        *,
        embedding_provider: EmbeddingProvider | None = None,
        qdrant_store: QdrantVectorStore | None = None,
        bm25_store: BM25Store | QdrantSparseBM25Store | None = None,
        rrf_k: int = 60,
        dense_weight: float = 1.0,
        bm25_weight: float = 1.0,
        section_boost: float = 0.025,
    ) -> None:
        self.settings = settings or get_settings()
        self.settings.ensure_data_dirs()

        self.embedding_provider = embedding_provider or create_embedding_provider(self.settings)
        qdrant_provider_tag = self.settings.qdrant_provider_tag or self.embedding_provider.provider_name
        self.qdrant_store = qdrant_store or QdrantVectorStore(
            self.settings,
            embedding_provider=qdrant_provider_tag,
            dimension=self.embedding_provider.dimension,
        )
        if bm25_store is not None:
            self.bm25_store: BM25Store | QdrantSparseBM25Store = bm25_store
            self.bm25_backend = "custom"
        elif getattr(self.settings, "bm25_backend", "legacy") == "qdrant_sparse":
            self.bm25_store = QdrantSparseBM25Store(
                self.settings,
                client=self.qdrant_store.client,
                collection_name=self.settings.qdrant_sparse_collection,
            )
            self.bm25_backend = "qdrant_sparse"
        else:
            self.bm25_store = BM25Store(self.settings)
            self.bm25_backend = "legacy"
        self.cross_encoder = (
            LocalCrossEncoderReranker(model_name=self.settings.reranker_model)
            if self.settings.reranker_enabled
            else None
        )

        self.rrf_k = int(rrf_k)
        self.dense_weight = float(dense_weight)
        self.bm25_weight = float(bm25_weight)
        self.section_boost = float(section_boost)

    async def index_chunks(self, chunks: Sequence[dict[str, Any] | BaseModel]) -> int:
        """Index statutory chunks into both Qdrant (dense) and BM25 (lexical) stores."""
        if not chunks:
            return 0

        normalized = [_to_chunk_dict(c) for c in chunks]
        texts = [c["text"] for c in normalized]
        titles = [
            " - ".join(
                p for p in (str(c.get("act_name") or "").strip(), str(c.get("section_title") or "").strip()) if p
            )[:180]
            or "none"
            for c in normalized
        ]

        vectors = await self.embedding_provider.embed_documents(texts, titles=titles)
        if vectors and len(vectors[0]) != self.qdrant_store.dimension:
            self.qdrant_store.ensure_collection(dimension=len(vectors[0]))

        self.qdrant_store.upsert_chunks(normalized, vectors)
        self.bm25_store.upsert_chunks(normalized)
        return len(normalized)

    async def delete_document(self, doc_id: str) -> dict[str, Any]:
        """Delete all chunks for `doc_id` from both Qdrant and BM25."""
        qdrant_deleted = self.qdrant_store.delete_by_doc_id(doc_id)
        bm25_deleted = self.bm25_store.delete_by_doc_id(doc_id)
        return {
            "doc_id": doc_id,
            "qdrant_deleted": qdrant_deleted,
            "bm25_deleted": bm25_deleted,
            "deleted": (qdrant_deleted > 0 or bm25_deleted > 0),
        }

    async def search(
        self,
        query: str,
        top_k: int | None = None,
        filters: SearchFilter | dict[str, Any] | None = None,
        use_dense: bool = True,
        use_bm25: bool = True,
        min_score: float | None = None,
    ) -> RAGSearchResponse:
        """Run Hybrid RAG search (dense Qdrant + BM25) fused with Reciprocal Rank Fusion (k=60)."""
        started = time.perf_counter()
        limit = int(top_k or self.settings.default_top_k)
        sf = (
            filters
            if (filters is None or isinstance(filters, SearchFilter))
            else SearchFilter.model_validate(filters)
        )
        cache_key = stable_cache_key(
            "rag",
            cache_manager.corpus_version,
            self.qdrant_store.collection_name,
            normalize_cache_text(query),
            limit,
            sf.model_dump(mode="json", exclude_none=True) if sf else {},
            bool(use_dense),
            bool(use_bm25),
            min_score,
        )
        hit, cached_resp = cache_manager.rag.get(cache_key)
        if hit and isinstance(cached_resp, RAGSearchResponse):
            hit_ms = round((time.perf_counter() - started) * 1000.0, 2)
            observability.record_cache("rag", "HIT")
            observability.record_stage("rag_ms", hit_ms)
            return cached_resp.model_copy(update={"latency_ms": hit_ms, "cache_hit": True})
        observability.record_cache("rag", "MISS")

        expanded_tokens = expand_query_tokens(query)
        expansion_terms, act_hints = detect_query_concepts(query)
        query_variants = build_search_variants(query, max_variants=2)
        candidate_limit = max(limit * 5, 30)

        query_sections = set(extract_section_numbers(query))
        if sf and sf.section_num:
            query_sections.add(normalize_nepali_digits(sf.section_num).strip())

        fused: dict[str, dict[str, Any]] = {}
        run_dense = bool(use_dense and self.qdrant_store.count_points() > 0)
        run_bm25 = bool(use_bm25 and self.bm25_store.count_docs() > 0)

        async def _run_dense(variant_q: str) -> list[dict[str, Any]]:
            if not run_dense:
                return []
            try:
                query_vec = await self.embedding_provider.embed_query(variant_q)
                return await asyncio.to_thread(
                    self.qdrant_store.search_dense,
                    query_vec=query_vec,
                    limit=candidate_limit,
                    filters=sf,
                )
            except Exception as exc:
                logger.warning("Dense retrieval failed; continuing with BM25: %s", exc)
                return []

        async def _run_bm25(variant_q: str) -> list[dict[str, Any]]:
            if not run_bm25:
                return []
            return await asyncio.to_thread(
                self.bm25_store.search_bm25,
                query=variant_q,
                limit=candidate_limit,
                filters=sf,
            )

        variant_results = await asyncio.gather(
            *(
                asyncio.gather(_run_dense(variant_q), _run_bm25(variant_q))
                for variant_q in query_variants
            )
        )

        for v_idx, (dense_hits, bm25_hits) in enumerate(variant_results):
            # Give the original user phrasing full weight and the bilingual expanded variant slightly less.
            v_weight = 1.0 if v_idx == 0 else 0.72
            for rank, hit in enumerate(dense_hits, start=1):
                cid = str(hit["chunk_id"])
                entry = fused.setdefault(
                    cid,
                    {
                        "payload": hit,
                        "rrf": 0.0,
                        "dense_score": None,
                        "bm25_score": None,
                        "sources": [],
                    },
                )
                entry["rrf"] += (self.dense_weight * v_weight) / (self.rrf_k + rank)
                prev_d = entry["dense_score"]
                cur_d = hit.get("dense_score")
                if cur_d is not None and (prev_d is None or float(cur_d) > float(prev_d)):
                    entry["dense_score"] = cur_d
                if "dense" not in entry["sources"]:
                    entry["sources"].append("dense")

            for rank, hit in enumerate(bm25_hits, start=1):
                cid = str(hit["chunk_id"])
                entry = fused.setdefault(
                    cid,
                    {
                        "payload": hit,
                        "rrf": 0.0,
                        "dense_score": None,
                        "bm25_score": None,
                        "sources": [],
                    },
                )
                entry["rrf"] += (self.bm25_weight * v_weight) / (self.rrf_k + rank)
                prev_b = entry["bm25_score"]
                cur_b = hit.get("bm25_score")
                if cur_b is not None and (prev_b is None or float(cur_b) > float(prev_b)):
                    entry["bm25_score"] = cur_b
                if "bm25" not in entry["sources"]:
                    entry["sources"].append("bm25")

        # Deterministic cross-feature reranking (exact section, act hint, year, bilingual coverage, length).
        for entry in fused.values():
            sec = normalize_nepali_digits(str(entry["payload"].get("section_num") or "")).strip()
            if sec and sec in query_sections and "section_exact" not in entry["sources"]:
                entry["sources"].append("section_exact")
            entry["rrf"] = rerank_score(
                query,
                entry["payload"],
                base_rrf=entry["rrf"],
                query_sections=query_sections,
                act_hints=act_hints,
                expanded_terms=expansion_terms,
            )
            if "reranked" not in entry["sources"]:
                entry["sources"].append("reranked")

        ranked = sorted(
            fused.values(),
            key=lambda item: (
                item["rrf"],
                item["dense_score"] or 0.0,
                item["bm25_score"] or 0.0,
            ),
            reverse=True,
        )

        # Optional local GPU multilingual cross-encoder reranking on the top-N candidates.
        if self.cross_encoder is not None and ranked:
            top_n = min(len(ranked), max(limit * 3, self.settings.reranker_top_n))
            head = ranked[:top_n]
            tail = ranked[top_n:]
            neural_scores = await asyncio.to_thread(
                self.cross_encoder.score_pairs,
                query,
                [item["payload"] for item in head],
            )
            if neural_scores is not None and len(neural_scores) == len(head):
                max_rrf = max((item["rrf"] for item in head), default=1.0) or 1.0
                for item, prob in zip(head, neural_scores):
                    norm_rrf = max(0.0, min(1.0, item["rrf"] / max_rrf))
                    exact_bonus = 0.14 if "section_exact" in item["sources"] else 0.0
                    item["rrf"] = (0.72 * prob) + (0.28 * norm_rrf) + exact_bonus
                    if "neural_reranked" not in item["sources"]:
                        item["sources"].append("neural_reranked")
                head.sort(key=lambda item: item["rrf"], reverse=True)
                ranked = head + tail

        # Deduplicate near-identical text and diversify across distinct (doc_id, section_num)
        # on the first pass so multi-chunk sections don't crowd out other relevant sections.
        results: list[RetrievedChunk] = []
        overflow: list[RetrievedChunk] = []
        seen_text_keys: set[tuple[str, str]] = set()
        seen_doc_sections: set[tuple[str, str]] = set()
        for entry in ranked:
            if min_score is not None and entry["rrf"] < min_score:
                continue
            payload = entry["payload"]
            doc_id = str(payload.get("doc_id") or "")
            dedupe_key = (doc_id, str(payload.get("text") or "").strip())
            if dedupe_key in seen_text_keys:
                continue
            seen_text_keys.add(dedupe_key)
            chunk = _to_retrieved_chunk(
                payload,
                score=entry["rrf"],
                dense_score=entry["dense_score"],
                bm25_score=entry["bm25_score"],
                retrieval_sources=entry["sources"],
            )
            sec_key = (doc_id, normalize_nepali_digits(str(payload.get("section_num") or "")).strip())
            if sec_key[1] and sec_key in seen_doc_sections:
                overflow.append(chunk)
                continue
            if sec_key[1]:
                seen_doc_sections.add(sec_key)
            results.append(chunk)
            if len(results) >= limit:
                break
        if len(results) < limit and overflow:
            results.extend(overflow[: limit - len(results)])

        latency_ms = round((time.perf_counter() - started) * 1000.0, 2)
        observability.record_stage("rag_ms", latency_ms)
        response = RAGSearchResponse(
            query=query,
            expanded_tokens=expanded_tokens,
            results=results,
            total_results=len(results),
            embedding_provider=self.embedding_provider.provider_name,
            latency_ms=latency_ms,
            cache_hit=False,
        )
        cache_manager.rag.set(cache_key, response)
        return response

    def get_stats(self) -> dict[str, Any]:
        """Return health & index statistics for Qdrant, BM25, and active embeddings."""
        return {
            "qdrant_connected": True,
            "qdrant_mode": self.qdrant_store.mode,
            "qdrant_collection": self.qdrant_store.collection_name,
            "qdrant_points": self.qdrant_store.count_points(),
            "bm25_backend": self.bm25_backend,
            "bm25_docs": self.bm25_store.count_docs(),
            "embedding_provider": self.embedding_provider.provider_name,
            "embedding_model": self.embedding_provider.model_name,
            "embedding_dim": self.embedding_provider.dimension,
            "embedding_is_fallback": self.embedding_provider.is_fallback,
        }

    def count(self) -> int:
        """Return the active indexed chunk count (max of Qdrant and BM25 counts)."""
        return max(self.qdrant_store.count_points(), self.bm25_store.count_docs())

    def close(self) -> None:
        """Close Qdrant store cleanly."""
        self.qdrant_store.close()

    async def aclose(self) -> None:
        """Async close wrapper for FastAPI lifespan shutdown."""
        self.close()
