"""Migrate embedded Qdrant (`data/qdrant_qwen3`) to local Qdrant Server (`http://127.0.0.1:6333`).

Reads every point + vector + payload via scroll (preserving exact IDs, vectors,
and cosine distance), creates the target collection if missing, uploads in
batches of 256, and verifies exact point-count parity. Keeps the embedded
directory intact as a backup.
"""

from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path

from qdrant_client import QdrantClient
from qdrant_client.models import Distance, PointStruct, VectorParams

BACKEND_DIR = Path(__file__).resolve().parents[1]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source-path", default=str(BACKEND_DIR / "data" / "qdrant_qwen3"))
    parser.add_argument("--target-url", default="http://127.0.0.1:6333")
    parser.add_argument("--collection", default="wakil_nepal_laws_local_qwen3_1024")
    parser.add_argument("--batch-size", type=int, default=256)
    args = parser.parse_args()

    t0 = time.perf_counter()
    src = QdrantClient(path=args.source_path)
    dst = QdrantClient(url=args.target_url, timeout=60)

    src_info = src.get_collection(args.collection)
    src_count = int(src_info.points_count or 0)
    vec_cfg = src_info.config.params.vectors
    dim = int(vec_cfg.size)  # type: ignore[union-attr]
    dist = vec_cfg.distance or Distance.COSINE  # type: ignore[union-attr]
    print(f"Source '{args.collection}': {src_count} points, dim={dim}, dist={dist}", flush=True)

    existing = {c.name for c in dst.get_collections().collections}
    if args.collection not in existing:
        dst.create_collection(
            collection_name=args.collection,
            vectors_config=VectorParams(size=dim, distance=dist),
        )
        print(f"Created target collection '{args.collection}' on {args.target_url}", flush=True)
    else:
        dst_cnt = int(dst.get_collection(args.collection).points_count or 0)
        if dst_cnt == src_count:
            print(f"Target already has {dst_cnt}/{src_count} points; nothing to do.", flush=True)
            src.close()
            dst.close()
            return 0
        print(f"Resuming/overwriting target collection (current={dst_cnt})", flush=True)

    offset = None
    migrated = 0
    while True:
        records, offset = src.scroll(
            collection_name=args.collection,
            limit=args.batch_size,
            offset=offset,
            with_payload=True,
            with_vectors=True,
        )
        if not records:
            break
        points = [
            PointStruct(id=r.id, vector=r.vector, payload=r.payload)
            for r in records
        ]
        dst.upsert(collection_name=args.collection, points=points, wait=True)
        migrated += len(points)
        if migrated % 5120 == 0 or offset is None:
            print(f"  migrated {migrated}/{src_count} ({100*migrated/max(1,src_count):.1f}%)", flush=True)
        if offset is None:
            break

    dst_count = int(dst.get_collection(args.collection).points_count or 0)
    src.close()
    dst.close()
    dt = time.perf_counter() - t0
    print(f"DONE: source={src_count} target={dst_count} in {dt:.1f}s", flush=True)
    if dst_count != src_count:
        print("MISMATCH!", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
