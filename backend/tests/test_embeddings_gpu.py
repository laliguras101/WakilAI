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