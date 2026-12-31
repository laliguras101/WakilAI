"""Feature-flagged Qdrant native sparse BM25 store & helpers (companion collection).

Implements exact Okapi BM25 parity with `BM25Store`:
  1. Uses `expand_query_tokens(query)` for Nepglish legal query expansion.
  2. Stores exact BM25 term-frequency saturation & document-length normalization
     `(tf * (k1 + 1)) / (tf + k1 * (1 - b + b * dl / avgdl))` (`k1=1.5, b=0.75`)
     inside the sparse vector values, multiplied at query time by Qdrant's
     native `Modifier.IDF`.
  3. Applies exact `section_num` MatchAny boost (`+5.0`) identical to `BM25Store`.

Stays OFF by default (`BM25_BACKEND=legacy`) until parity checks confirm zero
recall/ranking regression against `BM25Store`.
"""

from __future__ import annotations

import hashlib
import logging
import threading
import uuid
from collections import Counter
from typing import Any, Sequence

from qdrant_client import QdrantClient, models

from app.config import Settings, get_settings
from app.rag.bm25_store import (
    _chunk_index_text,
    _enum_str,
    expand_query_tokens,
    extract_section_numbers,
    normalize_nepali_digits,
    tokenize_legal_text,
)
from app.rag.qdrant_store import build_qdrant_filter
from app.schemas import SearchFilter

logger = logging.getLogger(__name__)

DEFAULT_SPARSE_COLLECTION = "wakil_nepal_laws_sparse_bm25"
SPARSE_VECTOR_NAME = "bm25"
BM25_K1 = 1.5
BM25_B = 0.75
DEFAULT_AVGDL = 102.49


def _to_point_id(chunk_id: str) -> str:
    try:
        return str(uuid.UUID(str(chunk_id)))
    except ValueError:
        return str(uuid.uuid5(uuid.NAMESPACE_URL, f"wakil-point:{chunk_id}"))


def token_to_sparse_index(token: str) -> int:
    """Deterministically hash a Nepali/Nepglish token to a non-negative 31-bit int."""
    digest = hashlib.blake2b(token.encode("utf-8"), digest_size=4).digest()
    return int.from_bytes(digest, "little") & 0x7FFFFFFF


def encode_bm25_doc_tokens(
    tokens: Sequence[str],
    *,
    avgdl: float,
    k1: float = BM25_K1,
    b: float = BM25_B,
) -> models.SparseVector:
    """Encode document tokens with exact Okapi BM25 TF & length normalization."""
    clean = [t for t in tokens if t]
    if not clean:
        return models.SparseVector(indices=[], values=[])
    dl = float(len(clean))
    safe_avgdl = max(1.0, float(avgdl))
    denom_base = k1 * (1.0 - b + b * (dl / safe_avgdl))
    counts = Counter(token_to_sparse_index(t) for t in clean)
    items = sorted(counts.items())
    return models.SparseVector(
        indices=[idx for idx, _ in items],
        values=[(float(tf) * (k1 + 1.0)) / (float(tf) + denom_base) for _, tf in items],
    )


def encode_bm25_query_tokens(tokens: Sequence[str]) -> models.SparseVector:
    """Encode expanded query tokens as counts (multiplied by Qdrant Modifier.IDF)."""
    counts = Counter(token_to_sparse_index(t) for t in tokens if t)
    if not counts:
        return models.SparseVector(indices=[], values=[])
    items = sorted(counts.items())
    return models.SparseVector(
        indices=[idx for idx, _ in items],
        values=[float(cnt) for _, cnt in items],
    )


def tokenize_chunk(chunk: dict[str, Any]) -> list[str]:
    normalized = dict(chunk)
    if normalized.get("category") is not None:
        normalized["category"] = _enum_str(normalized["category"])
    if normalized.get("section_num"):
        normalized["section_num"] = normalize_nepali_digits(str(normalized["section_num"])).strip()
    return tokenize_legal_text(_chunk_index_text(normalized), remove_stopwords=True)


def ensure_sparse_collection(
    client: QdrantClient,
    collection_name: str = DEFAULT_SPARSE_COLLECTION,
) -> str:
    """Create the companion IDF-modified sparse collection + keyword payload indexes."""
    if not client.collection_exists(collection_name):
        client.create_collection(
            collection_name=collection_name,
            vectors_config={},
            sparse_vectors_config={
                SPARSE_VECTOR_NAME: models.SparseVectorParams(
                    modifier=models.Modifier.IDF,
                )
            },
        )
    for field_name in ("doc_id", "category", "act_name", "language", "section_num", "citation_label"):
        try:
            client.create_payload_index(
                collection_name=collection_name,
                field_name=field_name,
                field_schema=models.PayloadSchemaType.KEYWORD,
            )
        except Exception:
            pass
    return collection_name


def _combine_filter(
    base_filter: models.Filter | None,
    extra: models.Condition,
) -> models.Filter:
    must = list(base_filter.must) if (base_filter and base_filter.must) else []
    must.append(extra)
    return models.Filter(
        must=must,
        should=base_filter.should if base_filter else None,
        must_not=base_filter.must_not if base_filter else None,
    )


def search_sparse_bm25(
    client: QdrantClient,
    query: str,
    *,
    collection_name: str = DEFAULT_SPARSE_COLLECTION,
    limit: int = 10,
    query_filter: models.Filter | None = None,
) -> list[dict[str, Any]]:
    """Nepglish-expanded Okapi BM25 search via Qdrant sparse vectors + section boost."""
    if limit <= 0:
        return []
    query_tokens = expand_query_tokens(query)
    query_sections = set(extract_section_numbers(query))
    vec = encode_bm25_query_tokens(query_tokens)
    if not vec.indices and not query_sections:
        return []

    fetch_k = max(limit * 4, 40)
    merged: dict[str, dict[str, Any]] = {}

    if vec.indices:
        res = client.query_points(
            collection_name=collection_name,
            query=vec,
            using=SPARSE_VECTOR_NAME,
            query_filter=query_filter,
            limit=fetch_k,
            with_payload=True,
        )
        for pt in res.points or []:
            payload = dict(pt.payload or {})
            cid = str(payload.get("chunk_id") or pt.id)
            raw_sec = payload.get("section_num")
            sec_exact = False
            if query_sections and raw_sec is not None:
                sec_exact = normalize_nepali_digits(str(raw_sec)).strip() in query_sections
            score = float(pt.score or 0.0) + (5.0 if sec_exact else 0.0)
            payload["bm25_score"] = score
            payload["score"] = score
            payload["section_exact"] = sec_exact
            merged[cid] = payload

    # Mirror BM25Store exact section-number boosting even when lexical score is low.
    if query_sections:
        sec_filter = _combine_filter(
            query_filter,
            models.FieldCondition(
                key="section_num",
                match=models.MatchAny(any=sorted(query_sections)),
            ),
        )
        if vec.indices:
            sec_res = client.query_points(
                collection_name=collection_name,
                query=vec,
                using=SPARSE_VECTOR_NAME,
                query_filter=sec_filter,
                limit=max(limit * 2, 20),
                with_payload=True,
            )
            for pt in sec_res.points or []:
                payload = dict(pt.payload or {})
                cid = str(payload.get("chunk_id") or pt.id)
                score = float(pt.score or 0.0) + 5.0
                if cid not in merged or score > merged[cid]["bm25_score"]:
                    payload["bm25_score"] = score
                    payload["score"] = score
                    payload["section_exact"] = True
                    merged[cid] = payload
        else:
            sec_pts, _ = client.scroll(
                collection_name=collection_name,
                scroll_filter=sec_filter,
                limit=max(limit * 2, 20),
                with_payload=True,
                with_vectors=False,
            )
            for pt in sec_pts or []:
                payload = dict(pt.payload or {})
                cid = str(payload.get("chunk_id") or pt.id)
                payload["bm25_score"] = 5.0
                payload["score"] = 5.0
                payload["section_exact"] = True
                merged[cid] = payload

    ranked = sorted(merged.values(), key=lambda x: x["bm25_score"], reverse=True)
    return ranked[:limit]


class QdrantSparseBM25Store:
    """Drop-in Qdrant sparse BM25 replacement for `BM25Store` (zero 229 MB RAM load)."""

    def __init__(
        self,
        settings: Settings | None = None,
        *,
        client: QdrantClient | None = None,
        collection_name: str | None = None,
        avgdl: float = DEFAULT_AVGDL,
    ) -> None:
        self.settings = settings or get_settings()
        self.collection_name = (
            collection_name
            or getattr(self.settings, "qdrant_sparse_collection", None)
            or DEFAULT_SPARSE_COLLECTION
        )
        self.avgdl = float(avgdl)
        self._owns_client = client is None
        if client is not None:
            self.client = client
        elif self.settings.qdrant_url:
            self.client = QdrantClient(
                url=self.settings.qdrant_url,
                api_key=self.settings.qdrant_api_key,
                timeout=30.0,
                prefer_grpc=True,
            )
        else:
            self.settings.qdrant_path.mkdir(parents=True, exist_ok=True)
            self.client = QdrantClient(path=str(self.settings.qdrant_path))
        self._lock = threading.RLock()
        self._ready = False

    def _ensure_ready(self) -> None:
        if not self._ready:
            with self._lock:
                if not self._ready:
                    ensure_sparse_collection(self.client, self.collection_name)
                    self._ready = True

    def count_docs(self) -> int:
        try:
            if not self.client.collection_exists(self.collection_name):
                return 0
            return int(self.client.count(collection_name=self.collection_name, exact=False).count or 0)
        except Exception as exc:
            logger.debug("Sparse BM25 count_docs failed: %s", exc)
            return 0

    def upsert_chunks(self, chunks: Sequence[dict[str, Any]]) -> int:
        if not chunks:
            return 0
        self._ensure_ready()
        points: list[models.PointStruct] = []
        for raw_chunk in chunks:
            chunk = dict(raw_chunk)
            if chunk.get("category") is not None:
                chunk["category"] = _enum_str(chunk["category"])
            if chunk.get("section_num"):
                chunk["section_num"] = normalize_nepali_digits(str(chunk["section_num"])).strip()
            cid = str(chunk["chunk_id"])
            chunk["chunk_id"] = cid
            toks = tokenize_chunk(chunk)
            points.append(
                models.PointStruct(
                    id=_to_point_id(cid),
                    vector={SPARSE_VECTOR_NAME: encode_bm25_doc_tokens(toks, avgdl=self.avgdl)},
                    payload=chunk,
                )
            )
        for start in range(0, len(points), 256):
            self.client.upsert(
                collection_name=self.collection_name,
                points=points[start : start + 256],
                wait=True,
            )
        return len(points)

    def delete_by_doc_id(self, doc_id: str) -> int:
        if not doc_id or not self.client.collection_exists(self.collection_name):
            return 0
        doc_filter = models.Filter(
            must=[models.FieldCondition(key="doc_id", match=models.MatchValue(value=doc_id))]
        )
        try:
            before = int(
                self.client.count(
                    collection_name=self.collection_name,
                    count_filter=doc_filter,
                    exact=True,
                ).count
                or 0
            )
            if before == 0:
                return 0
            self.client.delete(
                collection_name=self.collection_name,
                points_selector=models.FilterSelector(filter=doc_filter),
                wait=True,
            )
            return before
        except Exception as exc:
            logger.warning("Sparse BM25 delete_by_doc_id failed for %s: %s", doc_id, exc)
            return 0

    def list_doc_chunks(self, doc_id: str, limit: int = 1000) -> list[dict[str, Any]]:
        if not doc_id or not self.client.collection_exists(self.collection_name):
            return []
        pts, _ = self.client.scroll(
            collection_name=self.collection_name,
            scroll_filter=models.Filter(
                must=[models.FieldCondition(key="doc_id", match=models.MatchValue(value=doc_id))]
            ),
            limit=limit,
            with_payload=True,
            with_vectors=False,
        )
        matches = [dict(p.payload or {}) for p in pts or []]
        matches.sort(key=lambda item: int(item.get("chunk_index", 0)))
        return matches

    def search_bm25(
        self,
        query: str,
        limit: int = 10,
        filters: SearchFilter | dict[str, Any] | None = None,
    ) -> list[dict[str, Any]]:
        if limit <= 0 or not self.client.collection_exists(self.collection_name):
            return []
        sf = (
            filters
            if (filters is None or isinstance(filters, SearchFilter))
            else SearchFilter.model_validate(filters)
        )
        q_filter = build_qdrant_filter(sf)
        query_sections = set(extract_section_numbers(query))
        if sf and sf.section_num:
            query_sections.add(normalize_nepali_digits(sf.section_num).strip())
        hits = search_sparse_bm25(
            self.client,
            query,
            collection_name=self.collection_name,
            limit=limit,
            query_filter=q_filter,
        )
        # Ensure sf.section_num also triggers the exact boost consistently.
        if sf and sf.section_num:
            target = normalize_nepali_digits(sf.section_num).strip()
            for h in hits:
                if normalize_nepali_digits(str(h.get("section_num") or "")).strip() == target:
                    h["section_exact"] = True
        return hits

    def lookup_by_citation(self, label: str, limit: int = 4) -> list[dict[str, Any]]:
        clean = (label or "").strip()
        if not clean or not self.client.collection_exists(self.collection_name):
            return []
        norm_clean = normalize_nepali_digits(clean).lower()
        target_sections = set(extract_section_numbers(norm_clean))
        try:
            pts, _ = self.client.scroll(
                collection_name=self.collection_name,
                scroll_filter=models.Filter(
                    must=[
                        models.FieldCondition(
                            key="citation_label",
                            match=models.MatchValue(value=clean),
                        )
                    ]
                ),
                limit=max(limit * 2, 8),
                with_payload=True,
                with_vectors=False,
            )
            exact = [dict(p.payload or {}) for p in pts or []]
            if exact:
                exact.sort(key=lambda c: int(c.get("chunk_index", 0)))
                return exact[:limit]
        except Exception:
            pass
        if target_sections:
            try:
                sec_filter = models.Filter(
                    must=[
                        models.FieldCondition(
                            key="section_num",
                            match=models.MatchAny(any=sorted(target_sections)),
                        )
                    ]
                )
                label_tokens = set(tokenize_legal_text(norm_clean, remove_stopwords=True))
                candidates: list[tuple[int, int, str]] = []
                offset = None
                while True:
                    pts, offset = self.client.scroll(
                        collection_name=self.collection_name,
                        scroll_filter=sec_filter,
                        limit=500,
                        offset=offset,
                        with_payload=["act_name", "citation_label", "chunk_index"],
                        with_vectors=False,
                    )
                    if not pts:
                        break
                    for p in pts:
                        meta = p.payload or {}
                        hay = normalize_nepali_digits(
                            f"{meta.get('act_name') or ''} {meta.get('citation_label') or ''}"
                        ).lower()
                        hay_tokens = set(tokenize_legal_text(hay, remove_stopwords=True))
                        overlap = len(label_tokens & hay_tokens)
                        if overlap >= 1:
                            candidates.append((overlap, -int(meta.get("chunk_index", 0)), str(p.id)))
                    if offset is None:
                        break
                if candidates:
                    candidates.sort(key=lambda t: (t[0], t[1]), reverse=True)
                    top_ids = [pid for _, _, pid in candidates[:limit]]
                    fetched = self.client.retrieve(
                        collection_name=self.collection_name,
                        ids=top_ids,
                        with_payload=True,
                        with_vectors=False,
                    )
                    by_id = {str(p.id): dict(p.payload or {}) for p in fetched or []}
                    return [by_id[pid] for pid in top_ids if pid in by_id]
            except Exception:
                pass
        return self.search_bm25(clean, limit=limit)

    def close(self) -> None:
        if self._owns_client:
            try:
                self.client.close()
            except Exception:
                pass
