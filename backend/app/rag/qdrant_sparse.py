"""Feature-flagged Qdrant native sparse BM25 helper (companion collection).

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
from collections import Counter
from typing import Any, Sequence

from qdrant_client import QdrantClient, models

from app.rag.bm25_store import (
    _chunk_index_text,
    _enum_str,
    expand_query_tokens,
    extract_section_numbers,
    normalize_nepali_digits,
    tokenize_legal_text,
)

DEFAULT_SPARSE_COLLECTION = "wakil_nepal_laws_sparse_bm25"
SPARSE_VECTOR_NAME = "bm25"
BM25_K1 = 1.5
BM25_B = 0.75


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

    ranked = sorted(merged.values(), key=lambda x: x["bm25_score"], reverse=True)
    return ranked[:limit]
