"""FastAPI application factory, lifespan management, CORS middleware, and root/health routes."""

from __future__ import annotations

import asyncio
import time
from contextlib import asynccontextmanager
from typing import AsyncIterator, Optional

from fastapi import Depends, FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse, PlainTextResponse

from app.admin_store import AdminTelemetryStore
from app.cache import cache_manager
from app.observability import (
    emit_event,
    new_request_id,
    observability,
    reset_request_id,
    set_request_id,
)
from app.api.dependencies import get_pipeline
from app.api.routes_admin import router as admin_router
from app.api.routes_app_update import admin_router as app_update_admin_router
from app.api.routes_app_update import public_router as app_update_public_router
from app.api.routes_canvas import router as canvas_router
from app.api.routes_chat import router as chat_router
from app.api.routes_dictation import router as dictation_router, ws_router as dictation_ws_router
from app.api.routes_ingest import router as ingest_router
from app.api.routes_live import router as live_router
from app.api.routes_memory import router as memory_router
from app.api.routes_models import router as models_router
from app.api.routes_notifications import router as notifications_router
from app.api.routes_openai import router as openai_router
from app.api.routes_rag import router as rag_router
from app.api.routes_templates import router as templates_router
from app.config import Settings, get_settings
from app.http_client import close_shared_http_client, init_shared_http_client
from app.firebase_admin_sync import FirebaseAdminDirectory
from app.firebase_auth import require_admin_if_required, verify_firebase_if_required
from app.firebase_state_sync import FirebaseStateSync
from app.pipeline import WakilRAGPipeline
from app.schemas import HealthResponse
from app.stt_pool import stt_pool

OPENAPI_TAGS = [
    {"name": "Health", "description": "Service metadata, subsystem readiness, and OpenAPI entry points."},
    {"name": "Ingestion & Corpus", "description": "Upload, extract, chunk, bootstrap, and manage legal documents."},
    {"name": "Search & RAG", "description": "Hybrid Qdrant + BM25 + Nepglish retrieval and live legal web search."},
    {"name": "Legal Chat", "description": "Grounded Nepalese legal Q&A and Server-Sent Events streaming."},
    {"name": "Models", "description": "Live KiloAI, Gemini, and OpenAI-compatible model catalog and testing."},
    {"name": "OpenAI Compatible", "description": "Drop-in `/v1/models` and `/v1/chat/completions` gateway with RAG."},
]


def create_app(
    settings: Optional[Settings] = None,
    *,
    pipeline: Optional[WakilRAGPipeline] = None,
) -> FastAPI:
    """Construct and configure the WakilAI FastAPI application."""
    cfg = settings or get_settings()

    @asynccontextmanager
    async def lifespan(fastapi_app: FastAPI) -> AsyncIterator[None]:
        active_pipeline = pipeline or WakilRAGPipeline(settings=cfg)
        owns_pipeline = pipeline is None
        admin_store = AdminTelemetryStore(
            cfg.admin_db_path or (cfg.data_dir / "admin_telemetry.db")
        )
        firebase_admin_dir = FirebaseAdminDirectory(
            service_account_path=cfg.firebase_service_account_path,
            project_id=cfg.firebase_project_id,
        )
        state_sync = FirebaseStateSync(
            firestore_client=firebase_admin_dir.get_firestore_client(),
            node_id=cfg.node_id,
            public_url=cfg.public_url,
            enabled=cfg.firebase_state_sync_enabled,
        )
        admin_store.attach_state_sync(state_sync)
        if hasattr(active_pipeline, "attach_state_sync"):
            active_pipeline.attach_state_sync(state_sync)
        await active_pipeline.startup()
        init_shared_http_client()
        fastapi_app.state.pipeline = active_pipeline
        fastapi_app.state.settings = cfg
        fastapi_app.state.admin_store = admin_store
        fastapi_app.state.firebase_admin_dir = firebase_admin_dir
        fastapi_app.state.state_sync = state_sync
        admin_store.record_audit_event(
            code="OK",
            title=(
                f"WakilAI API started (node={state_sync.node_id}, "
                f"qdrant_mode={'remote' if cfg.qdrant_url else 'embedded'}, "
                f"cluster_sync={'ON' if state_sync.enabled else 'OFF'})"
            ),
            actor_email="system",
            is_alert=False,
        )
        stop_heartbeat = asyncio.Event()

        async def _heartbeat_loop() -> None:
            while not stop_heartbeat.is_set():
                try:
                    snap = await active_pipeline.health()
                    is_ok = str(snap.status or "").lower() == "ok"
                    state_sync.push_node_heartbeat(
                        {
                            "status": snap.status,
                            "active": is_ok,
                            "version": snap.version,
                            "qdrant_connected": snap.qdrant_connected,
                            "qdrant_points": snap.qdrant_points,
                            "bm25_docs": snap.bm25_docs,
                            "corpus_documents": snap.corpus_documents,
                            "corpus_version": snap.corpus_version,
                            "embedding_model": snap.embedding_model,
                            "llm_pool": active_pipeline.llm_router.key_pool_status(),
                            "stt_pool": stt_pool.status(cfg),
                        }
                    )
                except Exception:
                    pass
                try:
                    await asyncio.wait_for(stop_heartbeat.wait(), timeout=25.0)
                except asyncio.TimeoutError:
                    continue

        heartbeat_task: Optional[asyncio.Task[None]] = None
        if state_sync.enabled:
            heartbeat_task = asyncio.create_task(_heartbeat_loop())
        try:
            yield
        finally:
            stop_heartbeat.set()
            if heartbeat_task is not None:
                heartbeat_task.cancel()
                try:
                    await heartbeat_task
                except asyncio.CancelledError:
                    pass
            try:
                state_sync.mark_node_offline(reason="shutdown")
            except Exception:
                pass
            state_sync.close()
            admin_store.close()
            await close_shared_http_client()
            if owns_pipeline:
                await active_pipeline.shutdown()

    fastapi_app = FastAPI(
        title=cfg.app_name,
        version=cfg.app_version,
        description=(
            "Nepalese Legal Hybrid RAG (Qdrant + BM25 + Nepglish RRF + Live Web Search) "
            "and Universal AI Model Gateway (KiloAI, Google Gemini, and OpenAI-compatible endpoints)."
        ),
        openapi_tags=OPENAPI_TAGS,
        lifespan=lifespan,
    )

    fastapi_app.add_middleware(
        CORSMiddleware,
        allow_origins=cfg.cors_origins,
        allow_credentials=True,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    class _SelectiveGzipMiddleware:
        """Compress JSON/text responses >=1KB while strictly skipping SSE streams and APKs."""

        def __init__(self, app, minimum_size: int = 1024) -> None:
            self.app = app
            self.minimum_size = minimum_size

        async def __call__(self, scope, receive, send) -> None:
            if scope["type"] != "http":
                await self.app(scope, receive, send)
                return
            path = str(scope.get("path") or "")
            if path.endswith("/chat/stream") or path.startswith("/api/v1/app/download/"):
                await self.app(scope, receive, send)
                return
            hdrs = dict(scope.get("headers") or [])
            accept_enc = hdrs.get(b"accept-encoding", b"").decode("latin1").lower()
            if "gzip" not in accept_enc:
                await self.app(scope, receive, send)
                return

            import gzip

            start_message = None
            chunks: list[bytes] = []
            passthrough = False

            async def send_wrapper(message) -> None:
                nonlocal start_message, passthrough
                if message["type"] == "http.response.start":
                    raw_headers = list(message.get("headers") or [])
                    ctype = b""
                    has_enc = False
                    for k, v in raw_headers:
                        kl = k.lower()
                        if kl == b"content-type":
                            ctype = v.lower()
                        elif kl == b"content-encoding":
                            has_enc = True
                    if (
                        has_enc
                        or message.get("status", 200) < 200
                        or message.get("status", 200) in (204, 304)
                        or b"text/event-stream" in ctype
                        or b"application/vnd.android.package-archive" in ctype
                        or b"application/octet-stream" in ctype
                    ):
                        passthrough = True
                        await send(message)
                        return
                    start_message = message
                    return
                if message["type"] == "http.response.body":
                    if passthrough:
                        await send(message)
                        return
                    body = message.get("body") or b""
                    more = bool(message.get("more_body", False))
                    if body:
                        chunks.append(body)
                    if more:
                        return
                    full_body = b"".join(chunks)
                    raw_headers = [
                        (k, v)
                        for k, v in (start_message.get("headers") or [])
                        if k.lower() != b"content-length"
                    ]
                    if len(full_body) >= self.minimum_size:
                        gz = gzip.compress(full_body, compresslevel=5)
                        if len(gz) < len(full_body):
                            raw_headers.append((b"content-encoding", b"gzip"))
                            raw_headers.append((b"vary", b"Accept-Encoding"))
                            full_body = gz
                    raw_headers.append((b"content-length", str(len(full_body)).encode("ascii")))
                    await send({**start_message, "headers": raw_headers})
                    await send({"type": "http.response.body", "body": full_body, "more_body": False})
                    return
                await send(message)

            await self.app(scope, receive, send_wrapper)

    fastapi_app.add_middleware(_SelectiveGzipMiddleware)

    @fastapi_app.middleware("http")
    async def telemetry_and_maintenance_middleware(request: Request, call_next):
        path = request.url.path
        store: Optional[AdminTelemetryStore] = getattr(request.app.state, "admin_store", None)
        is_exempt = (
            path in ("/", "/health", "/docs", "/openapi.json", "/redoc")
            or path.startswith("/api/v1/admin")
            or path.startswith("/api/v1/app/")
            or path.startswith("/api/v1/ingest")
            or path.startswith("/api/v1/corpus")
        )
        if store is not None and not is_exempt and path.startswith(("/api/v1/", "/v1/")):
            if store.get_config().get("maintenance_mode"):
                return JSONResponse(
                    status_code=503,
                    content={"detail": "Wakil is currently under scheduled maintenance."},
                )

        t0 = time.perf_counter()
        req_id = new_request_id(request.headers.get("x-request-id"))
        req_token = set_request_id(req_id)
        try:
            response = await call_next(request)
        finally:
            elapsed_ms = max(0.0, (time.perf_counter() - t0) * 1000.0)
            reset_request_id(req_token)
        latency_ms = max(0, int(round(elapsed_ms)))
        cache_hdr = response.headers.get("x-wakil-cache", "BYPASS")
        response.headers["X-Request-ID"] = req_id
        response.headers["X-Response-Time-Ms"] = f"{elapsed_ms:.1f}"
        if path != "/metrics":
            observability.record_http(
                method=request.method,
                path=path,
                status_code=response.status_code,
                latency_ms=elapsed_ms,
                cache_status=cache_hdr,
            )
            if path.startswith(("/api/v1/", "/v1/")):
                emit_event(
                    "http_request",
                    request_id=req_id,
                    method=request.method,
                    path=path,
                    status=response.status_code,
                    latency_ms=round(elapsed_ms, 2),
                    cache=cache_hdr,
                )
        if (
            store is not None
            and path.startswith(("/api/v1/", "/v1/"))
            and not path.startswith("/api/v1/admin")
            and not getattr(request.state, "skip_auto_telemetry", False)
        ):
            claims = getattr(request.state, "firebase_claims", None) or {}
            ct = getattr(request.state, "chat_telemetry", None) or {}
            app_ver = request.headers.get("x-wakil-app-version", "")
            plat = request.headers.get("x-wakil-platform", "")
            lang = ct.get("language") or request.headers.get("x-wakil-language", "")
            try:
                rec_fn = getattr(store, "record_api_event_async", store.record_api_event)
                rec_fn(
                    method=request.method,
                    path=path,
                    status_code=response.status_code,
                    latency_ms=latency_ms,
                    user_uid=str(claims.get("sub") or ""),
                    user_email=str(claims.get("email") or ""),
                    app_version=app_ver,
                    platform=plat,
                    language=str(lang or ""),
                    model_used=str(ct.get("model_used") or ""),
                    prompt_tokens=int(ct.get("prompt_tokens") or 0),
                    completion_tokens=int(ct.get("completion_tokens") or 0),
                    total_tokens=int(ct.get("total_tokens") or 0),
                    used_rag=bool(ct.get("used_rag")),
                    used_nkp=bool(ct.get("used_nkp")),
                    used_web=bool(ct.get("used_web")),
                    error_code=str(ct.get("error_code") or ""),
                )
            except Exception:
                pass
        return response

    @fastapi_app.get("/", tags=["Health"])
    async def root() -> dict[str, str]:
        """Root service discovery response."""
        return {
            "name": cfg.app_name,
            "version": cfg.app_version,
            "status": "ok",
            "docs_url": "/docs",
            "health_url": "/health",
            "openai_base_url": "/v1",
        }

    @fastapi_app.get("/health", response_model=HealthResponse, tags=["Health"])
    async def health(
        active_pipeline: WakilRAGPipeline = Depends(get_pipeline),
    ) -> HealthResponse:
        """Report Qdrant, BM25, embedding backend, and AI provider readiness."""
        return await active_pipeline.health()

    @fastapi_app.get("/metrics", tags=["Health"], response_class=PlainTextResponse)
    async def prometheus_metrics(
        active_pipeline: WakilRAGPipeline = Depends(get_pipeline),
    ) -> PlainTextResponse:
        """Expose secret-free, PII-free Prometheus metrics for scraping and dashboards."""
        pool_info = active_pipeline.llm_router.key_pool_status()
        gauges: dict[str, object] = {
            "gemini_pool_keys_total": pool_info["total_keys"],
            "gemini_pool_keys_healthy": pool_info["healthy_keys"],
            "gemini_pool_keys_cooling": pool_info["cooling_keys"],
        }
        try:
            health_snap = await active_pipeline.health()
            gauges["qdrant_connected"] = health_snap.qdrant_connected
            gauges["qdrant_points"] = health_snap.qdrant_points
            gauges["bm25_docs"] = health_snap.bm25_docs
            gauges["corpus_documents"] = health_snap.corpus_documents
        except Exception:
            gauges["qdrant_connected"] = False
        body = observability.render_prometheus(
            cache_stats=cache_manager.stats(),
            health_gauges=gauges,
        )
        return PlainTextResponse(
            content=body,
            media_type="text/plain; version=0.0.4; charset=utf-8",
        )

    auth_deps = [Depends(verify_firebase_if_required)]
    admin_deps = [Depends(require_admin_if_required)]
    fastapi_app.include_router(app_update_public_router)
    fastapi_app.include_router(app_update_admin_router, dependencies=admin_deps)
    fastapi_app.include_router(admin_router, dependencies=admin_deps)
    fastapi_app.include_router(ingest_router, dependencies=admin_deps)
    fastapi_app.include_router(rag_router, dependencies=auth_deps)
    fastapi_app.include_router(chat_router, dependencies=auth_deps)
    fastapi_app.include_router(canvas_router, dependencies=auth_deps)
    fastapi_app.include_router(templates_router, dependencies=auth_deps)
    fastapi_app.include_router(dictation_router, dependencies=auth_deps)
    fastapi_app.include_router(memory_router, dependencies=auth_deps)
    fastapi_app.include_router(models_router, dependencies=auth_deps)
    fastapi_app.include_router(notifications_router, dependencies=auth_deps)
    fastapi_app.include_router(openai_router, dependencies=auth_deps)
    # WebSocket routes perform their own optional Firebase check inside the handler.
    fastapi_app.include_router(live_router)
    fastapi_app.include_router(dictation_ws_router)

    return fastapi_app


app = create_app()
