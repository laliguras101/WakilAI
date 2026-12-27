"""Embed structured NKP Supreme Court rulings from SQLite into a dedicated Qdrant collection.

Collection name: ``wakil_nkp_precedents_local_qwen3_1024`` (1024-dim cosine, Qwen3-Embedding-0.6B).
Keeps the primary statutory RAG collection (``wakil_nepal_laws_local_qwen3_1024``) 100% untouched.
"""

from __future__ import annotations

import argparse
import asyncio
import sqlite3
import sys
import time
import uuid
from pathlib import Path
from typing import Any

_BACKEND_ROOT = Path(__file__).resolve().parents[1]
if str(_BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(_BACKEND_ROOT))

from qdrant_client import QdrantClient, models

from app.config import get_settings
from app.rag.embeddings import create_embedding_provider

DEFAULT_COLLECTION = "wakil_nkp_precedents_local_qwen3_1024"


def build_nkp_embed_text(row: dict[str, Any]) -> str:
    """Construct rich bilingual text for dense semantic embedding of one NKP ruling."""
    parts = [
        str(row.get("decision_id") or "").strip(),
        str(row.get("title") or "").strip(),
        f"Year BS: {row['year_bs']}" if row.get("year_bs") else "",
        f"Case No: {row['case_no']}" if row.get("case_no") else "",
        f"Parties: {row['parties']}" if row.get("parties") else "",
        f"Related Laws: {row['related_laws']}" if row.get("related_laws") else "",
        f"Cited Precedents: {row['cited_precedents']}" if row.get("cited_precedents") else "",
        str(row.get("snippet") or "").strip(),
    ]
    return " | ".join(p for p in parts if p)[:1800]


def _point_id(decision_key: str) -> str:
    return str(uuid.uuid5(uuid.NAMESPACE_URL, f"wakil-nkp:{decision_key}"))


def load_nkp_rows(db_path: Path) -> list[dict[str, Any]]:
    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    conn.row_factory = sqlite3.Row
    try:
        rows = conn.execute(
            """
            SELECT id, decision_key, decision_id, title, snippet, url, domain,
                   year_bs, volume, issue, decision_date, case_no, judges,
                   parties, related_laws, cited_precedents
            FROM nkp_precedents
            ORDER BY id ASC
            """
        ).fetchall()
        return [dict(r) for r in rows]
    finally:
        conn.close()


async def _run(args: argparse.Namespace) -> int:
    db_path = Path(args.db)
    if not db_path.is_file():
        print(f"ERROR: NKP database not found at {db_path}", file=sys.stderr)
        return 1

    rows = load_nkp_rows(db_path)
    print(f"Loaded {len(rows)} NKP precedents from {db_path}.", flush=True)
    if not rows:
        print("No rows to embed.")
        return 0

    settings = get_settings()
    embedder = create_embedding_provider(settings)
    dim = int(settings.embedding_dim)
    print(
        f"Using embedder={settings.embedding_provider} model={settings.torch_embedding_model} dim={dim}",
        flush=True,
    )

    client = QdrantClient(url=args.qdrant_url, timeout=60)
    existing = {c.name for c in client.get_collections().collections}
    if args.recreate and args.collection in existing:
        client.delete_collection(args.collection)
        existing.remove(args.collection)

    if args.collection not in existing:
        client.create_collection(
            collection_name=args.collection,
            vectors_config=models.VectorParams(size=dim, distance=models.Distance.COSINE),
        )
        for field_name in ("decision_id", "year_bs", "case_no"):
            try:
                client.create_payload_index(
                    collection_name=args.collection,
                    field_name=field_name,
                    field_schema=models.PayloadSchemaType.KEYWORD,
                )
            except Exception:
                pass
        print(f"Created Qdrant collection: {args.collection}", flush=True)
    else:
        print(f"Reusing existing Qdrant collection: {args.collection}", flush=True)

    t0 = time.perf_counter()
    batch_size = max(1, int(args.batch_size))
    upserted = 0
    for start in range(0, len(rows), batch_size):
        batch = rows[start : start + batch_size]
        texts = [build_nkp_embed_text(r) for r in batch]
        vectors = await embedder.embed_documents(texts)
        points = [
            models.PointStruct(
                id=_point_id(str(r.get("decision_key") or r.get("url") or r.get("id"))),
                vector=vec,
                payload={
                    "id": str(r.get("id") or ""),
                    "decision_key": str(r.get("decision_key") or ""),
                    "decision_id": str(r.get("decision_id") or ""),
                    "title": str(r.get("title") or ""),
                    "snippet": str(r.get("snippet") or ""),
                    "url": str(r.get("url") or ""),
                    "domain": str(r.get("domain") or "nkp.gov.np"),
                    "year_bs": str(r.get("year_bs") or ""),
                    "volume": str(r.get("volume") or ""),
                    "issue": str(r.get("issue") or ""),
                    "decision_date": str(r.get("decision_date") or ""),
                    "case_no": str(r.get("case_no") or ""),
                    "judges": str(r.get("judges") or ""),
                    "parties": str(r.get("parties") or ""),
                    "related_laws": str(r.get("related_laws") or ""),
                    "cited_precedents": str(r.get("cited_precedents") or ""),
                    "source": "nkp_qdrant",
                },
            )
            for r, vec in zip(batch, vectors)
        ]
        client.upsert(collection_name=args.collection, points=points, wait=True)
        upserted += len(points)
        if upserted <= batch_size or upserted % 320 == 0 or upserted == len(rows):
            elapsed = time.perf_counter() - t0
            print(
                f"  Embedded & upserted {upserted}/{len(rows)} ({upserted / max(0.1, elapsed):.1f} docs/s)",
                flush=True,
            )

    info = client.get_collection(args.collection)
    print(f"DONE: collection={args.collection} points={info.points_count} in {time.perf_counter() - t0:.1f}s", flush=True)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Embed NKP rulings into dedicated Qdrant collection.")
    parser.add_argument("--db", default="backend/data/nkp_cache.db")
    parser.add_argument("--collection", default=DEFAULT_COLLECTION)
    parser.add_argument("--qdrant-url", default="http://127.0.0.1:6333")
    parser.add_argument("--batch-size", type=int, default=32)
    parser.add_argument("--recreate", action="store_true")
    args = parser.parse_args()
    return asyncio.run(_run(args))


if __name__ == "__main__":
    raise SystemExit(main())
