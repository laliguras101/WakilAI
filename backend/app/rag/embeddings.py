"""Model-agnostic dense embedding providers for WakilAI Hybrid RAG."""

from __future__ import annotations

import asyncio
import hashlib
import logging
import math
import re
import threading
import time
from typing import Any, Sequence

from app.cache import cache_manager, normalize_cache_text, stable_cache_key
from app.config import Settings, get_settings
from app.observability import observability
from app.rag.tokenizer import tokenize_legal_text

logger = logging.getLogger(__name__)

_RETRY_DELAY_RE = re.compile(
    r"(?:retry\s+(?:in|after)\s+|retryDelay[\"']?\s*[:=]\s*[\"']?)([0-9]+(?:\.[0-9]+)?)\s*s?",
    flags=re.IGNORECASE,
)

try:
    from fastembed import TextEmbedding as _FastEmbedTextEmbedding  # type: ignore
except ImportError:  # pragma: no cover - optional dependency fallback
    _FastEmbedTextEmbedding = None


def _l2_normalize(vector: Sequence[float]) -> list[float]:
    """Normalize a vector to unit L2 length for consistent cosine similarity."""
    vals = [float(x) for x in vector]
    norm = math.sqrt(sum(x * x for x in vals))
    if norm <= 1e-12:
        return vals
    return [x / norm for x in vals]


def _is_fastembed_available() -> bool:
    return _FastEmbedTextEmbedding is not None


def _resolve_fastembed_dim(model_name: str, fallback_dim: int) -> int:
    if _FastEmbedTextEmbedding is None:
        return fallback_dim
    try:
        for meta in _FastEmbedTextEmbedding.list_supported_models():
            if meta.get("model") == model_name and meta.get("dim"):
                return int(meta["dim"])
    except Exception:
        pass
    return fallback_dim


def _infer_openai_dim(model_name: str, fallback_dim: int) -> int:
    known = {
        "text-embedding-3-small": 1536,
        "text-embedding-3-large": 3072,
        "text-embedding-ada-002": 1536,
        "nomic-embed-text": 768,
        "mxbai-embed-large": 1024,
        "bge-m3": 1024,
    }
    return known.get(model_name, fallback_dim)


def _preferred_fastembed_providers() -> list[str]:
    """Return ONNX execution providers for FastEmbed, preferring CUDA.

    Returns ``[]`` only when ONNX Runtime itself is unavailable (FastEmbed
    then uses its default).  On CPU-only machines the CPU provider is
    returned explicitly; callers use this to keep CPU batches small.
    """
    try:
        import onnxruntime as _ort
    except Exception:
        return []
    available = set(_ort.get_available_providers())
    return [
        provider
        for provider in ("CUDAExecutionProvider", "CPUExecutionProvider")
        if provider in available
    ]


class EmbeddingProvider:
    """Unified async dense embedding interface supporting Gemini, FastEmbed, OpenAI-compatible, and hashed TF-IDF."""

    def __init__(
        self,
        settings: Settings | None = None,
        *,
        provider: str | None = None,
        model_name: str | None = None,
        dimension: int | None = None,
    ) -> None:
        self.settings = settings or get_settings()
        requested = (provider or self.settings.embedding_provider or "auto").strip().lower()

        self.is_fallback = False
        self.status_note = ""
        self._fastembed_instance: Any = None
        self._torch_model: Any = None
        self._torch_tokenizer: Any = None
        self._torch_device: str = "cpu"
        self._torch_lock = threading.Lock()
        self._gemini_client: Any = None
        self._dimension_confirmed = False

        resolved = self._resolve_provider(requested)
        self.provider_name: str = resolved

        if resolved == "gemini":
            self.model_name = model_name or self.settings.embedding_model
            self.dimension = int(dimension or self.settings.embedding_dim)
            self._dimension_confirmed = True
            self.status_note = "Google Gemini embeddings active"
        elif resolved == "torch_local":
            self.model_name = model_name or self.settings.torch_embedding_model
            self.dimension = int(dimension or self.settings.embedding_dim or 1024)
            self._dimension_confirmed = dimension is not None
            self.status_note = "Local GPU PyTorch multilingual embeddings active"
        elif resolved == "fastembed":
            self.model_name = model_name or self.settings.fastembed_model
            self.dimension = int(dimension or _resolve_fastembed_dim(self.model_name, 384))
            self._dimension_confirmed = True
            self.status_note = "Local FastEmbed ONNX embeddings active"
        elif resolved == "openai_compatible":
            self.model_name = model_name or self.settings.openai_embedding_model
            if dimension is not None:
                self.dimension = int(dimension)
                self._dimension_confirmed = True
            else:
                self.dimension = _infer_openai_dim(self.model_name, self.settings.embedding_dim)
            self.status_note = "OpenAI-compatible embeddings active"
        else:
            self.provider_name = "hashed_tfidf"
            self.model_name = model_name or "hashed-tfidf-ngram-v1"
            self.dimension = int(dimension or self.settings.embedding_dim)
            self.is_fallback = True
            self._dimension_confirmed = True
            self.status_note = (
                "Non-neural deterministic hashed TF-IDF n-gram embeddings active (explicit/fallback)"
            )

    def _resolve_provider(self, requested: str) -> str:
        if requested == "openai":
            requested = "openai_compatible"

        if requested != "auto":
            if requested == "gemini" and not self.settings.gemini_api_key:
                raise ValueError("EMBEDDING_PROVIDER='gemini' requires GEMINI_API_KEY.")
            if requested == "torch_local":
                try:
                    import torch  # noqa: F401
                    import transformers  # noqa: F401
                except ImportError as exc:
                    raise ValueError(
                        "EMBEDDING_PROVIDER='torch_local' requires torch and transformers."
                    ) from exc
            if requested == "fastembed" and not _is_fastembed_available():
                raise ValueError("EMBEDDING_PROVIDER='fastembed' requested, but fastembed is not installed.")
            if requested == "openai_compatible" and not (
                self.settings.openai_embedding_base_url
                or self.settings.openai_base_url
                or self.settings.openai_api_key
            ):
                raise ValueError(
                    "EMBEDDING_PROVIDER='openai_compatible' requires OPENAI_EMBEDDING_BASE_URL, OPENAI_BASE_URL, or OPENAI_API_KEY."
                )
            return requested

        # Auto selection order: local multilingual FastEmbed -> Gemini -> OpenAI embeddings -> hashed_tfidf
        if _is_fastembed_available():
            return "fastembed"
        if self.settings.gemini_api_key:
            return "gemini"
        if self.settings.openai_base_url:
            return "openai_compatible"
        return "hashed_tfidf"

    def _get_gemini_client(self) -> Any:
        if self._gemini_client is None:
            from google import genai

            self._gemini_client = genai.Client(api_key=self.settings.gemini_api_key)
        return self._gemini_client

    def _torch_pooling_and_format(self) -> tuple[str, str]:
        low = (self.model_name or "").lower()
        if "qwen3" in low and "embedding" in low:
            return "last_token", "qwen3"
        if "e5" in low:
            return "mean", "e5"
        if "bge-m3" in low or "bge-" in low:
            return "cls", "plain"
        return "mean", "plain"

    def _get_torch_components(self) -> tuple[Any, Any, str]:
        if self._torch_model is None or self._torch_tokenizer is None:
            import torch
            from transformers import AutoModel, AutoTokenizer

            pooling, _ = self._torch_pooling_and_format()
            self._torch_device = "cuda" if torch.cuda.is_available() else "cpu"
            dtype = torch.float16 if self._torch_device == "cuda" else torch.float32
            padding_side = "left" if pooling == "last_token" else "right"
            self._torch_tokenizer = AutoTokenizer.from_pretrained(
                self.model_name, padding_side=padding_side
            )
            self._torch_model = AutoModel.from_pretrained(
                self.model_name, dtype=dtype
            ).to(self._torch_device)
            self._torch_model.eval()
        return self._torch_tokenizer, self._torch_model, self._torch_device

    def _embed_torch_sync(
        self,
        texts: list[str],
        *,
        is_query: bool,
        batch_size: int = 32,
        titles: Sequence[str | None] | None = None,
    ) -> list[list[float]]:
        import torch
        import torch.nn.functional as F

        with self._torch_lock:
            tokenizer, model, device = self._get_torch_components()
        pooling, fmt = self._torch_pooling_and_format()
        prepared: list[str] = []
        for idx, t in enumerate(texts):
            clean = (t or " ").strip()
            if is_query:
                if fmt == "qwen3":
                    prepared.append(
                        "Instruct: Given a legal question about Nepal law, retrieve relevant "
                        f"statutory sections and legal clauses that answer the query\nQuery: {clean}"
                    )
                elif fmt == "e5":
                    prepared.append(f"query: {clean}")
                else:
                    prepared.append(clean)
            else:
                title = (
                    str(titles[idx]).strip()
                    if titles is not None and idx < len(titles) and titles[idx]
                    else ""
                )
                body = f"{title}\n{clean}" if title and title.lower() != "none" else clean
                prepared.append(f"passage: {body}" if fmt == "e5" else body)

        vectors: list[list[float]] = []
        with self._torch_lock, torch.inference_mode():
            for start in range(0, len(prepared), max(1, batch_size)):
                batch = prepared[start : start + max(1, batch_size)]
                enc = tokenizer(
                    batch,
                    padding=True,
                    truncation=True,
                    max_length=512,
                    return_tensors="pt",
                ).to(device)
                hidden = model(**enc).last_hidden_state
                mask = enc["attention_mask"]
                if pooling == "cls":
                    pooled = hidden[:, 0]
                elif pooling == "last_token":
                    left_padded = bool((mask[:, -1].sum() == mask.shape[0]).item())
                    if left_padded:
                        pooled = hidden[:, -1]
                    else:
                        seq_lengths = mask.sum(dim=1) - 1
                        batch_idx = torch.arange(hidden.shape[0], device=hidden.device)
                        pooled = hidden[batch_idx, seq_lengths]
                else:
                    mask_exp = mask.unsqueeze(-1).expand(hidden.size()).float()
                    pooled = (hidden.float() * mask_exp).sum(dim=1) / mask_exp.sum(dim=1).clamp(min=1e-9)
                normed = F.normalize(pooled.float(), p=2, dim=1).cpu().tolist()
                vectors.extend(normed)
        if vectors:
            self.dimension = len(vectors[0])
            self._dimension_confirmed = True
        return vectors

    def _get_fastembed_model(self) -> Any:
        if self._fastembed_instance is None:
            if _FastEmbedTextEmbedding is None:
                raise RuntimeError("fastembed package is not installed")
            providers = _preferred_fastembed_providers()
            if providers:
                try:
                    self._fastembed_instance = _FastEmbedTextEmbedding(
                        model_name=self.model_name, providers=providers
                    )
                except Exception:
                    # CUDA EP can be listed yet fail to load (missing cuDNN/
                    # cuBLAS DLLs); retry explicitly on CPU instead of letting
                    # FastEmbed's AUTO device pick CUDA again.
                    self._fastembed_instance = _FastEmbedTextEmbedding(
                        model_name=self.model_name,
                        providers=["CPUExecutionProvider"],
                    )
            else:
                self._fastembed_instance = _FastEmbedTextEmbedding(
                    model_name=self.model_name
                )
        return self._fastembed_instance

    def _is_gemini_embedding_2(self) -> bool:
        return "embedding-2" in (self.model_name or "").lower()

    def _embed_gemini_batch_sync(
        self,
        texts: list[str],
        task_type: str,
        titles: Sequence[str | None] | None = None,
    ) -> list[list[float]]:
        from google.genai import types

        client = self._get_gemini_client()
        if self._is_gemini_embedding_2():
            # Gemini Embedding 2 does not accept `task_type` and aggregates a bare
            # list of strings into 1 vector; wrap each item in `types.Content` and
            # apply the official asymmetric task prompt prefix.
            if task_type == "RETRIEVAL_QUERY":
                contents = [
                    types.Content(
                        parts=[
                            types.Part.from_text(text=f"task: search result | query: {t}")
                        ]
                    )
                    for t in texts
                ]
            else:
                contents = []
                for idx, t in enumerate(texts):
                    raw_title = (
                        titles[idx]
                        if titles is not None and idx < len(titles) and titles[idx]
                        else "none"
                    )
                    contents.append(
                        types.Content(
                            parts=[
                                types.Part.from_text(text=f"title: {raw_title} | text: {t}")
                            ]
                        )
                    )
            response = client.models.embed_content(
                model=self.model_name,
                contents=contents,
                config=types.EmbedContentConfig(
                    output_dimensionality=self.dimension,
                ),
            )
            return [_l2_normalize(item.values) for item in response.embeddings]

        response = client.models.embed_content(
            model=self.model_name,
            contents=texts,
            config=types.EmbedContentConfig(
                task_type=task_type,
                output_dimensionality=self.dimension,
            ),
        )
        return [_l2_normalize(item.values) for item in response.embeddings]

    @staticmethod
    def _is_rate_limit_error(exc: Exception) -> bool:
        msg = f"{type(exc).__name__} {exc}".lower()
        return "429" in msg or "resource_exhausted" in msg or "quota" in msg or "rate limit" in msg

    @staticmethod
    def _extract_retry_delay_seconds(exc: Exception, attempt: int) -> float:
        match = _RETRY_DELAY_RE.search(str(exc))
        if match:
            try:
                parsed = float(match.group(1))
                return min(max(parsed + 2.0, 5.0), 75.0)
            except ValueError:
                pass
        return min(60.0 + attempt * 5.0, 75.0)

    async def _embed_gemini_with_retry(
        self,
        texts: list[str],
        task_type: str,
        max_attempts: int = 4,
        titles: Sequence[str | None] | None = None,
    ) -> list[list[float]]:
        for attempt in range(max_attempts):
            try:
                return await asyncio.to_thread(
                    self._embed_gemini_batch_sync, texts, task_type, titles
                )
            except Exception as exc:
                if attempt >= max_attempts - 1:
                    raise
                if self._is_rate_limit_error(exc):
                    delay = self._extract_retry_delay_seconds(exc, attempt)
                    logger.warning(
                        "Gemini embedding rate-limited (attempt %d/%d); sleeping %.1fs before retry",
                        attempt + 1,
                        max_attempts,
                        delay,
                    )
                else:
                    delay = min(1.0 * (2**attempt), 8.0)
                    logger.warning(
                        "Gemini embedding transient error (%s, attempt %d/%d); retrying in %.1fs",
                        type(exc).__name__,
                        attempt + 1,
                        max_attempts,
                        delay,
                    )
                await asyncio.sleep(delay)
        raise RuntimeError("Unreachable Gemini embedding retry exit")

    def _embed_fastembed_sync(
        self, texts: list[str], is_query: bool, batch_size: int = 64
    ) -> list[list[float]]:
        model = self._get_fastembed_model()
        if is_query and hasattr(model, "query_embed"):
            raw_vectors = list(model.query_embed(texts))
        else:
            raw_vectors = list(model.embed(texts, batch_size=max(int(batch_size), 1)))
        vectors = [_l2_normalize(vec.tolist() if hasattr(vec, "tolist") else vec) for vec in raw_vectors]
        if vectors and len(vectors[0]) != self.dimension:
            self.dimension = len(vectors[0])
        self._dimension_confirmed = True
        return vectors

    async def _embed_openai_batch(self, texts: list[str]) -> list[list[float]]:
        from openai import AsyncOpenAI

        client_kwargs: dict[str, Any] = {
            "api_key": self.settings.openai_api_key or "not-needed",
            "timeout": float(self.settings.llm_timeout),
        }
        embed_base_url = self.settings.openai_embedding_base_url or self.settings.openai_base_url
        if embed_base_url:
            client_kwargs["base_url"] = embed_base_url

        client = AsyncOpenAI(**client_kwargs)
        try:
            kwargs: dict[str, Any] = {
                "model": self.model_name,
                "input": texts,
            }
            if self.model_name.startswith("text-embedding-3-"):
                kwargs["dimensions"] = self.dimension

            try:
                response = await client.embeddings.create(**kwargs)
            except Exception as exc:
                # Some custom OpenAI-compatible gateways reject the optional `dimensions` arg
                if "dimensions" in kwargs and "dimension" in str(exc).lower():
                    kwargs.pop("dimensions", None)
                    response = await client.embeddings.create(**kwargs)
                else:
                    raise

            sorted_data = sorted(response.data, key=lambda item: item.index)
            vectors = [_l2_normalize(item.embedding) for item in sorted_data]
            if vectors and not self._dimension_confirmed:
                self.dimension = len(vectors[0])
                self._dimension_confirmed = True
            return vectors
        finally:
            await client.close()

    def _embed_hashed_tfidf_sync(self, texts: list[str]) -> list[list[float]]:
        dim = self.dimension
        vectors: list[list[float]] = []

        for text in texts:
            vec = [0.0] * dim
            tokens = tokenize_legal_text(text, remove_stopwords=False)
            counts: dict[str, int] = {}

            for tok in tokens:
                counts[f"w:{tok}"] = counts.get(f"w:{tok}", 0) + 1
                # Character 3-grams and 4-grams help Nepglish/Devanagari morphological matching
                if len(tok) >= 3:
                    padded = f"^{tok}$"
                    for n in (3, 4):
                        if len(padded) >= n:
                            for idx in range(len(padded) - n + 1):
                                gram = f"g{n}:{padded[idx : idx + n]}"
                                counts[gram] = counts.get(gram, 0) + 1

            for feature, count in counts.items():
                digest = hashlib.blake2b(feature.encode("utf-8"), digest_size=8).digest()
                raw_int = int.from_bytes(digest, "little", signed=False)
                bucket = raw_int % dim
                sign = 1.0 if ((raw_int >> 63) & 1) == 0 else -1.0
                weight = (1.0 + math.log(count)) * (1.4 if feature.startswith("w:") else 0.6)
                vec[bucket] += sign * weight

            vectors.append(_l2_normalize(vec))
        return vectors

    async def ensure_dimension(self) -> int:
        """Confirm actual vector dimension by probing when the backend dimension is dynamic."""
        if not self._dimension_confirmed:
            vec = await self.embed_query("dimension probe")
            if vec:
                self.dimension = len(vec)
                self._dimension_confirmed = True
        return self.dimension

    async def embed_documents(
        self,
        texts: Sequence[str],
        batch_size: int = 64,
        titles: Sequence[str | None] | None = None,
    ) -> list[list[float]]:
        """Embed a sequence of document texts into L2-normalized dense vectors."""
        if not texts:
            return []

        if self.provider_name == "gemini":
            effective_batch_size = min(batch_size, 50)
        elif self.provider_name == "fastembed" and "CUDAExecutionProvider" not in _preferred_fastembed_providers():
            # Large ONNX batches spike host memory without a GPU to absorb them.
            effective_batch_size = min(batch_size, 64)
        else:
            effective_batch_size = batch_size
        sanitized = [t if (t and t.strip()) else " " for t in texts]
        results: list[list[float]] = []

        for start in range(0, len(sanitized), effective_batch_size):
            batch = sanitized[start : start + effective_batch_size]
            batch_titles = (
                titles[start : start + effective_batch_size] if titles is not None else None
            )
            if self.provider_name == "gemini":
                vecs = await self._embed_gemini_with_retry(
                    batch, "RETRIEVAL_DOCUMENT", titles=batch_titles
                )
            elif self.provider_name == "torch_local":
                vecs = await asyncio.to_thread(
                    self._embed_torch_sync,
                    batch,
                    is_query=False,
                    batch_size=min(effective_batch_size, 32),
                    titles=batch_titles,
                )
            elif self.provider_name == "fastembed":
                vecs = await asyncio.to_thread(
                    self._embed_fastembed_sync, batch, False, effective_batch_size
                )
            elif self.provider_name == "openai_compatible":
                vecs = await self._embed_openai_batch(batch)
            else:
                vecs = self._embed_hashed_tfidf_sync(batch)
            results.extend(vecs)

        return results

    async def embed_query(self, text: str) -> list[float]:
        """Embed a single search query into an L2-normalized dense vector (cached by model & text)."""
        sanitized = text if (text and text.strip()) else " "
        cache_key = stable_cache_key(
            self.provider_name,
            self.model_name,
            self.dimension,
            normalize_cache_text(sanitized),
        )
        hit, cached = cache_manager.embeddings.get(cache_key)
        if hit and cached is not None:
            observability.record_cache("embeddings", "HIT")
            observability.record_stage("embedding_ms", 0.0)
            return list(cached)
        observability.record_cache("embeddings", "MISS")
        t0 = time.perf_counter()
        if self.provider_name == "gemini":
            vecs = await self._embed_gemini_with_retry([sanitized], "RETRIEVAL_QUERY")
            vec = vecs[0]
        elif self.provider_name == "torch_local":
            vecs = await asyncio.to_thread(
                self._embed_torch_sync, [sanitized], is_query=True, batch_size=1
            )
            vec = vecs[0]
        elif self.provider_name == "fastembed":
            vecs = await asyncio.to_thread(self._embed_fastembed_sync, [sanitized], True, 1)
            vec = vecs[0]
        elif self.provider_name == "openai_compatible":
            _, fmt = self._torch_pooling_and_format()
            query_input = (
                "Instruct: Given a legal question about Nepal law, retrieve relevant "
                f"statutory sections and legal clauses that answer the query\nQuery: {sanitized}"
                if fmt == "qwen3"
                else sanitized
            )
            vecs = await self._embed_openai_batch([query_input])
            vec = vecs[0]
        else:
            vec = self._embed_hashed_tfidf_sync([sanitized])[0]
        observability.record_stage("embedding_ms", (time.perf_counter() - t0) * 1000.0)
        if vec:
            cache_manager.embeddings.set(cache_key, list(vec))
        return vec

    def metadata(self) -> dict[str, Any]:
        """Return diagnostic metadata describing the active embedding provider."""
        return {
            "provider": self.provider_name,
            "model": self.model_name,
            "dimension": self.dimension,
            "is_fallback": self.is_fallback,
            "note": self.status_note,
        }


def create_embedding_provider(
    settings: Settings | None = None,
    *,
    provider: str | None = None,
    model_name: str | None = None,
    dimension: int | None = None,
) -> EmbeddingProvider:
    """Factory creating an `EmbeddingProvider` from runtime `Settings`."""
    return EmbeddingProvider(
        settings=settings,
        provider=provider,
        model_name=model_name,
        dimension=dimension,
    )
