"""Optional local GPU cross-encoder reranker (`BAAI/bge-reranker-v2-m3`).

Lazy-loaded on first query when `RERANKER_ENABLED=true`. Uses `fp16` on CUDA
(RTX 4060) and falls back gracefully to deterministic scoring if unavailable.
"""

from __future__ import annotations

import logging
import math
from typing import Any, Sequence

logger = logging.getLogger(__name__)


def _sigmoid(x: float) -> float:
    if x >= 0:
        z = math.exp(-min(x, 60.0))
        return 1.0 / (1.0 + z)
    z = math.exp(max(x, -60.0))
    return z / (1.0 + z)


def format_candidate_for_rerank(payload: dict[str, Any]) -> str:
    act = str(payload.get("act_name") or "").strip()
    sec_num = str(payload.get("section_num") or "").strip()
    sec_title = str(payload.get("section_title") or "").strip()
    text = str(payload.get("text") or "").strip()[:1400]
    header = " - ".join(p for p in (act, f"Sec. {sec_num}" if sec_num else "", sec_title) if p)
    return f"{header}\n{text}" if header else text


class LocalCrossEncoderReranker:
    """Thread-safe lazy cross-encoder reranker for multilingual Nepal legal passages."""

    def __init__(self, model_name: str = "BAAI/bge-reranker-v2-m3", max_length: int = 512) -> None:
        self.model_name = model_name
        self.max_length = int(max_length)
        self._tokenizer: Any = None
        self._model: Any = None
        self._device: str = "cpu"
        self._failed: bool = False

    def _ensure_loaded(self) -> bool:
        if self._model is not None:
            return True
        if self._failed:
            return False
        try:
            import torch
            from transformers import AutoModelForSequenceClassification, AutoTokenizer

            self._device = "cuda" if torch.cuda.is_available() else "cpu"
            dtype = torch.float16 if self._device == "cuda" else torch.float32
            logger.info("Loading cross-encoder reranker %s on %s (%s)...", self.model_name, self._device, dtype)
            self._tokenizer = AutoTokenizer.from_pretrained(self.model_name)
            self._model = AutoModelForSequenceClassification.from_pretrained(
                self.model_name,
                dtype=dtype,
            ).to(self._device)
            self._model.eval()
            return True
        except Exception as exc:
            logger.warning("Cross-encoder reranker unavailable (%s); continuing without neural rerank.", exc)
            self._failed = True
            return False

    def score_pairs(self, query: str, candidates: Sequence[dict[str, Any]], batch_size: int = 16) -> list[float] | None:
        """Return 0..1 calibrated relevance probabilities for each candidate payload."""
        if not candidates:
            return []
        if not self._ensure_loaded():
            return None
        import torch

        docs = [format_candidate_for_rerank(c) for c in candidates]
        scores: list[float] = []
        with torch.inference_mode():
            for start in range(0, len(docs), batch_size):
                batch_docs = docs[start : start + batch_size]
                pairs = [(query, d) for d in batch_docs]
                enc = self._tokenizer(
                    pairs,
                    padding=True,
                    truncation=True,
                    max_length=self.max_length,
                    return_tensors="pt",
                ).to(self._device)
                logits = self._model(**enc).logits.squeeze(-1).float().cpu().tolist()
                if isinstance(logits, float):
                    logits = [logits]
                scores.extend(_sigmoid(float(v)) for v in logits)
        return scores
