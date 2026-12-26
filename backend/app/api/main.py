"""FastAPI application factory, lifespan management, CORS middleware, and root/health routes."""

from __future__ import annotations

import time
from contextlib import asynccontextmanager
from typing import AsyncIterator, Optional

from fastapi import Depends, FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse

from app.admin_store import AdminTelemetryStore
from app.api.dependencies import get_pipeline
from app.api.routes_admin import router as admin_router
from app.api.routes_canvas import router as canvas_router
from app.api.routes_chat import router as chat_router
from app.api.routes_dictation import router as dictation_router
from app.api.routes_ingest import router as ingest_router
from app.api.routes_live import router as live_router
from app.api.routes_memory import router as memory_router
from app.api.routes_models import router as models_router
from app.api.routes_openai import router as openai_router
from app.api.routes_rag import router as rag_router
from app.api.routes_templates import router as templates_router
from app.config import Settings, get_settings
from app.firebase_auth import require_admin_if_required, verify_firebase_if_required
from app.pipeline import WakilRAGPipeline
from app.schemas import HealthResponse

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
        await active_pipeline.startup()
        fastapi_app.state.pipeline = active_pipeline
        fastapi_app.state.settings = cfg
        fastapi_app.state.admin_store = admin_store
        admin_store.record_audit_event(
            code="OK",
            title=f"WakilAI API started (qdrant_mode={'remote' if cfg.qdrant_url else 'embedded'})",
            actor_email="system",
            is_alert=False,
        )
        try:
            yield
        finally:
            admin_store.close()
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

    @fastapi_app.middleware("http")
    async def telemetry_and_maintenance_middleware(request: Request, call_next):
        path = request.url.path
        store: Optional[AdminTelemetryStore] = getattr(request.app.state, "admin_store", None)
        is_exempt = (
            path in ("/", "/health", "/docs", "/openapi.json", "/redoc")
            or path.startswith("/api/v1/admin")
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
        response = await call_next(request)
        latency_ms = max(0, int(round((time.perf_counter() - t0) * 1000)))
        if (
            store is not None
            and path.startswith(("/api/v1/", "/v1/"))
            and not path.startswith("/api/v1/admin")
        ):
            claims = getattr(request.state, "firebase_claims", None) or {}
            try:
                store.record_api_event(
                    method=request.method,
                    path=path,
                    status_code=response.status_code,
                    latency_ms=latency_ms,
                    user_uid=str(claims.get("sub") or ""),
                    user_email=str(claims.get("email") or ""),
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

    auth_deps = [Depends(verify_firebase_if_required)]
    admin_deps = [Depends(require_admin_if_required)]
    fastapi_app.include_router(admin_router, dependencies=admin_deps)
    fastapi_app.include_router(ingest_router, dependencies=admin_deps)
    fastapi_app.include_router(rag_router, dependencies=auth_deps)
    fastapi_app.include_router(chat_router, dependencies=auth_deps)
    fastapi_app.include_router(canvas_router, dependencies=auth_deps)
    fastapi_app.include_router(templates_router, dependencies=auth_deps)
    fastapi_app.include_router(dictation_router, dependencies=auth_deps)
    fastapi_app.include_router(memory_router, dependencies=auth_deps)
    fastapi_app.include_router(models_router, dependencies=auth_deps)
    fastapi_app.include_router(openai_router, dependencies=auth_deps)
    # WebSocket route performs its own optional Firebase check inside the handler.
    fastapi_app.include_router(live_router)

    return fastapi_app


app = create_app()
