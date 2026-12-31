"""Shared HTTP/2-capable httpx.AsyncClient pool for WakilAI backend calls."""

from __future__ import annotations

import asyncio
import logging
from typing import Optional

import httpx

logger = logging.getLogger(__name__)

_client: Optional[httpx.AsyncClient] = None
_client_loop: Optional[asyncio.AbstractEventLoop] = None


def _build_client() -> httpx.AsyncClient:
    try:
        return httpx.AsyncClient(
            http2=True,
            limits=httpx.Limits(
                max_connections=64,
                max_keepalive_connections=20,
                keepalive_expiry=60.0,
            ),
            timeout=httpx.Timeout(30.0, connect=4.0),
        )
    except Exception:
        # Fallback cleanly if optional HTTP/2 extra is absent in an environment.
        return httpx.AsyncClient(
            limits=httpx.Limits(
                max_connections=64,
                max_keepalive_connections=20,
                keepalive_expiry=60.0,
            ),
            timeout=httpx.Timeout(30.0, connect=4.0),
        )


def init_shared_http_client() -> httpx.AsyncClient:
    """Initialize (or return) the process-wide pooled httpx.AsyncClient."""
    global _client, _client_loop
    try:
        loop = asyncio.get_running_loop()
    except RuntimeError:
        loop = None
    if _client is not None and not _client.is_closed and _client_loop is loop:
        return _client
    _client = _build_client()
    _client_loop = loop
    return _client


def get_shared_http_client() -> httpx.AsyncClient:
    """Return the shared pooled httpx.AsyncClient, lazily creating one if needed."""
    global _client, _client_loop
    try:
        loop = asyncio.get_running_loop()
    except RuntimeError:
        loop = None
    if _client is None or _client.is_closed or _client_loop is not loop:
        _client = _build_client()
        _client_loop = loop
    return _client


async def close_shared_http_client() -> None:
    """Close the shared pooled client gracefully during application shutdown."""
    global _client, _client_loop
    client = _client
    _client = None
    _client_loop = None
    if client is not None and not client.is_closed:
        try:
            await client.aclose()
        except Exception as exc:
            logger.debug("Shared HTTP client close skipped: %s", exc)
