"""Build companion Qdrant sparse BM25 collection & benchmark recall/latency parity.

Never alters `wakil_nepal_laws_local_qwen3_1024` or live `BM25_BACKEND=legacy` traffic.
"""

from __future__ import annotations

import statistics
import time
import uuid
from pathlib import Path

from qdrant_client import QdrantClient, models

from app.rag.bm25_store import BM25Store
from app.rag.qdrant_sparse import (
    DEFAULT_SPARSE_COLLECTION,
    SPARSE_VECTOR_NAME,
    encode_chunk_sparse,
    ensure_sparse_collection,
    search_sparse_bm25,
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


def build_sparse(client: QdrantClient, *, batch_size: int = 250) -> int:
    ensure_sparse_collection(client, DEFAULT_SPARSE_COLLECTION)
    offset = None
    total = 0
    while True:
        pts, offset = client.scroll(
            collection_name=DENSE_COLLECTION,
            limit=batch_size,
            offset=offset,
            with_payload=True,
            with_vectors=False,
        )
        if not pts:
            break
        batch = []
        for p in pts:
            payload = dict(p.payload or {})
            cid = str(payload.get("chunk_id") or p.id)
            payload["chunk_id"] = cid
            vec = encode_chunk_sparse(payload)
            batch.append(
                models.PointStruct(
                    id=_point_id(cid),
                    vector={SPARSE_VECTOR_NAME: vec},
                    payload=payload,
                )
            )
        client.upsert(collection_name=DEFAULT_SPARSE_COLLECTION, points=batch, wait=True)
        total += len(batch)
        if total % 10000 < batch_size or offset is None:
            print(f"UPSERTED={total}", flush=True)
        if offset is None:
            break
    return total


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
