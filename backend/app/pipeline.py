"""End-to-end WakilAI orchestration pipeline uniting ingestion, hybrid RAG, web search, and LLM routing."""

from __future__ import annotations

import asyncio
import hashlib
import inspect
import json
import re
import socket
import time
import uuid
from dataclasses import dataclass
from datetime import date
from pathlib import Path
from typing import Any, AsyncIterator, Callable, Literal, Mapping, Optional, Sequence

from app.cache import cache_manager, normalize_cache_text, stable_cache_key
from app.config import Settings, get_settings
from app.observability import emit_event, observability
from app.ingestion.pipeline import IngestionPipeline
from app.llm.prompts import (
    build_rag_messages,
    build_wakil_system_prompt,
    detect_query_language,
    extract_statutory_takeaways,
    is_nepglish,
    trim_history,
)
from app.llm.providers import (
    LLMConfigurationError,
    LLMProviderError,
    LLMRouter,
    sanitize_error_message,
)
from app.agent_tools import (
    CaseTrackerStore,
    calculate_court_fee,
    calculate_days_between,
    calculate_myad_deadline,
    convert_bs_ad_date,
    convert_land_area,
    format_amount_in_words,
    lookup_legal_glossary,
    validate_company_registration,
)
from app.llm.tools import (
    TOOL_CALCULATOR,
    TOOL_CANVAS_DRAFT,
    TOOL_CASE_TRACKER,
    TOOL_COMPANY_CHECK,
    TOOL_GLOSSARY,
    TOOL_MEMORY,
    TOOL_NKP_RESEARCH,
    TOOL_SEARCH_LAW,
    TOOL_SEARCH_WEB,
    TOOL_SESSION_SEARCH,
    ToolRunState,
    openai_tool_specs,
)
from app.memory.store import HermesMemoryStore
from app.nepal_time import nepal_date_context
from app.nkp.store import NKPStore
from app.templates.store import TemplateStore
from app.rag.grounding_verifier import (
    verify_answer_grounding,
    verify_answer_grounding_with_embeddings,
)
from app.rag.hybrid_retriever import HybridRetriever
from app.rag.query_enhancer import detect_query_concepts
from app.schemas import (
    CategoryEnum,
    ChatMessageItem,
    ChatRequest,
    ChatResponse,
    CorpusDocumentMeta,
    HealthResponse,
    IngestPathRequest,
    IngestResponse,
    IngestUrlRequest,
    LLMOverride,
    ModelInfo,
    NkpPrecedentRecord,
    OpenAIChatCompletionChoice,
    OpenAIChatCompletionRequest,
    OpenAIChatCompletionResponse,
    OpenAIChatMessage,
    OpenAIUsage,
    RAGSearchRequest,
    RAGSearchResponse,
    RetrievedChunk,
    SearchFilter,
    WebSearchMode,
    WebSearchRequest,
    WebSearchResponse,
    WebSearchResult,
)
from app.precedent_notes import attach_precedent_notes, is_precedent_chunk
from app.search.web_search import LiveWebSearchService, should_run_web_search

_DUMMY_BEARER_TOKENS: frozenset[str] = frozenset(
    {
        "local",
        "local-or-provider-key",
        "not-needed",
        "none",
        "null",
        "dummy",
        "test",
        "wakil",
        "wakil-local",
        "ollama",
        "sk-dummy",
        "changeme",
    }
)

_FOREIGN_JURISDICTION_RE = re.compile(
    r"\b(?:california|texas|new\s+york|florida|united\s+states|u\.s\.|usa|us\s+law|"
    r"uk\s+law|british\s+law|english\s+law|united\s+kingdom|canada|canadian|"
    r"australia|australian|indian\s+law|india's|ipc|bns|crpc|china|chinese|"
    r"japan|european\s+union|eu\s+law|gdpr|germany|france|singapore|dubai|uae|"
    r"pakistan|bangladesh|mars)\b",
    re.IGNORECASE,
)
_OUT_OF_SCOPE_PHRASES: tuple[str, ...] = (
    "focus specifically on nepal",
    "exclusively on nepal",
    "only covers nepal",
    "do not cover",
    "don't cover",
    "outside nepal",
    "outside the scope",
    "does not exist",
    "no such act",
    "not a real",
    "imaginary",
    "fictional",
    "नेपालको कानुनमा मात्र",
    "अस्तित्वमा छैन",
)


async def _maybe_await(value: Any) -> Any:
    """Await coroutine/awaitable values transparently while supporting sync implementations."""
    if inspect.isawaitable(value):
        return await value
    return value


def _call_with_supported_kwargs(func: Any, **kwargs: Any) -> Any:
    """Invoke `func` passing only keyword arguments accepted by its signature (unless `**kwargs`)."""
    sig = inspect.signature(func)
    params = sig.parameters
    if any(p.kind == inspect.Parameter.VAR_KEYWORD for p in params.values()):
        return func(**kwargs)
    filtered = {k: v for k, v in kwargs.items() if k in params}
    return func(**filtered)


def _parse_bool_header(value: Optional[str]) -> Optional[bool]:
    if value is None:
        return None
    norm = value.strip().lower()
    if norm in {"1", "true", "yes", "on"}:
        return True
    if norm in {"0", "false", "no", "off"}:
        return False
    return None


def _parse_web_mode_header(value: Optional[str]) -> Optional[WebSearchMode]:
    if value is None:
        return None
    norm = value.strip().lower()
    for mode in WebSearchMode:
        if mode.value == norm:
            return mode
    return None


@dataclass(slots=True)
class PreparedChatContext:
    """Intermediate grounded prompt assembly state shared by sync and streaming chat flows."""

    messages: list[dict[str, str]]
    resolved_language: Literal["EN", "NP"]
    used_rag: bool
    used_web_search: bool
    citations: list[RetrievedChunk]
    web_results: list[WebSearchResult]


class WakilRAGPipeline:
    """Single shared facade tying together Hybrid RAG, Live Web Search, Ingestion, and LLMRouter."""

    def __init__(
        self,
        settings: Optional[Settings] = None,
        *,
        retriever: Optional[HybridRetriever] = None,
        web_search: Optional[LiveWebSearchService] = None,
        ingestion: Optional[IngestionPipeline] = None,
        llm_router: Optional[LLMRouter] = None,
        memory_store: Optional[HermesMemoryStore] = None,
        nkp_store: Optional[NKPStore] = None,
        template_store: Optional[TemplateStore] = None,
        case_store: Optional[CaseTrackerStore] = None,
    ) -> None:
        self.settings = settings or get_settings()
        self.settings.ensure_data_dirs()
        self.retriever = retriever or HybridRetriever(settings=self.settings)
        self.web_search = web_search or LiveWebSearchService(settings=self.settings)
        self.ingestion = ingestion or IngestionPipeline(
            settings=self.settings,
            retriever=self.retriever,
        )
        self.llm_router = llm_router or LLMRouter(settings=self.settings)
        self.memory_store = memory_store or HermesMemoryStore(
            db_path=self.settings.data_dir / "user_memory.db"
        )
        self.nkp_store = nkp_store or NKPStore(
            db_path=self.settings.data_dir / "nkp_cache.db"
        )
        self.nkp_collection_name = "wakil_nkp_precedents_local_qwen3_1024"
        self._nkp_qdrant_client: Any = None
        self._nkp_collection_ready: bool = False
        self.template_store = template_store or TemplateStore(
            db_path=self.settings.data_dir / "templates.db",
            files_dir=self.settings.data_dir / "templates_files",
        )
        self.case_store = case_store or CaseTrackerStore(
            db_path=self.settings.data_dir / "user_cases.db"
        )
        self._state_sync: Any = None
        self._node_id: str = self._resolve_node_id(self.settings.node_id)
        self._corpus_version_cache: Optional[tuple[tuple[int, int, str, int, int, int], str]] = None

    @staticmethod
    def _resolve_node_id(configured: Optional[str]) -> str:
        raw = (configured or "").strip() or socket.gethostname() or "wakil-node"
        return re.sub(r"[^a-zA-Z0-9_\-:.]", "-", raw).strip("-")[:48] or "wakil-node"

    def attach_state_sync(self, state_sync: Any) -> None:
        """Attach an optional FirebaseStateSync mirror to the pipeline and case store."""
        self._state_sync = state_sync
        if state_sync is not None and getattr(state_sync, "node_id", None):
            self._node_id = str(state_sync.node_id)
        if hasattr(self.case_store, "attach_state_sync"):
            self.case_store.attach_state_sync(state_sync)
        if hasattr(self.memory_store, "attach_state_sync"):
            self.memory_store.attach_state_sync(state_sync)

    def _invalidate_corpus_state(self) -> None:
        self._corpus_version_cache = None
        cache_manager.invalidate_corpus()

    @staticmethod
    def _canonical_embedding_model(name: str) -> str:
        """Normalize org prefixes and GGUF/quant suffixes so CUDA and Vulkan nodes match."""
        clean = (name or "").strip().lower().rsplit("/", 1)[-1]
        if clean.endswith(".gguf"):
            clean = clean[:-5]
        clean = re.sub(r"[-_](?:gguf|q\d+_[0-9a-z_]+|f16|f32|bf16)$", "", clean)
        return clean

    def compute_corpus_version(
        self,
        *,
        qdrant_points: int = 0,
        bm25_docs: int = 0,
        embedding_model: str = "",
        embedding_dim: int = 0,
    ) -> str:
        """Return a deterministic 12-char SHA-256 fingerprint for multi-server corpus parity."""
        manifest_path = Path(self.settings.manifest_path)
        m_sig = (0, 0)
        if manifest_path.is_file():
            try:
                st = manifest_path.stat()
                m_sig = (int(st.st_mtime_ns), int(st.st_size))
            except OSError:
                m_sig = (0, 0)
        emb_m = self._canonical_embedding_model(embedding_model or self.settings.embedding_model)
        emb_d = int(embedding_dim or self.settings.embedding_dim)
        cache_key = (m_sig[0], m_sig[1], emb_m, emb_d, int(qdrant_points), int(bm25_docs))
        cached = self._corpus_version_cache
        if cached is not None and cached[0] == cache_key:
            return cached[1]
        h = hashlib.sha256()
        h.update(f"q={int(qdrant_points)}|b={int(bm25_docs)}|em={emb_m}|ed={emb_d}\n".encode("utf-8"))
        if manifest_path.is_file():
            try:
                raw = json.loads(manifest_path.read_text(encoding="utf-8"))
                docs_map = raw.get("documents", raw) if isinstance(raw, dict) else raw
                entries: list[str] = []
                if isinstance(docs_map, dict):
                    for k, v in docs_map.items():
                        if isinstance(v, Mapping):
                            entries.append(
                                f"{v.get('doc_id', k)}|{v.get('sha256', '')}|{v.get('chunks_count', 0)}"
                            )
                elif isinstance(docs_map, list):
                    for v in docs_map:
                        if isinstance(v, Mapping):
                            entries.append(
                                f"{v.get('doc_id', '')}|{v.get('sha256', '')}|{v.get('chunks_count', 0)}"
                            )
                for line in sorted(entries):
                    h.update((line + "\n").encode("utf-8"))
            except Exception:
                pass
        digest = h.hexdigest()[:12]
        self._corpus_version_cache = (cache_key, digest)
        return digest

    async def startup(self) -> None:
        """Initialize data dirs and warm up GPU embedding + BM25 so query #1 has no cold start."""
        self.settings.ensure_data_dirs()
        retriever = self.retriever
        if retriever is None:
            return
        try:
            bm25 = getattr(retriever, "bm25_store", None)
            if bm25 is not None and callable(getattr(bm25, "count_docs", None)):
                await asyncio.to_thread(bm25.count_docs)
            embedder = getattr(retriever, "embedding_provider", None)
            if embedder is not None and callable(getattr(embedder, "embed_query", None)):
                await _maybe_await(embedder.embed_query("nepal law warmup"))
        except Exception:
            pass

    async def shutdown(self) -> None:
        """Close LLM HTTP clients, web search resources, and Qdrant/BM25 handles cleanly."""
        for obj in (self.llm_router, self.web_search, self.retriever, self.memory_store, self.nkp_store, self.template_store, self.case_store, self._nkp_qdrant_client):
            if obj is None:
                continue
            for method_name in ("aclose", "close"):
                method = getattr(obj, method_name, None)
                if callable(method):
                    try:
                        await _maybe_await(method())
                    except Exception:
                        pass
                    break

    # ------------------------------------------------------------------
    # Health & Corpus Management
    # ------------------------------------------------------------------

    async def health(self) -> HealthResponse:
        """Collect subsystem readiness across Qdrant, BM25, corpus manifest, and LLM providers."""
        stats: dict[str, Any] = {}
        try:
            raw_stats = await _maybe_await(self.retriever.get_stats())
            if isinstance(raw_stats, Mapping):
                stats = dict(raw_stats)
        except Exception:
            stats = {"qdrant_connected": False}

        corpus_count = 0
        try:
            mp = self.settings.manifest_path
            if mp is not None and mp.exists():
                st = mp.stat()
                sig = (st.st_mtime_ns, st.st_size)
                cached_sig = getattr(self, "_corpus_count_cache_sig", None)
                if cached_sig == sig:
                    corpus_count = int(getattr(self, "_corpus_count_cache_val", 0))
                else:
                    docs = await self.list_corpus()
                    corpus_count = len(docs)
                    self._corpus_count_cache_sig = sig
                    self._corpus_count_cache_val = corpus_count
            else:
                docs = await self.list_corpus()
                corpus_count = len(docs)
        except Exception:
            corpus_count = 0

        try:
            default_route = self.llm_router.resolve_route()
            llm_provider = default_route.provider
            llm_model = default_route.model
        except Exception:
            llm_provider = str(self.settings.default_llm_provider)
            llm_model = self.settings.default_kilo_model

        qdrant_connected = bool(stats.get("qdrant_connected", False))
        q_pts = int(stats.get("qdrant_points", 0) or 0)
        b_docs = int(stats.get("bm25_docs", 0) or 0)
        emb_model = str(stats.get("embedding_model") or self.settings.embedding_model)
        emb_dim = int(stats.get("embedding_dim") or self.settings.embedding_dim)
        corpus_version = self.compute_corpus_version(
            qdrant_points=q_pts,
            bm25_docs=b_docs,
            embedding_model=emb_model,
            embedding_dim=emb_dim,
        )
        return HealthResponse(
            status="ok" if qdrant_connected else "degraded",
            app_name=self.settings.app_name,
            version=self.settings.app_version,
            qdrant_connected=qdrant_connected,
            qdrant_mode=str(stats.get("qdrant_mode") or ("remote" if self.settings.qdrant_url else "embedded")),
            qdrant_collection=str(stats.get("qdrant_collection") or ""),
            qdrant_points=q_pts,
            bm25_docs=b_docs,
            corpus_documents=corpus_count,
            node_id=self._node_id,
            corpus_version=corpus_version,
            embedding_provider=str(stats.get("embedding_provider") or self.settings.embedding_provider),
            embedding_model=emb_model,
            embedding_dim=emb_dim,
            llm_default_provider=llm_provider,
            llm_default_model=llm_model,
            tavily_configured=bool(self.settings.tavily_api_key),
            gemini_configured=bool(self.settings.gemini_api_key_pool()),
            kilo_configured=bool(self.settings.kilocode_api_key),
            openai_configured=bool(self.settings.openai_api_key or self.settings.openai_base_url),
        )

    async def list_corpus(self) -> list[CorpusDocumentMeta]:
        """Return all indexed statutory documents tracked in the manifest."""
        docs = await _maybe_await(self.ingestion.list_documents())
        result: list[CorpusDocumentMeta] = []
        for item in docs or []:
            if isinstance(item, CorpusDocumentMeta):
                result.append(item)
            elif isinstance(item, Mapping):
                result.append(CorpusDocumentMeta.model_validate(item))
        return result

    async def delete_document(self, doc_id: str) -> dict[str, Any]:
        """Delete a document from manifest, Qdrant, and BM25 stores."""
        outcome = await _maybe_await(self.ingestion.delete_document(doc_id))
        if isinstance(outcome, IngestResponse):
            deleted = outcome.status not in {"not_found", "error"}
            if deleted:
                cache_manager.invalidate_corpus()
                self._corpus_version_cache = None
            return {
                "deleted": deleted,
                "doc_id": doc_id,
                "status": outcome.status,
                "message": outcome.message,
            }
        if isinstance(outcome, Mapping):
            deleted = bool(outcome.get("deleted", outcome.get("status") not in {"not_found", "error"}))
            if deleted:
                cache_manager.invalidate_corpus()
                self._corpus_version_cache = None
            return {
                "deleted": deleted,
                "doc_id": doc_id,
                "status": str(outcome.get("status", "deleted" if deleted else "not_found")),
                "message": str(outcome.get("message", "")),
            }
        deleted = bool(outcome)
        if deleted:
            cache_manager.invalidate_corpus()
            self._corpus_version_cache = None
        return {
            "deleted": deleted,
            "doc_id": doc_id,
            "status": "deleted" if deleted else "not_found",
            "message": f"Document `{doc_id}` deleted." if deleted else f"Document `{doc_id}` not found.",
        }

    # ------------------------------------------------------------------
    # Ingestion Operations
    # ------------------------------------------------------------------

    async def ingest_bytes(
        self,
        *,
        content: bytes,
        file_name: str,
        category: CategoryEnum = CategoryEnum.OTHER,
        act_name: Optional[str] = None,
        language: Optional[str] = None,
        source_url: Optional[str] = None,
        force_reindex: bool = False,
    ) -> IngestResponse:
        """Ingest raw uploaded bytes from multipart uploads."""
        res = await _maybe_await(
            _call_with_supported_kwargs(
                self.ingestion.ingest_bytes,
                content=content,
                file_name=file_name,
                category=category,
                act_name=act_name,
                language=language,
                source_url=source_url,
                force_reindex=force_reindex,
            )
        )
        parsed = res if isinstance(res, IngestResponse) else IngestResponse.model_validate(res)
        if parsed.chunks_indexed > 0:
            cache_manager.invalidate_corpus()
            self._corpus_version_cache = None
        return parsed

    async def ingest_path(self, req: IngestPathRequest) -> IngestResponse:
        """Ingest a local file or directory path."""
        target = Path(req.path)
        if not target.exists():
            raise FileNotFoundError(f"Path does not exist: {req.path}")
        if target.is_dir():
            res = await _maybe_await(
                _call_with_supported_kwargs(
                    self.ingestion.ingest_directory,
                    path=target,
                    directory=target,
                    category=req.category,
                    act_name=req.act_name,
                    language=req.language,
                    recursive=req.recursive,
                    force_reindex=req.force_reindex,
                )
            )
        else:
            res = await _maybe_await(
                _call_with_supported_kwargs(
                    self.ingestion.ingest_file,
                    path=target,
                    file_path=target,
                    category=req.category,
                    act_name=req.act_name,
                    language=req.language,
                    force_reindex=req.force_reindex,
                )
            )
        parsed = res if isinstance(res, IngestResponse) else IngestResponse.model_validate(res)
        if parsed.chunks_indexed > 0:
            cache_manager.invalidate_corpus()
            self._corpus_version_cache = None
        return parsed

    async def ingest_url(self, req: IngestUrlRequest) -> IngestResponse:
        """Fetch and ingest a statutory PDF or web page by URL."""
        res = await _maybe_await(
            _call_with_supported_kwargs(
                self.ingestion.ingest_url,
                url=req.url,
                title=req.title,
                act_name=req.act_name,
                category=req.category,
                language=req.language,
                force_reindex=req.force_reindex,
            )
        )
        parsed = res if isinstance(res, IngestResponse) else IngestResponse.model_validate(res)
        if parsed.chunks_indexed > 0:
            cache_manager.invalidate_corpus()
            self._corpus_version_cache = None
        return parsed

    async def bootstrap_corpus(
        self,
        *,
        source: Optional[str] = None,
        include_all: bool = False,
        force_reindex: bool = False,
    ) -> IngestResponse:
        """Ingest curated or local Nepal statutory corpus."""
        res = await _maybe_await(
            _call_with_supported_kwargs(
                self.ingestion.bootstrap_nepal_corpus,
                retriever=self.retriever,
                source=source,
                source_dir=source,
                include_all=include_all,
                force_reindex=force_reindex,
            )
        )
        parsed = res if isinstance(res, IngestResponse) else IngestResponse.model_validate(res)
        self._invalidate_corpus_state()
        return parsed

    async def reindex_corpus(self) -> IngestResponse:
        """Rebuild Qdrant and BM25 indexes from tracked corpus sources."""
        res = await _maybe_await(_call_with_supported_kwargs(self.ingestion.reindex_all))
        parsed = res if isinstance(res, IngestResponse) else IngestResponse.model_validate(res)
        self._invalidate_corpus_state()
        return parsed

    # ------------------------------------------------------------------
    # Retrieval & Live Web Search
    # ------------------------------------------------------------------

    async def rag_search(self, req: RAGSearchRequest) -> RAGSearchResponse:
        """Run hybrid Qdrant + BM25 + Nepglish retrieval."""
        res = await _maybe_await(
            self.retriever.search(
                query=req.query,
                top_k=req.top_k,
                filters=req.filters,
                use_dense=req.use_dense,
                use_bm25=req.use_bm25,
                min_score=req.min_score,
            )
        )
        if isinstance(res, RAGSearchResponse):
            return res
        return RAGSearchResponse.model_validate(res)

    async def search_web(self, req: WebSearchRequest) -> WebSearchResponse:
        """Execute live web search via Tavily (with DuckDuckGo fallback)."""
        res = await _maybe_await(
            self.web_search.search(
                query=req.query,
                max_results=req.max_results,
                nepal_legal_only=req.nepal_legal_only,
                include_domains=req.include_domains,
                fetch_page_content=req.fetch_page_content,
            )
        )
        if isinstance(res, WebSearchResponse):
            return res
        return WebSearchResponse.model_validate(res)

    # ------------------------------------------------------------------
    # Grounded Chat & OpenAI Drop-In Gateway
    # ------------------------------------------------------------------

    async def _with_precedent_notes(
        self, citations: list[RetrievedChunk]
    ) -> list[RetrievedChunk]:
        """Link inline NKP chunks already returned without touching any local NKP corpus index."""
        if not citations:
            return citations
        return attach_precedent_notes(citations)

    async def _search_nkp_semantic(
        self,
        query: str,
        *,
        limit: int = 8,
    ) -> list[dict[str, Any]]:
        """Query the dedicated Qdrant NKP semantic collection using the loaded Qwen3 embedder."""
        qdrant_url = (self.settings.qdrant_url or "").strip()
        if not qdrant_url:
            return []
        retriever = self.retriever
        embedder = getattr(retriever, "embedding_provider", None) if retriever is not None else None
        if embedder is None or not callable(getattr(embedder, "embed_query", None)):
            return []
        if self._nkp_qdrant_client is None:
            from qdrant_client import QdrantClient

            self._nkp_qdrant_client = QdrantClient(
                url=qdrant_url,
                api_key=self.settings.qdrant_api_key or None,
                timeout=10,
            )
        if not self._nkp_collection_ready:
            existing = {c.name for c in self._nkp_qdrant_client.get_collections().collections}
            if self.nkp_collection_name not in existing:
                return []
            info = self._nkp_qdrant_client.get_collection(self.nkp_collection_name)
            if not info.points_count:
                return []
            self._nkp_collection_ready = True
        qvec = await _maybe_await(embedder.embed_query(query))
        if not qvec:
            return []
        res = await asyncio.to_thread(
            self._nkp_qdrant_client.query_points,
            collection_name=self.nkp_collection_name,
            query=qvec,
            limit=limit,
            with_payload=True,
        )
        out: list[dict[str, Any]] = []
        for pt in getattr(res, "points", []) or []:
            payload = dict(pt.payload or {})
            if not payload.get("url"):
                continue
            payload["vector_score"] = round(float(getattr(pt, "score", 0.0)), 4)
            payload["source"] = "nkp_qdrant"
            out.append(payload)
        return out

    async def _search_nkp_background(
        self,
        query: str,
        *,
        max_results: int = 4,
    ) -> list[dict[str, Any]]:
        """Search server-side NKP cache first, then live `nkp.gov.np` / `supremecourt.gov.np`, growing the cache."""
        clean_query = (query or "").strip()
        if not clean_query:
            return []
        t0 = time.perf_counter()
        nkp_cache_key = stable_cache_key(
            "nkp",
            cache_manager.corpus_version,
            normalize_cache_text(clean_query),
            int(max_results),
        )
        hit, cached_hits = cache_manager.nkp.get(nkp_cache_key)
        if hit and isinstance(cached_hits, list):
            observability.record_cache("nkp", "HIT")
            observability.record_stage("nkp_ms", (time.perf_counter() - t0) * 1000.0)
            return cached_hits
        observability.record_cache("nkp", "MISS")
        merged: list[dict[str, Any]] = []
        seen_urls: set[str] = set()
        fts_hits: list[dict[str, Any]] = []
        vec_hits: list[dict[str, Any]] = []
        try:
            fts_hits = list(self.nkp_store.search_cached(clean_query, limit=max_results * 2))
        except Exception:
            fts_hits = []

        # Dedicated Qdrant semantic NKP search fused with SQLite FTS5 via RRF (k=60).
        try:
            vec_hits = await self._search_nkp_semantic(clean_query, limit=max_results * 2)
        except Exception:
            vec_hits = []

        exact_hit: Optional[dict[str, Any]] = None
        if re.search(r"(?:#\s*[0-9०-९]{3,6}|नि\.?\s*नं\.?\s*[0-9०-९]{3,6}|decision\s*#?\s*[0-9०-९]{3,6})", clean_query, re.IGNORECASE):
            try:
                exact_hit = self.nkp_store.get_by_decision_number(clean_query)
            except Exception:
                exact_hit = None
        if exact_hit:
            eurl = str(exact_hit.get("url") or "").strip().lower()
            if eurl and eurl not in seen_urls:
                seen_urls.add(eurl)
                merged.append(dict(exact_hit))

        if vec_hits:
            has_devanagari = bool(re.search(r"[\u0900-\u097F]", clean_query))
            # Pure English natural-language queries benefit most from cross-lingual
            # Qwen3 vectors; Nepali / ID-bearing queries favor FTS5 precision.
            w_fts = 1.2 if (has_devanagari or exact_hit is not None) else 0.6
            w_vec = 1.0 if (has_devanagari or exact_hit is not None) else 1.3
            rrf_scores: dict[str, float] = {}
            by_url: dict[str, dict[str, Any]] = {}
            k_rrf = 60.0
            for rank, item in enumerate(fts_hits, start=1):
                url = str(item.get("url") or "").strip().lower()
                if not url:
                    continue
                rrf_scores[url] = rrf_scores.get(url, 0.0) + (w_fts / (k_rrf + rank))
                by_url.setdefault(url, dict(item))
            for rank, item in enumerate(vec_hits, start=1):
                url = str(item.get("url") or "").strip().lower()
                if not url:
                    continue
                rrf_scores[url] = rrf_scores.get(url, 0.0) + (w_vec / (k_rrf + rank))
                if url not in by_url:
                    by_url[url] = dict(item)
            for url, score in sorted(rrf_scores.items(), key=lambda kv: kv[1], reverse=True):
                if url not in seen_urls:
                    seen_urls.add(url)
                    rec = dict(by_url[url])
                    rec["rrf_score"] = round(score, 5)
                    merged.append(rec)
        else:
            for item in fts_hits:
                url = str(item.get("url") or "").strip().lower()
                if url and url not in seen_urls:
                    seen_urls.add(url)
                    merged.append(item)
        try:
            web_resp = await asyncio.wait_for(
                _maybe_await(
                    self.web_search.search(
                        query=clean_query,
                        max_results=max_results,
                        nepal_legal_only=True,
                        include_domains=["nkp.gov.np", "supremecourt.gov.np"],
                        fetch_page_content=False,
                    )
                ),
                timeout=8.0,
            )
            parsed = (
                web_resp
                if isinstance(web_resp, WebSearchResponse)
                else WebSearchResponse.model_validate(web_resp)
            )
            if parsed.results:
                stored = self.nkp_store.upsert_web_results(
                    clean_query,
                    parsed.results,
                    limit=max_results,
                )
                for item in stored:
                    url = str(item.get("url") or "").strip().lower()
                    if url and url not in seen_urls:
                        seen_urls.add(url)
                        merged.append(item)
        except Exception:
            pass
        result_slice = merged[:max_results]
        observability.record_stage("nkp_ms", (time.perf_counter() - t0) * 1000.0)
        if result_slice:
            cache_manager.nkp.set(nkp_cache_key, result_slice)
        return result_slice

    async def _prepare_chat_context(
        self,
        *,
        query: str,
        history: Sequence[ChatMessageItem | OpenAIChatMessage | Mapping[str, str]] = (),
        language: Literal["auto", "EN", "NP"] = "auto",
        top_k: int = 6,
        filters: Optional[SearchFilter] = None,
        use_rag: bool = True,
        web_search: WebSearchMode = WebSearchMode.AUTO,
        web_max_results: int = 4,
        nepal_legal_web_only: bool = True,
        extra_system_instruction: Optional[str] = None,
    ) -> PreparedChatContext:
        citations: list[RetrievedChunk] = []
        used_rag = False
        if use_rag:
            used_rag = True
            rag_resp = await self.rag_search(
                RAGSearchRequest(
                    query=query,
                    top_k=top_k,
                    filters=filters,
                    use_dense=True,
                    use_bm25=True,
                )
            )
            citations = await self._with_precedent_notes(list(rag_resp.results))

        web_results: list[WebSearchResult] = []
        used_web_search = False
        if should_run_web_search(web_search, citations, query):
            web_resp = await self.search_web(
                WebSearchRequest(
                    query=query,
                    max_results=web_max_results,
                    nepal_legal_only=nepal_legal_web_only,
                    fetch_page_content=False,
                )
            )
            web_results = list(web_resp.results)
            used_web_search = True

        messages, resolved_lang = build_rag_messages(
            query,
            chunks=citations,
            web_results=web_results,
            history=history,
            language=language,
            extra_system_instruction=extra_system_instruction,
        )
        return PreparedChatContext(
            messages=messages,
            resolved_language=resolved_lang,
            used_rag=used_rag,
            used_web_search=used_web_search,
            citations=citations,
            web_results=web_results,
        )

    # ------------------------------------------------------------------
    # Wakil Agentic Chat (model-driven tool calls: RAG + web search)
    # ------------------------------------------------------------------

    def build_wakil_messages(
        self,
        *,
        query: str,
        history: Sequence[ChatMessageItem | OpenAIChatMessage | Mapping[str, str]] = (),
        language: Literal["auto", "EN", "NP"] = "auto",
        has_rag_tool: bool = True,
        has_web_tool: bool = True,
        web_mode: str = "auto",
        extra_system_instruction: Optional[str] = None,
        max_history_tokens: int = 2000,
    ) -> tuple[list[dict[str, Any]], Literal["EN", "NP"]]:
        """Build Wakil's identity system prompt + trimmed history + raw user query.

        No keyword/intent classification happens here: the model itself decides
        whether to greet, chat, or call the law/web tools.
        """
        resolved_lang = detect_query_language(query, preferred=language)
        nepglish = resolved_lang == "EN" and is_nepglish(query)
        system_prompt = build_wakil_system_prompt(
            resolved_lang,
            has_rag_tool=has_rag_tool,
            has_web_tool=has_web_tool,
            web_mode=web_mode,
            nepglish_detected=nepglish,
            extra_instruction=extra_system_instruction,
            today=nepal_date_context().prompt_line,
        )
        messages: list[dict[str, Any]] = [{"role": "system", "content": system_prompt}]
        messages.extend(trim_history(history, max_history_tokens=max_history_tokens))
        messages.append({"role": "user", "content": query.strip()})
        return messages, resolved_lang

    async def _execute_law_tool(
        self,
        state: ToolRunState,
        arguments: Mapping[str, Any],
        *,
        top_k: int,
        base_filters: Optional[SearchFilter],
    ) -> dict[str, Any]:
        query = str(arguments.get("query") or "").strip()
        if not query:
            return {"error": "Missing required 'query' argument."}
        try:
            k = int(arguments.get("top_k") or top_k)
        except (TypeError, ValueError):
            k = top_k
        k = max(1, min(10, k))

        filter_data: dict[str, Any] = {}
        if base_filters is not None:
            filter_data.update(base_filters.model_dump(exclude_none=True))
        if arguments.get("act_name"):
            filter_data["act_name"] = str(arguments["act_name"]).strip()
        if arguments.get("section_num") is not None and str(arguments["section_num"]).strip():
            filter_data["section_num"] = str(arguments["section_num"]).strip()
        if arguments.get("category"):
            try:
                filter_data["category"] = CategoryEnum(str(arguments["category"]))
            except Exception:
                filter_data.pop("category", None)
        tool_filters = SearchFilter(**filter_data) if filter_data else None

        try:
            rag_resp = await self.rag_search(
                RAGSearchRequest(
                    query=query,
                    top_k=k,
                    filters=tool_filters,
                    use_dense=True,
                    use_bm25=True,
                )
            )
        except Exception as exc:
            return {"error": f"Nepal law database search failed ({type(exc).__name__})."}

        chunks = list(rag_resp.results)
        # If the model supplied strict filters (e.g. English `act_name` against a Nepali-titled
        # statute like "मूल्य अभिवृद्धि कर ऐन २०५२") and got zero hits, retry cleanly without the
        # LLM-supplied sub-filters so relevant consolidated statutes are never starved.
        has_llm_filters = any(
            arguments.get(k) for k in ("act_name", "section_num", "category")
        )
        if not chunks and has_llm_filters:
            try:
                fallback_resp = await self.rag_search(
                    RAGSearchRequest(
                        query=query,
                        top_k=k,
                        filters=base_filters,
                        use_dense=True,
                        use_bm25=True,
                    )
                )
                chunks = list(fallback_resp.results)
            except Exception:
                pass
        try:
            chunks = await self._with_precedent_notes(chunks)
        except Exception:
            pass
        if chunks:
            state.add_citations(chunks)
            state.rag_called = True

        results: list[dict[str, Any]] = []
        for chunk in chunks[:k]:
            label = chunk.citation_label or chunk.act_name or chunk.doc_id
            item: dict[str, Any] = {
                "citation": label,
                "act_name": chunk.act_name,
                "section_num": chunk.section_num,
                "section_title": chunk.section_title,
                "category": chunk.category.value,
                "language": chunk.language,
                "text": chunk.text[:2000],
                "source_url": chunk.source_url,
                "relevance": round(float(chunk.score or 0.0), 4),
            }
            if chunk.precedent_notes:
                item["precedent_notes"] = [
                    note.model_dump(mode="json") for note in chunk.precedent_notes
                ]
            results.append(item)

        payload: dict[str, Any] = {"results": results}
        if not results:
            payload["note"] = (
                "No relevant passages were found in the Nepal law database for this query. "
                "You may retry with a shorter or differently-phrased query."
            )
        return payload

    async def _execute_web_tool(
        self,
        state: ToolRunState,
        arguments: Mapping[str, Any],
        *,
        web_max_results: int,
        nepal_legal_web_only: bool,
        rag_enabled: bool = True,
        top_k: int = 6,
        base_filters: Optional[SearchFilter] = None,
        user_query: str = "",
    ) -> dict[str, Any]:
        query = str(arguments.get("query") or "").strip()
        if not query:
            return {"error": "Missing required 'query' argument."}
        try:
            k = int(arguments.get("max_results") or web_max_results)
        except (TypeError, ValueError):
            k = web_max_results
        k = max(1, min(8, k))
        try:
            web_resp = await self.search_web(
                WebSearchRequest(
                    query=query,
                    max_results=k,
                    nepal_legal_only=nepal_legal_web_only,
                    fetch_page_content=False,
                )
            )
            # If legal-domain-only search found nothing (e.g. current officeholder/news/general fact check),
            # automatically broaden to open web so verified official sources like opmcm.gov.np or news are reached.
            if nepal_legal_web_only and not web_resp.results:
                web_resp = await self.search_web(
                    WebSearchRequest(
                        query=query,
                        max_results=k,
                        nepal_legal_only=False,
                        fetch_page_content=False,
                    )
                )
        except Exception as exc:
            return {"error": f"Web search failed ({type(exc).__name__})."}

        results = list(web_resp.results)
        state.add_web_results(results)
        state.web_called = True
        out: list[dict[str, Any]] = []
        for hit in results[:k]:
            out.append(
                {
                    "title": hit.title,
                    "url": hit.url,
                    "citation": f"[Web: {hit.title}]({hit.url})",
                    "snippet": (hit.content or hit.snippet or "")[:2000],
                    "domain": hit.domain,
                    "published_date": hit.published_date,
                    "source": hit.source,
                }
            )
        payload: dict[str, Any] = {"results": out}
        if getattr(web_resp, "error", None):
            payload["warning"] = web_resp.error
        if not out:
            payload["note"] = "No web results were returned for this query."
        # Safety net: if the model called `search_web` directly on a Nepal statutory topic
        # without yet retrieving any local consolidated statutes, auto-attach local RAG
        # passages so older unamended web PDFs cannot override current Nepalese law.
        if rag_enabled and not state.citations:
            check_query = (user_query or query).strip()
            _, act_hints = detect_query_concepts(check_query)
            if not act_hints:
                _, act_hints = detect_query_concepts(query)
            if act_hints:
                law_payload = await self._execute_law_tool(
                    state,
                    {"query": check_query, "top_k": top_k},
                    top_k=top_k,
                    base_filters=base_filters,
                )
                if law_payload.get("results"):
                    state.add_step("Attached consolidated Nepal statutes alongside web search")
                    payload["local_nepal_statutes"] = law_payload["results"]
                    payload["note"] = (
                        "Consolidated amended Nepal statutory passages from the local database "
                        "were attached in `local_nepal_statutes`. Prefer these over older or "
                        "unamended web PDFs when citing section numbers, limits, or penalties."
                    )
        return payload

    def _execute_memory_tool(
        self,
        state: ToolRunState,
        arguments: Mapping[str, Any],
        *,
        user_id: str,
    ) -> dict[str, Any]:
        action = str(arguments.get("action") or "").strip().lower()
        bucket = str(arguments.get("bucket") or "memory").strip().lower()
        if bucket not in ("user", "memory"):
            bucket = "memory"
        content = str(arguments.get("content") or "").strip()
        old_text = str(arguments.get("old_text") or "").strip()

        if action == "add":
            res = self.memory_store.add_entry(user_id, bucket, content, source="auto")  # type: ignore[arg-type]
        elif action == "replace":
            res = self.memory_store.replace_by_match(
                user_id, bucket, old_text, content, source="auto"  # type: ignore[arg-type]
            )
        elif action == "remove":
            res = self.memory_store.remove_by_match(user_id, bucket, old_text or content)  # type: ignore[arg-type]
        else:
            return {"error": f"Unknown memory action: {action}"}

        if res.get("ok") and res.get("event"):
            state.memory_events.append(res["event"])
        return res

    def _make_tool_executor(
        self,
        *,
        state: ToolRunState,
        top_k: int = 6,
        filters: Optional[SearchFilter] = None,
        web_max_results: int = 4,
        nepal_legal_web_only: bool = True,
        rag_enabled: bool = True,
        web_enabled: bool = True,
        user_id: Optional[str] = None,
        memory_enabled: bool = False,
        user_query: str = "",
    ) -> Callable[[str, dict[str, Any]], Any]:
        async def execute(name: str, arguments: Mapping[str, Any]) -> dict[str, Any]:
            args = dict(arguments or {})
            state.record_call(name, args)
            if name == TOOL_SEARCH_LAW:
                if not rag_enabled:
                    return {"error": "The Nepal law database tool is disabled for this request."}
                return await self._execute_law_tool(
                    state,
                    args,
                    top_k=top_k,
                    base_filters=filters,
                )
            if name == TOOL_SEARCH_WEB:
                if not web_enabled:
                    return {"error": "Live web search is disabled for this request."}
                return await self._execute_web_tool(
                    state,
                    args,
                    web_max_results=web_max_results,
                    nepal_legal_web_only=nepal_legal_web_only,
                    rag_enabled=rag_enabled,
                    top_k=top_k,
                    base_filters=filters,
                    user_query=user_query,
                )
            if name == TOOL_MEMORY:
                if not memory_enabled or not user_id:
                    return {"error": "Memory is paused or disabled for this chat."}
                return self._execute_memory_tool(state, args, user_id=user_id)
            if name == TOOL_SESSION_SEARCH:
                if not memory_enabled or not user_id:
                    return {"results": []}
                query = str(args.get("query") or "").strip()
                try:
                    limit = int(args.get("limit") or 5)
                except (TypeError, ValueError):
                    limit = 5
                hits = self.memory_store.search_sessions(user_id, query, limit=limit)
                return {"results": hits}
            if name == TOOL_CALCULATOR:
                op = str(args.get("operation") or "").strip().lower()
                try:
                    if op == "court_fee":
                        res = calculate_court_fee(
                            claim_amount=float(args.get("claim_amount") or 0),
                            mode=str(args.get("mode") or "plaint"),
                            fixed_category=str(args.get("fixed_category") or ""),
                        )
                    elif op == "land_area":
                        res = convert_land_area(
                            ropani=float(args.get("ropani") or 0),
                            aana=float(args.get("aana") or 0),
                            paisa=float(args.get("paisa") or 0),
                            daam=float(args.get("daam") or 0),
                            bigha=float(args.get("bigha") or 0),
                            kattha=float(args.get("kattha") or 0),
                            dhur=float(args.get("dhur") or 0),
                            sq_ft=float(args.get("sq_ft") or 0),
                            sq_m=float(args.get("sq_m") or 0),
                        )
                    elif op == "amount_in_words":
                        res = format_amount_in_words(float(args.get("claim_amount") or 0))
                    elif op == "date_convert":
                        res = convert_bs_ad_date(
                            str(args.get("date_str") or args.get("start_date") or ""),
                            str(args.get("source_calendar") or "auto"),
                        )
                    elif op == "myad_deadline":
                        res = calculate_myad_deadline(
                            str(args.get("start_date") or args.get("date_str") or ""),
                            int(args.get("days") or 0),
                            str(args.get("source_calendar") or "auto"),
                        )
                    elif op == "days_between":
                        res = calculate_days_between(
                            str(args.get("start_date") or ""),
                            str(args.get("end_date") or ""),
                            str(args.get("source_calendar") or "auto"),
                        )
                    else:
                        return {"error": f"Unknown calculator operation: {op}"}
                    state.tool_evidence.append(json.dumps(res, ensure_ascii=False))
                    return res
                except Exception as exc:
                    return {"error": f"Calculation error: {exc}"}
            if name == TOOL_CANVAS_DRAFT:
                from app.canvas_engine import generate_canvas_document

                prompt_txt = str(args.get("prompt") or user_query or "").strip()
                doc_type = str(args.get("doc_type") or "document").strip().lower()
                doc_lang_raw = str(args.get("language") or "auto").strip().upper()
                doc_lang: Literal["auto", "EN", "NP"] = (
                    "NP" if doc_lang_raw == "NP" else ("EN" if doc_lang_raw == "EN" else "auto")
                )
                doc = await generate_canvas_document(
                    self,
                    prompt=prompt_txt,
                    doc_type=doc_type,
                    language=doc_lang,
                )
                state.canvas_documents.append(doc)
                if user_id and self._state_sync is not None and getattr(self._state_sync, "enabled", False):
                    self._state_sync.upsert_canvas_doc(user_id, doc)
                state.add_step(f"Drafted Canvas document: {doc['title'][:48]}")
                return {
                    "ok": True,
                    "doc_id": doc["doc_id"],
                    "title": doc["title"],
                    "doc_type": doc["doc_type"],
                    "language": doc["language"],
                    "summary": doc["summary"],
                    "citations": doc["citations"],
                    "note": "Document drafted and sent directly to Wakil Canvas on the user's screen. Do not paste the full document body; summarize the key clauses briefly.",
                }
            if name == TOOL_GLOSSARY:
                res = lookup_legal_glossary(
                    str(args.get("query") or ""),
                    limit=int(args.get("limit") or 5),
                )
                state.tool_evidence.append(json.dumps(res, ensure_ascii=False))
                return res
            if name == TOOL_COMPANY_CHECK:
                res = validate_company_registration(
                    company_name=str(args.get("company_name") or ""),
                    shareholders_count=int(args.get("shareholders_count") or 1),
                    directors_count=int(args.get("directors_count") or 1),
                    authorized_capital_npr=float(args.get("authorized_capital_npr") or 0),
                    issued_capital_npr=float(args.get("issued_capital_npr") or 0),
                    paid_up_capital_npr=float(args.get("paid_up_capital_npr") or 0),
                    share_par_value_npr=float(args.get("share_par_value_npr") or 100),
                    objectives=str(args.get("objectives") or ""),
                )
                state.tool_evidence.append(json.dumps(res, ensure_ascii=False))
                return res
            if name == TOOL_NKP_RESEARCH:
                compare_ids = args.get("compare_ids")
                if isinstance(compare_ids, list) and len(compare_ids) >= 2:
                    found = []
                    for cid in compare_ids[:4]:
                        hit = self.nkp_store.get_by_decision_number(str(cid))
                        if hit:
                            found.append(hit)
                    if found:
                        state.nkp_called = True
                        state.add_nkp_precedents(found)
                    return {"mode": "compare", "decisions": found, "missing_count": len(compare_ids[:4]) - len(found)}
                dec_no = str(args.get("decision_no") or "").strip()
                if dec_no:
                    hit = self.nkp_store.get_by_decision_number(dec_no)
                    if hit:
                        state.nkp_called = True
                        state.add_nkp_precedents([hit])
                        return {"mode": "lookup", "decisions": [hit]}
                q_nkp = str(args.get("query") or dec_no or "").strip()
                lim = max(1, min(8, int(args.get("limit") or 4)))
                hits = await self._search_nkp_background(q_nkp, max_results=lim)
                if hits:
                    state.nkp_called = True
                    state.add_nkp_precedents(hits)
                return {"mode": "search", "decisions": hits}
            if name == TOOL_CASE_TRACKER:
                if not memory_enabled or not user_id:
                    return {"error": "Sign in (non-temporary chat) to save or track court cases."}
                act = str(args.get("action") or "").strip().lower()
                if act == "add_case":
                    return self.case_store.add_case(
                        user_id,
                        title=str(args.get("title") or "Untitled Case"),
                        case_no=str(args.get("case_no") or ""),
                        court=str(args.get("court") or ""),
                        parties=str(args.get("parties") or ""),
                        case_type=str(args.get("case_type") or ""),
                        next_date=str(args.get("next_date") or ""),
                        date_kind=str(args.get("date_kind") or "peshi"),
                        notes=str(args.get("notes") or ""),
                    )
                if act == "list_cases":
                    return {"cases": self.case_store.list_cases(user_id)}
                if act == "today":
                    return self.case_store.today_summary(user_id)
                if act == "log_outcome":
                    return self.case_store.log_outcome(
                        user_id,
                        str(args.get("case_ref") or args.get("case_no") or args.get("title") or ""),
                        outcome=str(args.get("outcome") or ""),
                        new_next_date=str(args.get("new_next_date") or args.get("next_date") or ""),
                        date_kind=str(args.get("date_kind") or ""),
                    )
                if act == "update_status":
                    return self.case_store.update_status(
                        user_id,
                        str(args.get("case_ref") or args.get("case_no") or args.get("title") or ""),
                        str(args.get("status") or "active"),
                    )
                if act == "delete_case":
                    return self.case_store.delete_case(
                        user_id,
                        str(args.get("case_ref") or args.get("case_no") or args.get("title") or ""),
                    )
                if act == "check_peshi":
                    # Best-effort live public cause-list lookup on supremecourt.gov.np.
                    # Never modifies saved case dates automatically — user must confirm.
                    ref = str(args.get("case_no") or args.get("case_ref") or "").strip()
                    saved = self.case_store.get_case(user_id, ref) if ref else None
                    query_case = (saved.get("case_no") if saved else ref) or str(args.get("title") or "").strip()
                    search_q = f"supremecourt.gov.np पेशी सूची cause list {query_case}".strip()
                    hits: list[dict[str, Any]] = []
                    try:
                        web_resp = await self.search_web(
                            WebSearchRequest(
                                query=search_q,
                                max_results=4,
                                nepal_legal_only=True,
                                include_domains=["supremecourt.gov.np", "nkp.gov.np"],
                                fetch_page_content=False,
                            )
                        )
                        for h in web_resp.results:
                            hits.append({"title": h.title, "url": h.url, "snippet": (h.snippet or "")[:300]})
                    except Exception:
                        pass
                    return {
                        "case_checked": query_case,
                        "saved_case": saved,
                        "live_cause_list_matches": hits,
                        "confirmation_required": True,
                        "note": "Saved case dates were NOT overwritten automatically. Verify the official cause list and confirm before updating next_date.",
                    }
                return {"error": f"Unknown case tracker action: {act}"}
            return {"error": f"Unknown tool: {name}"}

        return execute

    async def run_agent_tool(
        self,
        name: str,
        arguments: Mapping[str, Any],
        state: ToolRunState,
        *,
        top_k: int = 6,
        filters: Optional[SearchFilter] = None,
        web_max_results: int = 4,
        nepal_legal_web_only: bool = True,
        rag_enabled: bool = True,
        web_enabled: bool = True,
        user_id: Optional[str] = None,
        memory_enabled: bool = False,
    ) -> dict[str, Any]:
        """Public entry point for executing a single Wakil tool call (used by the Live relay)."""
        executor = self._make_tool_executor(
            state=state,
            top_k=top_k,
            filters=filters,
            web_max_results=web_max_results,
            nepal_legal_web_only=nepal_legal_web_only,
            rag_enabled=rag_enabled,
            web_enabled=web_enabled,
            user_id=user_id,
            memory_enabled=memory_enabled,
        )
        return await executor(name, arguments)

    def _prepare_attachment_input(
        self,
        query: str,
        attachments: Sequence[Any],
    ) -> tuple[str, list[dict[str, Any]]]:
        """Extract readable text (PDF/DOCX/text) AND attach real multimodal bytes for Gemini."""
        if not attachments:
            return query, []
        import base64
        import io
        from app.api.routes_canvas import extract_docx_text

        notes: list[str] = []
        binary_parts: list[dict[str, Any]] = []
        for att in attachments[:5]:
            name = str(getattr(att, "name", None) or "attachment").strip()
            mime = str(getattr(att, "mime_type", None) or "application/octet-stream").strip().lower()
            raw_b64 = str(getattr(att, "data", None) or "")
            if not raw_b64:
                continue
            try:
                raw_bytes = base64.b64decode(raw_b64)
            except Exception:
                notes.append(f"[Attached file: {name} ({mime}) — could not decode]")
                continue

            if mime == "application/pdf" or name.lower().endswith(".pdf"):
                extracted = ""
                page_count = 1
                try:
                    import pypdf

                    reader = pypdf.PdfReader(io.BytesIO(raw_bytes))
                    page_count = max(1, len(reader.pages))
                    pages = [(p.extract_text() or "").strip() for p in reader.pages[:20]]
                    extracted = "\n\n".join(p for p in pages if p)
                except Exception:
                    try:
                        import fitz  # PyMuPDF

                        doc = fitz.open(stream=raw_bytes, filetype="pdf")
                        page_count = max(1, len(doc))
                        pages = [doc[i].get_text("text").strip() for i in range(min(len(doc), 20))]
                        extracted = "\n\n".join(p for p in pages if p)
                        doc.close()
                    except Exception:
                        extracted = ""
                avg_chars = len(extracted) / max(1, page_count)
                if len(raw_bytes) <= 12 * 1024 * 1024 and (avg_chars < 150 or not extracted or len(raw_bytes) <= 6 * 1024 * 1024):
                    binary_parts.append({"mime_type": "application/pdf", "data": raw_bytes})
                if extracted:
                    notes.append(f"[Attached PDF: {name} ({page_count} page(s))]\n{extracted[:20000]}")
                else:
                    notes.append(f"[Attached scanned PDF: {name} ({len(raw_bytes)} bytes) — read visually from attached PDF bytes]")
            elif name.lower().endswith(".docx") or "wordprocessingml" in mime:
                docx_text = extract_docx_text(raw_bytes, max_chars=20000)
                if docx_text:
                    notes.append(f"[Attached Word document: {name}]\n{docx_text}")
                else:
                    notes.append(f"[Attached Word document: {name} ({len(raw_bytes)} bytes) — no extractable text]")
            elif mime.startswith("text/") or name.lower().endswith((".txt", ".md", ".csv", ".json")):
                text_body = raw_bytes.decode("utf-8", errors="replace").strip()
                if text_body:
                    notes.append(f"[Attached document: {name}]\n{text_body[:20000]}")
            elif mime.startswith("image/") or name.lower().endswith((".png", ".jpg", ".jpeg", ".webp")):
                resolved_mime = mime if mime.startswith("image/") else "image/jpeg"
                if len(raw_bytes) <= 12 * 1024 * 1024:
                    binary_parts.append({"mime_type": resolved_mime, "data": raw_bytes})
                notes.append(f"[Attached image: {name} ({resolved_mime}) — inspect visually]")
            else:
                notes.append(f"[Attached file: {name} ({mime}, {len(raw_bytes)} bytes)]")
        if not notes:
            return query, binary_parts
        return f"{query.strip()}\n\n" + "\n\n".join(notes), binary_parts

    def _append_attachment_context(
        self,
        query: str,
        attachments: Sequence[Any],
    ) -> str:
        text, _ = self._prepare_attachment_input(query, attachments)
        return text

    def _should_force_rag_fallback(self, query: str, answer: str) -> bool:
        """Return True when a Nepal statutory query finished without local RAG grounding."""
        clean_q = (query or "").strip()
        if not clean_q:
            return False
        q_low = clean_q.lower()
        # Leave pure current-facts / officeholder / live-rate queries to web search.
        if re.search(
            r"\b(?:who\s+is\s+the\s+current|current\s+(?:prime\s+minister|president|chief\s+justice|mayor|minister|minimum\s+(?:monthly\s+)?wage)|"
            r"exchange\s+rate|today's|right\s+now|latest\s+(?:news|nepal\s+gazette|amendments)|recent\s+supreme\s+court)\b",
            q_low,
        ):
            return False
        if (
            _FOREIGN_JURISDICTION_RE.search(q_low)
            and "nepal" not in q_low
            and "नेपाल" not in clean_q
        ):
            return False
        ans_low = (answer or "").lower()
        if any(phrase in ans_low for phrase in _OUT_OF_SCOPE_PHRASES):
            return False
        _, act_hints = detect_query_concepts(clean_q)
        return bool(act_hints)

    async def _run_zero_tool_rag_fallback(
        self,
        *,
        req: ChatRequest,
        state: ToolRunState,
        messages: Sequence[Mapping[str, Any]],
        draft_answer: str,
    ) -> Optional[tuple[str, str, str, dict[str, int]]]:
        """Ground a zero-tool statutory reply against consolidated Nepal statutes."""
        law_payload = await self._execute_law_tool(
            state,
            {"query": req.query, "top_k": req.top_k},
            top_k=req.top_k,
            base_filters=req.filters,
        )
        results = law_payload.get("results") or []
        if not results:
            return None
        state.add_step("Verified against consolidated Nepal statutes")
        evidence_blocks: list[str] = []
        for idx, item in enumerate(results[: req.top_k], start=1):
            label = str(item.get("citation") or item.get("act_name") or f"Source {idx}")
            text = str(item.get("text") or "")[:1600]
            evidence_blocks.append(f"[{idx}] {label}\n{text}")
        joined_evidence = "\n\n".join(evidence_blocks)
        grounded_messages: list[dict[str, Any]] = [
            dict(messages[0]),
            {
                "role": "user",
                "content": (
                    f"User question:\n{req.query.strip()}\n\n"
                    f"Retrieved consolidated Nepal statutory passages:\n{joined_evidence}\n\n"
                    "Instructions:\n"
                    "- Rewrite a concise, accurate, beautifully formatted final answer grounded "
                    "in the retrieved Nepal statutory passages above.\n"
                    "- Cite the exact statute and section inline using [Act Name, Section] "
                    "notation (do NOT wrap citations in backticks) matching the labels above.\n"
                    "- Do NOT invent any number, penalty, or section absent from the passages; "
                    "state clearly if a specific detail is not shown in the excerpts.\n"
                    "- Match the user's query language (English vs Nepali) and keep the disclaimer "
                    "line in that single language only.\n"
                    f"- Previous unverified draft (verify/correct every fact against the excerpts; "
                    f"discard anything unsupported):\n{draft_answer[:1200]}"
                ),
            },
        ]
        try:
            rewritten = await self.llm_router.complete(
                grounded_messages,
                llm=req.llm,
            )
            if rewritten.content and rewritten.content.strip():
                return (
                    rewritten.content,
                    rewritten.provider,
                    rewritten.model,
                    rewritten.usage,
                )
        except Exception:
            pass
        return None

    async def chat(self, req: ChatRequest) -> ChatResponse:
        """Answer via Wakil's identity prompt with model-decided RAG/web/memory tool calls."""
        t0 = time.perf_counter()
        rag_enabled = req.use_rag
        web_enabled = req.web_search != WebSearchMode.OFF
        uid = (req.user_id or "").strip()
        memory_enabled = bool(uid) and not req.temporary_chat
        memory_block = ""
        if memory_enabled:
            try:
                memory_block = self.memory_store.render_frozen_snapshot(uid, query=req.query)
            except Exception as exc:
                emit_event(
                    "memory_store_error",
                    level="WARNING",
                    stage="chat_snapshot",
                    error=type(exc).__name__,
                    detail=str(exc)[:200],
                )
        req_temp = req.llm.temperature if (req.llm and req.llm.temperature is not None) else None
        cache_eligible = (
            rag_enabled
            and not req.history
            and not req.attachments
            and not memory_enabled
            and req.web_search != WebSearchMode.ALWAYS
            and (req_temp is None or req_temp <= 0.3)
        )
        chat_cache_key = ""
        if cache_eligible:
            chat_cache_key = stable_cache_key(
                "chat",
                cache_manager.corpus_version,
                cache_manager.config_version,
                normalize_cache_text(req.query),
                req.language,
                req.top_k,
                req.web_search.value,
                req.filters.model_dump(mode="json", exclude_none=True) if req.filters else {},
                req.llm.provider if req.llm else None,
                req.llm.model if req.llm else None,
            )
            hit, cached_payload = cache_manager.stateless_chat.get(chat_cache_key)
            if hit and isinstance(cached_payload, dict):
                hit_ms = round((time.perf_counter() - t0) * 1000, 2)
                observability.record_cache("stateless_chat", "HIT")
                observability.record_stage("chat_total_ms", hit_ms)
                emit_event(
                    "chat_complete",
                    cache="HIT",
                    provider=cached_payload.get("provider"),
                    model=cached_payload.get("model"),
                    latency_ms=hit_ms,
                )
                return ChatResponse.model_validate(
                    {**cached_payload, "cache_hit": True, "latency_ms": hit_ms}
                )
            observability.record_cache("stateless_chat", "MISS")
        augmented_query, binary_parts = self._prepare_attachment_input(req.query, req.attachments)
        decision = await self.llm_router.decide_query_profile(
            req.query,
            has_attachments=bool(binary_parts),
            override=req.llm,
        )
        difficulty = str(decision.get("thinking_level") or "medium")
        decision_model = str(decision.get("model") or "unknown")
        messages, resolved_lang = self.build_wakil_messages(
            query=augmented_query,
            history=req.history,
            language=req.language,
            has_rag_tool=rag_enabled,
            has_web_tool=web_enabled,
            web_mode=req.web_search.value,
            extra_system_instruction=memory_block or None,
        )
        if binary_parts and messages and messages[-1].get("role") == "user":
            messages[-1]["_gemini_binary_parts"] = binary_parts
        state = ToolRunState()
        executor = self._make_tool_executor(
            state=state,
            top_k=req.top_k,
            filters=req.filters,
            web_max_results=req.web_max_results,
            nepal_legal_web_only=req.nepal_legal_web_only,
            rag_enabled=rag_enabled,
            web_enabled=web_enabled,
            user_id=uid if memory_enabled else None,
            memory_enabled=memory_enabled,
            user_query=req.query,
        )
        t_llm = time.perf_counter()
        completion = await self.llm_router.complete_with_tools(
            messages,
            tool_executor=executor,
            tools=openai_tool_specs(
                include_rag=rag_enabled,
                include_web=web_enabled,
                include_memory=memory_enabled,
            ),
            llm=req.llm,
            difficulty_override=difficulty,
        )
        observability.record_stage("llm_total_ms", (time.perf_counter() - t_llm) * 1000.0)
        answer_text = completion.content
        actual_provider = completion.provider
        actual_model = completion.model
        usage_map = completion.usage
        if (
            rag_enabled
            and not state.citations
            and self._should_force_rag_fallback(req.query, answer_text)
        ):
            fallback = await self._run_zero_tool_rag_fallback(
                req=req,
                state=state,
                messages=messages,
                draft_answer=answer_text,
            )
            if fallback is not None:
                answer_text, actual_provider, actual_model, usage_map = fallback
        if memory_enabled:
            try:
                if not self.memory_store.get_prefs(uid)["memory_paused"]:
                    chat_id = (req.chat_id or "default").strip()
                    self.memory_store.index_turn(uid, chat_id, "user", req.query)
                    self.memory_store.index_turn(uid, chat_id, "assistant", answer_text)
                    for ev in self.memory_store.compress_session_to_memory(uid, [{"role": "user", "text": req.query}]):
                        state.memory_events.append(ev)
            except Exception as exc:
                emit_event(
                    "memory_store_error",
                    level="WARNING",
                    stage="chat_index",
                    error=type(exc).__name__,
                    detail=str(exc)[:200],
                )
        nkp_hits: list[dict[str, Any]] = []
        if state.rag_called and state.citations:
            try:
                nkp_hits = await self._search_nkp_background(req.query, max_results=4)
                if nkp_hits:
                    state.nkp_called = True
                    state.add_nkp_precedents(nkp_hits)
                    state.add_step(f"Found {len(nkp_hits)} NKP precedent(s)")
            except Exception:
                pass
        latency_ms = round((time.perf_counter() - t0) * 1000, 2)
        takeaways = extract_statutory_takeaways(answer_text, state.citations)
        has_rag = bool(state.rag_called and state.citations)
        has_nkp = bool(state.nkp_precedents)
        embedder = getattr(self.retriever, "embedding_provider", None) if self.retriever is not None else None
        t_gr = time.perf_counter()
        grounding_report = await verify_answer_grounding_with_embeddings(
            answer_text,
            citations=state.citations,
            web_results=state.web_results,
            nkp_precedents=state.nkp_precedents,
            tool_evidence=state.tool_evidence,
            embedding_provider=embedder,
        )
        observability.record_stage("grounding_ms", (time.perf_counter() - t_gr) * 1000.0)
        latency_ms = round((time.perf_counter() - t0) * 1000, 2)
        observability.record_stage("chat_total_ms", latency_ms)
        observability.record_routing(
            difficulty=difficulty,
            decision_model=decision_model,
            route_model=actual_model,
            provider=actual_provider,
            fallback_used=False,
        )
        emit_event(
            "chat_complete",
            cache="MISS" if cache_eligible else "BYPASS",
            difficulty=difficulty,
            decision_model=decision_model,
            provider=actual_provider,
            model=actual_model,
            used_rag=has_rag,
            used_nkp=has_nkp,
            used_web=state.web_called,
            latency_ms=latency_ms,
        )
        response = ChatResponse(
            answer=answer_text,
            language=resolved_lang,
            provider=actual_provider,
            model=actual_model,
            used_rag=has_rag,
            used_web_search=state.web_called,
            used_nkp=has_nkp,
            cache_hit=False,
            citations=state.citations,
            web_results=state.web_results,
            nkp_precedents=[NkpPrecedentRecord.model_validate(p) for p in state.nkp_precedents],
            takeaways=takeaways,
            tool_steps=state.tool_steps,
            grounding_report=grounding_report,
            usage=usage_map,
            memory_events=state.memory_events,
            latency_ms=latency_ms,
        )
        if cache_eligible and chat_cache_key and answer_text.strip():
            cache_manager.stateless_chat.set(chat_cache_key, response.model_dump(mode="json"))
        return response

    async def chat_stream(self, req: ChatRequest) -> AsyncIterator[dict[str, Any]]:
        """Yield SSE event dictionaries (`meta`, `token`, `done`, `error`) for the agentic chat stream."""
        t0 = time.perf_counter()
        rag_enabled = req.use_rag
        web_enabled = req.web_search != WebSearchMode.OFF
        uid = (req.user_id or "").strip()
        memory_enabled = bool(uid) and not req.temporary_chat
        memory_block = ""
        if memory_enabled:
            try:
                memory_block = self.memory_store.render_frozen_snapshot(uid, query=req.query)
            except Exception as exc:
                emit_event(
                    "memory_store_error",
                    level="WARNING",
                    stage="chat_stream_snapshot",
                    error=type(exc).__name__,
                    detail=str(exc)[:200],
                )
        augmented_query, binary_parts = self._prepare_attachment_input(req.query, req.attachments)
        decision = await self.llm_router.decide_query_profile(
            req.query,
            has_attachments=bool(binary_parts),
            override=req.llm,
        )
        difficulty = str(decision.get("thinking_level") or "medium")
        decision_model = str(decision.get("model") or "unknown")
        first_token_recorded = False
        stream_llm_started = time.perf_counter()
        messages, resolved_lang = self.build_wakil_messages(
            query=augmented_query,
            history=req.history,
            language=req.language,
            has_rag_tool=rag_enabled,
            has_web_tool=web_enabled,
            web_mode=req.web_search.value,
            extra_system_instruction=memory_block or None,
        )
        if binary_parts and messages and messages[-1].get("role") == "user":
            messages[-1]["_gemini_binary_parts"] = binary_parts
        candidates = self.llm_router._candidate_routes(req.llm, difficulty=difficulty)
        route = candidates[0] if candidates else self.llm_router.resolve_route(req.llm)
        # Validate credentials before emitting `meta` so missing key errors fail cleanly with HTTP status.
        self.llm_router._validate_route_credentials(route)

        def _meta_event(provider: str, model: str) -> dict[str, Any]:
            return {
                "event": "meta",
                "data": json.dumps(
                    {
                        "language": resolved_lang,
                        "provider": provider,
                        "model": model,
                        "used_rag": bool(state.rag_called and state.citations),
                        "used_web_search": state.web_called,
                        "used_nkp": bool(state.nkp_precedents),
                        "citations": [c.model_dump(mode="json") for c in state.citations],
                        "web_results": [w.model_dump(mode="json") for w in state.web_results],
                        "nkp_precedents": state.nkp_precedents,
                        "tool_steps": state.tool_steps,
                        "memory_events": state.memory_events,
                    },
                    ensure_ascii=False,
                ),
            }

        def _thinking_event(delta: str, kind: str = "thought") -> dict[str, Any]:
            return {
                "event": "thinking",
                "data": json.dumps({"kind": kind, "delta": delta}, ensure_ascii=False),
            }

        def _step_label_for_tool(name: str, arguments: Mapping[str, Any]) -> str:
            raw_q = re.sub(r"\s+", " ", str(arguments.get("query") or "")).strip()
            clean_q = raw_q.strip('"\'“”‘’').replace('"', "'")
            short_q = f' "{clean_q[:48]}"' if clean_q else ""
            if name == TOOL_SEARCH_LAW:
                return f"Searching Nepal statutes{short_q}"
            if name == TOOL_SEARCH_WEB:
                return f"Searching legal web{short_q}"
            if name == TOOL_SESSION_SEARCH:
                return "Searching past conversations"
            if name == TOOL_MEMORY:
                return "Updating user memory"
            if name == TOOL_CALCULATOR:
                return f"Calculating {str(arguments.get('operation') or 'legal math').replace('_', ' ')}"
            if name == TOOL_NKP_RESEARCH:
                return "Searching NKP Supreme Court precedents"
            if name == TOOL_GLOSSARY:
                return "Checking Nepali legal glossary"
            if name == TOOL_COMPANY_CHECK:
                return "Validating Companies Act 2063 compliance"
            if name == TOOL_CASE_TRACKER:
                return "Updating case & hearing tracker"
            if name == TOOL_CANVAS_DRAFT:
                return "Drafting document in Wakil Canvas"
            return f"Running {name}"

        state = ToolRunState()
        yield _meta_event(route.provider, route.model)

        executor = self._make_tool_executor(
            state=state,
            top_k=req.top_k,
            filters=req.filters,
            web_max_results=req.web_max_results,
            nepal_legal_web_only=req.nepal_legal_web_only,
            rag_enabled=rag_enabled,
            web_enabled=web_enabled,
            user_id=uid if memory_enabled else None,
            memory_enabled=memory_enabled,
            user_query=req.query,
        )

        answer_parts: list[str] = []
        thought_parts: list[str] = []
        last_usage: dict[str, int] = {}
        actual_provider = route.provider
        actual_model = route.model
        emitted_canvas_count = 0
        nkp_task: Optional[asyncio.Task[list[dict[str, Any]]]] = None
        nkp_emitted = False

        async def _flush_nkp_if_done(wait: bool = False) -> Optional[dict[str, Any]]:
            nonlocal nkp_emitted
            if nkp_task is None or nkp_emitted:
                return None
            if not wait and not nkp_task.done():
                return None
            try:
                hits = await nkp_task
            except Exception:
                hits = []
            nkp_emitted = True
            if hits:
                state.nkp_called = True
                state.add_nkp_precedents(hits)
                step_msg = f"Found {len(hits)} NKP precedent(s)"
                state.add_step(step_msg)
                return {
                    "event": "nkp",
                    "data": json.dumps(
                        {
                            "used_nkp": True,
                            "nkp_precedents": state.nkp_precedents,
                            "step": step_msg,
                        },
                        ensure_ascii=False,
                    ),
                }
            state.add_step("No matching NKP decisions found")
            return {
                "event": "thinking",
                "data": json.dumps(
                    {"kind": "step", "delta": "No matching NKP decisions found"},
                    ensure_ascii=False,
                ),
            }

        try:
            async for chunk in self.llm_router.stream_with_tools(
                messages,
                tool_executor=executor,
                tools=openai_tool_specs(
                    include_rag=rag_enabled,
                    include_web=web_enabled,
                    include_memory=memory_enabled,
                ),
                llm=req.llm,
                difficulty_override=difficulty,
            ):
                actual_provider = chunk.provider or actual_provider
                actual_model = chunk.model or actual_model
                if chunk.thought_delta:
                    thought_parts.append(chunk.thought_delta)
                    yield _thinking_event(chunk.thought_delta, kind="thought")
                if chunk.tool_event:
                    ev_type = chunk.tool_event.get("type")
                    ev_name = str(chunk.tool_event.get("name") or "")
                    if ev_type == "tool_start":
                        label = _step_label_for_tool(
                            ev_name,
                            chunk.tool_event.get("arguments") or {},
                        )
                        state.add_step(label)
                        yield _thinking_event(label, kind="step")
                        if ev_name == TOOL_SEARCH_LAW and nkp_task is None:
                            nkp_label = "Searching NKP precedents in background"
                            state.add_step(nkp_label)
                            yield _thinking_event(nkp_label, kind="step")
                            nkp_task = asyncio.create_task(
                                self._search_nkp_background(req.query, max_results=4)
                            )
                    elif ev_type == "tool_result":
                        # Emit any newly drafted Canvas documents immediately (same flow for chat & voice).
                        while emitted_canvas_count < len(state.canvas_documents):
                            doc_payload = state.canvas_documents[emitted_canvas_count]
                            emitted_canvas_count += 1
                            yield {
                                "event": "canvas_doc",
                                "data": json.dumps(doc_payload, ensure_ascii=False),
                            }
                        # Re-emit meta with freshly gathered citations/web results.
                        yield _meta_event(actual_provider, actual_model)
                nkp_event = await _flush_nkp_if_done(wait=False)
                if nkp_event is not None:
                    yield nkp_event
                if chunk.delta:
                    if not first_token_recorded:
                        first_token_recorded = True
                        observability.record_stage(
                            "llm_ttft_ms", (time.perf_counter() - stream_llm_started) * 1000.0
                        )
                    answer_parts.append(chunk.delta)
                    yield {
                        "event": "token",
                        "data": json.dumps({"delta": chunk.delta}, ensure_ascii=False),
                    }
                if chunk.usage:
                    last_usage = chunk.usage
        except LLMProviderError as exc:
            if nkp_task is not None and not nkp_task.done():
                nkp_task.cancel()
            yield {
                "event": "error",
                "data": json.dumps({"message": str(exc)}, ensure_ascii=False),
            }
            return
        except Exception as exc:
            if nkp_task is not None and not nkp_task.done():
                nkp_task.cancel()
            safe_msg = sanitize_error_message(exc, self.llm_router._collect_secrets(req.llm))
            yield {
                "event": "error",
                "data": json.dumps({"message": safe_msg}, ensure_ascii=False),
            }
            return

        if nkp_task is not None and not nkp_emitted:
            final_nkp = await _flush_nkp_if_done(wait=True)
            if final_nkp is not None:
                yield final_nkp

        full_answer = "".join(answer_parts)
        if (
            rag_enabled
            and not state.citations
            and self._should_force_rag_fallback(req.query, full_answer)
        ):
            verify_label = "Verifying against consolidated Nepal statutes"
            state.add_step(verify_label)
            yield _thinking_event(verify_label, kind="step")
            fallback = await self._run_zero_tool_rag_fallback(
                req=req,
                state=state,
                messages=messages,
                draft_answer=full_answer,
            )
            if fallback is not None:
                full_answer, actual_provider, actual_model, last_usage = fallback
            yield _meta_event(actual_provider, actual_model)
            if state.rag_called and state.citations and nkp_task is None:
                try:
                    nkp_hits = await self._search_nkp_background(req.query, max_results=4)
                    if nkp_hits:
                        state.nkp_called = True
                        state.add_nkp_precedents(nkp_hits)
                        step_msg = f"Found {len(nkp_hits)} NKP precedent(s)"
                        state.add_step(step_msg)
                        yield {
                            "event": "nkp",
                            "data": json.dumps(
                                {
                                    "used_nkp": True,
                                    "nkp_precedents": state.nkp_precedents,
                                    "step": step_msg,
                                },
                                ensure_ascii=False,
                            ),
                        }
                except Exception:
                    pass

        latency_ms = round((time.perf_counter() - t0) * 1000, 2)
        full_thinking = "".join(thought_parts).strip()
        has_rag = bool(state.rag_called and state.citations)
        has_nkp = bool(state.nkp_precedents)
        if memory_enabled:
            try:
                if not self.memory_store.get_prefs(uid)["memory_paused"]:
                    chat_id = (req.chat_id or "default").strip()
                    self.memory_store.index_turn(uid, chat_id, "user", req.query)
                    self.memory_store.index_turn(uid, chat_id, "assistant", full_answer)
                    for ev in self.memory_store.compress_session_to_memory(uid, [{"role": "user", "text": req.query}]):
                        state.memory_events.append(ev)
            except Exception as exc:
                emit_event(
                    "memory_store_error",
                    level="WARNING",
                    stage="chat_stream_index",
                    error=type(exc).__name__,
                    detail=str(exc)[:200],
                )
        takeaways = extract_statutory_takeaways(full_answer, state.citations)
        embedder = getattr(self.retriever, "embedding_provider", None) if self.retriever is not None else None
        t_gr = time.perf_counter()
        grounding_report = await verify_answer_grounding_with_embeddings(
            full_answer,
            citations=state.citations,
            web_results=state.web_results,
            nkp_precedents=state.nkp_precedents,
            tool_evidence=state.tool_evidence,
            embedding_provider=embedder,
        )
        observability.record_stage("grounding_ms", (time.perf_counter() - t_gr) * 1000.0)
        total_ms = round((time.perf_counter() - t0) * 1000, 2)
        observability.record_stage("chat_total_ms", total_ms)
        observability.record_routing(
            difficulty=difficulty,
            decision_model=decision_model,
            route_model=actual_model,
            provider=actual_provider,
            fallback_used=(actual_model != route.model),
        )
        emit_event(
            "chat_stream_complete",
            difficulty=difficulty,
            decision_model=decision_model,
            provider=actual_provider,
            model=actual_model,
            fallback_used=(actual_model != route.model),
            used_rag=has_rag,
            used_nkp=has_nkp,
            used_web=state.web_called,
            latency_ms=total_ms,
        )
        yield {
            "event": "done",
            "data": json.dumps(
                {
                    "answer": full_answer,
                    "language": resolved_lang,
                    "provider": actual_provider,
                    "model": actual_model,
                    "used_rag": has_rag,
                    "used_web_search": state.web_called,
                    "used_nkp": has_nkp,
                    "citations": [c.model_dump(mode="json") for c in state.citations],
                    "web_results": [w.model_dump(mode="json") for w in state.web_results],
                    "nkp_precedents": state.nkp_precedents,
                    "takeaways": [t.model_dump(mode="json") for t in takeaways],
                    "thinking": full_thinking,
                    "tool_steps": state.tool_steps,
                    "grounding_report": grounding_report,
                    "usage": last_usage,
                    "memory_events": state.memory_events,
                    "latency_ms": latency_ms,
                },
                ensure_ascii=False,
            ),
        }

    # ------------------------------------------------------------------
    # OpenAI `/v1/chat/completions` Translation Helpers
    # ------------------------------------------------------------------

    def _build_openai_context_args(
        self,
        req: OpenAIChatCompletionRequest,
        headers: Optional[Mapping[str, str]] = None,
    ) -> tuple[str, list[OpenAIChatMessage], Optional[str], bool, WebSearchMode, int, LLMOverride]:
        hdrs = {k.lower(): v for k, v in (headers or {}).items()}

        system_notes: list[str] = []
        convo: list[OpenAIChatMessage] = []
        for msg in req.messages:
            if msg.role == "system":
                txt = msg.text_content().strip()
                if txt:
                    system_notes.append(txt)
            elif msg.role in ("user", "assistant"):
                convo.append(msg)

        last_user_idx = -1
        for idx in range(len(convo) - 1, -1, -1):
            if convo[idx].role == "user" and convo[idx].text_content().strip():
                last_user_idx = idx
                break

        if last_user_idx >= 0:
            query = convo[last_user_idx].text_content().strip()
            history = convo[:last_user_idx]
        elif convo:
            query = convo[-1].text_content().strip()
            history = convo[:-1]
        else:
            raise ValueError("At least one non-empty user message is required.")

        use_rag_hdr = _parse_bool_header(hdrs.get("x-wakil-use-rag"))
        use_rag = req.use_rag if req.use_rag is not None else (use_rag_hdr if use_rag_hdr is not None else True)

        web_hdr = _parse_web_mode_header(hdrs.get("x-wakil-web-search"))
        web_search = req.web_search or web_hdr or WebSearchMode.AUTO

        top_k = req.top_k if req.top_k is not None else self.settings.default_top_k
        base_url = (req.base_url or hdrs.get("x-wakil-base-url") or "").strip() or None

        api_key = (req.api_key or hdrs.get("x-wakil-api-key") or "").strip() or None
        if not api_key:
            auth_hdr = hdrs.get("authorization", "")
            if auth_hdr.lower().startswith("bearer "):
                bearer = auth_hdr[7:].strip()
                if bearer and bearer.lower() not in _DUMMY_BEARER_TOKENS:
                    api_key = bearer

        llm_override = LLMOverride(
            model=req.model,
            base_url=base_url,
            api_key=api_key,
            temperature=req.temperature,
            max_tokens=req.max_tokens,
        )
        extra_sys = "\n\n".join(system_notes) if system_notes else None
        return query, history, extra_sys, use_rag, web_search, top_k, llm_override

    async def openai_chat_completion(
        self,
        req: OpenAIChatCompletionRequest,
        *,
        headers: Optional[Mapping[str, str]] = None,
    ) -> OpenAIChatCompletionResponse:
        """Handle non-streaming OpenAI `/v1/chat/completions` with transparent RAG + web grounding."""
        query, history, extra_sys, use_rag, web_search, top_k, llm_override = self._build_openai_context_args(
            req, headers
        )
        ctx = await self._prepare_chat_context(
            query=query,
            history=history,
            language="auto",
            top_k=top_k,
            filters=req.filters,
            use_rag=use_rag,
            web_search=web_search,
            extra_system_instruction=extra_sys,
        )
        completion = await self.llm_router.complete(
            ctx.messages,
            llm=llm_override,
            top_p=req.top_p,
            stop=req.stop,
        )
        usage = OpenAIUsage(
            prompt_tokens=int(completion.usage.get("prompt_tokens", 0)),
            completion_tokens=int(completion.usage.get("completion_tokens", 0)),
            total_tokens=int(completion.usage.get("total_tokens", 0)),
        )
        return OpenAIChatCompletionResponse(
            id=f"chatcmpl-{uuid.uuid4().hex[:24]}",
            created=int(time.time()),
            model=req.model or completion.model,
            choices=[
                OpenAIChatCompletionChoice(
                    index=0,
                    message=OpenAIChatMessage(role="assistant", content=completion.content),
                    finish_reason=completion.finish_reason or "stop",
                )
            ],
            usage=usage,
            wakil_citations=ctx.citations,
            wakil_web_results=ctx.web_results,
        )

    async def prepare_openai_stream(
        self,
        req: OpenAIChatCompletionRequest,
        *,
        headers: Optional[Mapping[str, str]] = None,
    ) -> AsyncIterator[str]:
        """Validate request/credentials, run RAG/web retrieval, and return an OpenAI SSE chunk iterator."""
        query, history, extra_sys, use_rag, web_search, top_k, llm_override = self._build_openai_context_args(
            req, headers
        )
        route = self.llm_router.resolve_route(llm_override)
        self.llm_router._validate_route_credentials(route)

        ctx = await self._prepare_chat_context(
            query=query,
            history=history,
            language="auto",
            top_k=top_k,
            filters=req.filters,
            use_rag=use_rag,
            web_search=web_search,
            extra_system_instruction=extra_sys,
        )

        completion_id = f"chatcmpl-{uuid.uuid4().hex[:24]}"
        created_ts = int(time.time())
        model_label = req.model or route.model

        async def _sse_generator() -> AsyncIterator[str]:
            role_chunk = {
                "id": completion_id,
                "object": "chat.completion.chunk",
                "created": created_ts,
                "model": model_label,
                "choices": [{"index": 0, "delta": {"role": "assistant"}, "finish_reason": None}],
            }
            yield f"data: {json.dumps(role_chunk, ensure_ascii=False)}\n\n"

            sent_finish = False
            try:
                async for chunk in self.llm_router.stream(
                    ctx.messages,
                    llm=llm_override,
                    top_p=req.top_p,
                    stop=req.stop,
                ):
                    if chunk.delta:
                        payload = {
                            "id": completion_id,
                            "object": "chat.completion.chunk",
                            "created": created_ts,
                            "model": model_label,
                            "choices": [
                                {
                                    "index": 0,
                                    "delta": {"content": chunk.delta},
                                    "finish_reason": None,
                                }
                            ],
                        }
                        yield f"data: {json.dumps(payload, ensure_ascii=False)}\n\n"
                    if chunk.finish_reason:
                        sent_finish = True
                        end_payload = {
                            "id": completion_id,
                            "object": "chat.completion.chunk",
                            "created": created_ts,
                            "model": model_label,
                            "choices": [
                                {
                                    "index": 0,
                                    "delta": {},
                                    "finish_reason": chunk.finish_reason,
                                }
                            ],
                        }
                        yield f"data: {json.dumps(end_payload, ensure_ascii=False)}\n\n"
                if not sent_finish:
                    end_payload = {
                        "id": completion_id,
                        "object": "chat.completion.chunk",
                        "created": created_ts,
                        "model": model_label,
                        "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
                    }
                    yield f"data: {json.dumps(end_payload, ensure_ascii=False)}\n\n"
            except Exception as exc:
                safe_msg = sanitize_error_message(exc, self.llm_router._collect_secrets(llm_override))
                err_payload = {"error": {"message": safe_msg, "type": "upstream_error"}}
                yield f"data: {json.dumps(err_payload, ensure_ascii=False)}\n\n"

            yield "data: [DONE]\n\n"

        return _sse_generator()

    async def list_models(
        self,
        *,
        provider: Optional[str] = None,
        free_only: bool = False,
        force_refresh: bool = False,
    ) -> list[ModelInfo]:
        """Return available AI models across all configured gateways."""
        return await self.llm_router.list_models(
            provider=provider,
            free_only=free_only,
            force_refresh=force_refresh,
        )
