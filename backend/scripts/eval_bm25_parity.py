"""Rebuild companion Qdrant sparse BM25 collection with Okapi k1/b norm & eval parity."""

from __future__ import annotations

import statistics
import time
import uuid
from pathlib import Path

from qdrant_client import QdrantClient, models

from app.rag.bm25_store import BM25Store, normalize_nepali_digits
from app.rag.qdrant_sparse import (
    DEFAULT_SPARSE_COLLECTION,
    SPARSE_VECTOR_NAME,
    encode_bm25_doc_tokens,
    ensure_sparse_collection,
    search_sparse_bm25,
    tokenize_chunk,
)

DENSE_COLLECTION = "wakil_nepal_laws_local_qwen3_1024"

SAMPLE_QUERIES = [
    "Muluki Criminal Code section 177 murder penalty",
    "मुलुकी देवानी संहिता अंशबण्डा दफा",
    "cheque bounce Banking Offence Act Nepal",
    "bail procedure Muluki Criminal Procedure Code 2074",
    "जग्गा दर्ता र मोही हक सम्बन्धी व्यवस्था",
    "fundamental rights Constitution of Nepal article 17",
    "landlord tenant eviction house rent Nepal law",
    "company registration Office of Company Registrar Nepal",
    "cyber crime Electronic Transactions Act section 47",
    "विवाह दर्ता र सम्बन्ध विच्छेद कानुन",
]


def _point_id(chunk_id: str) -> str:
    try:
        return str(uuid.UUID(str(chunk_id)))
    except ValueError:
        return str(uuid.uuid5(uuid.NAMESPACE_URL, f"wakil-point:{chunk_id}"))


def build_sparse(client: QdrantClient, *, batch_size: int = 500) -> int:
    # Recreate companion collection cleanly so old raw-TF weights are replaced.
    if client.collection_exists(DEFAULT_SPARSE_COLLECTION):
        client.delete_collection(DEFAULT_SPARSE_COLLECTION)
    ensure_sparse_collection(client, DEFAULT_SPARSE_COLLECTION)

    # Pass 1: tokenize chunks & compute exact corpus avgdl.
    docs: list[tuple[str, dict, list[str]]] = []
    offset = None
    total_tokens = 0
    while True:
        pts, offset = client.scroll(
            collection_name=DENSE_COLLECTION,
            limit=1000,
            offset=offset,
            with_payload=True,
            with_vectors=False,
        )
        if not pts:
            break
        for p in pts:
            payload = dict(p.payload or {})
            cid = str(payload.get("chunk_id") or p.id)
            payload["chunk_id"] = cid
            if payload.get("section_num"):
                payload["section_num"] = normalize_nepali_digits(str(payload["section_num"])).strip()
            toks = tokenize_chunk(payload)
            docs.append((cid, payload, toks))
            total_tokens += len(toks)
        if offset is None:
            break

    avgdl = total_tokens / max(1, len(docs))
    print(f"DOCS={len(docs)} AVGDL={avgdl:.2f}", flush=True)

    # Pass 2: upsert Okapi BM25 TF/length-normalized sparse vectors.
    for start in range(0, len(docs), batch_size):
        chunk_slice = docs[start : start + batch_size]
        batch = [
            models.PointStruct(
                id=_point_id(cid),
                vector={SPARSE_VECTOR_NAME: encode_bm25_doc_tokens(toks, avgdl=avgdl)},
                payload=payload,
            )
            for cid, payload, toks in chunk_slice
        ]
        client.upsert(collection_name=DEFAULT_SPARSE_COLLECTION, points=batch, wait=True)
        done = start + len(batch)
        if done % 10000 < batch_size or done == len(docs):
            print(f"UPSERTED={done}", flush=True)
    return len(docs)


def eval_parity(client: QdrantClient, bm25_path: Path, limit: int = 10) -> None:
    legacy = BM25Store(index_path=bm25_path)
    overlaps: list[float] = []
    legacy_ms: list[float] = []
    sparse_ms: list[float] = []

    for q in SAMPLE_QUERIES:
        t0 = time.perf_counter()
        l_hits = legacy.search_bm25(q, limit=limit)
        legacy_ms.append((time.perf_counter() - t0) * 1000.0)

        t1 = time.perf_counter()
        s_hits = search_sparse_bm25(client, q, collection_name=DEFAULT_SPARSE_COLLECTION, limit=limit)
        sparse_ms.append((time.perf_counter() - t1) * 1000.0)

        l_ids = {str(h.get("chunk_id")) for h in l_hits}
        s_ids = {str(h.get("chunk_id")) for h in s_hits}
        ov = len(l_ids & s_ids) / max(1, len(l_ids))
        overlaps.append(ov)
        print(f"OVERLAP={ov:.2f} LEGACY={legacy_ms[-1]:.1f}ms SPARSE={sparse_ms[-1]:.1f}ms Q={q[:45]}")

    print(
        f"\nSUMMARY: avg_overlap@{limit}={statistics.mean(overlaps):.3f} "
        f"legacy_p50={statistics.median(legacy_ms):.1f}ms "
        f"sparse_p50={statistics.median(sparse_ms):.1f}ms"
    )


if __name__ == "__main__":
    qc = QdrantClient(url="http://wakil-qdrant:6333", prefer_grpc=True, timeout=60)
    count = build_sparse(qc)
    print(f"SPARSE_TOTAL={count}")
    eval_parity(qc, Path("/app/data/bm25_index.json"))
