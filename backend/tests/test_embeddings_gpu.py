"""Tests for GPU-aware FastEmbed provider selection (`US-22` infra)."""

from __future__ import annotations

import sys
import types

from app.rag.embeddings import _preferred_fastembed_providers


def _fake_onnxruntime(providers: list[str]) -> types.ModuleType:
    module = types.ModuleType("onnxruntime")
    module.get_available_providers = lambda: providers  # type: ignore[attr-defined]
    return module


def test_cpu_only_runtime_yields_default_providers(monkeypatch) -> None:
    monkeypatch.setitem(sys.modules, "onnxruntime", _fake_onnxruntime(["CPUExecutionProvider"]))
    assert _preferred_fastembed_providers() == ["CPUExecutionProvider"]


def test_cuda_provider_preferred_when_available(monkeypatch) -> None:
    monkeypatch.setitem(
        sys.modules,
        "onnxruntime",
        _fake_onnxruntime(["CPUExecutionProvider", "CUDAExecutionProvider"]),
    )
    assert _preferred_fastembed_providers() == [
        "CUDAExecutionProvider",
        "CPUExecutionProvider",
    ]


def test_missing_onnxruntime_falls_back_to_default(monkeypatch) -> None:
    monkeypatch.setitem(sys.modules, "onnxruntime", None)
    assert _preferred_fastembed_providers() == []


def test_fastembed_batches_once_and_forwards_batch_size(monkeypatch) -> None:
    """embed_documents must embed each batch exactly once with the requested batch size."""
    import asyncio

    from app.config import Settings
    from app.rag.embeddings import EmbeddingProvider

    provider = EmbeddingProvider(Settings(embedding_provider="hashed_tfidf"))
    provider.provider_name = "fastembed"
    calls: list[tuple[int, int]] = []

    def fake_embed(self, texts, is_query, batch_size=64):
        calls.append((len(texts), batch_size))
        return [[0.1, 0.2, 0.3] for _ in texts]

    monkeypatch.setattr(EmbeddingProvider, "_embed_fastembed_sync", fake_embed)
    texts = [f"text {i}" for i in range(130)]
    vectors = asyncio.run(provider.embed_documents(texts, batch_size=64))

    assert len(vectors) == 130
    assert [n for n, _ in calls] == [64, 64, 2]
    assert all(bs == 64 for _, bs in calls)