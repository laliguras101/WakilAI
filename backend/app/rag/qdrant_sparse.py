"""Feature-flagged Qdrant native sparse BM25 helper (companion collection).

Uses WakilAI's exact `tokenize_legal_text()` Nepali/Nepglish tokens mapped to
deterministic 31-bit integer indices so Qdrant's native IDF sparse modifier
preserves exact Nepalese legal vocabulary and section-number matching without
touching existing 1024-dim dense embeddings.

Stays OFF by default (`BM25_BACKEND=legacy`) until parity checks confirm zero
recall/ranking regression against `BM25Store`.
"""

from __future__ import annotations

import hashlib
from collections import Counter
from typing import Any, Sequence

from qdrant_client import QdrantClient, models

from app.rag.bm25_store import _chunk_index_text, _enum_str, normalize_nepali_digits, tokenize_legal_text

DEFAULT_SPARSE_COLLECTION = "wakil_nepal_laws_sparse_bm25"
SPARSE_VECTOR_NAME = "bm25"


def token_to_sparse_index(token: str) -> int:
    """Deterministically hash a Nepali/Nepglish token to a non-negative 31-bit int."""
    digest = hashlib.blake2b(token.encode("utf-8"), digest_size=4).digest()
    return int.from_bytes(digest, "little") & 0x7FFFFFFF


def encode_sparse_tokens(tokens: Sequence[str]) -> models.SparseVector:
    """Convert legal tokens into a deduplicated Qdrant SparseVector (term counts)."""
    counts = Counter(token_to_sparse_index(t) for t in tokens if t)
    if not counts:
        return models.SparseVector(indices=[], values=[])
    items = sorted(counts.items())
    return models.SparseVector(
        indices=[idx for idx, _ in items],
        values=[float(cnt) for _, cnt in items],
    )


def encode_chunk_sparse(chunk: dict[str, Any]) -> models.SparseVector:
    normalized = dict(chunk)
    if normalized.get("category") is not None:
        normalized["category"] = _enum_str(normalized["category"])
    if normalized.get("section_num"):
        normalized["section_num"] = normalize_nepali_digits(str(normalized["section_num"])).strip()
    tokens = tokenize_legal_text(_chunk_index_text(normalized), remove_stopwords=True)
    return encode_sparse_tokens(tokens)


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
    for field_name in ("doc_id", "category", "act_name", "language", "section_num"):
        try:
            client.create_payload_index(
                collection_name=collection_name,
                field_name=field_name,
                field_schema=models.PayloadSchemaType.KEYWORD,
            )
        except Exception:
            pass
    return collection_name


def search_sparse_bm25(
    client: QdrantClient,
    query: str,
    *,
    collection_name: str = DEFAULT_SPARSE_COLLECTION,
    limit: int = 10,
    query_filter: models.Filter | None = None,
) -> list[dict[str, Any]]:
    """Query the companion Qdrant sparse BM25 collection with exact legal tokenization."""
    tokens = tokenize_legal_text(query, remove_stopwords=True)
    vec = encode_sparse_tokens(tokens)
    if not vec.indices:
        return []
    res = client.query_points(
        collection_name=collection_name,
        query=vec,
        using=SPARSE_VECTOR_NAME,
        query_filter=query_filter,
        limit=max(1, int(limit)),
        with_payload=True,
    )
    out: list[dict[str, Any]] = []
    for pt in res.points or []:
        payload = dict(pt.payload or {})
        payload["score"] = float(pt.score or 0.0)
        out.append(payload)
    return out
