"""Fast RTX 4060 GPU blue-green Qdrant indexer for top-tier open multilingual embeddings.

Supports:
  - `Qwen/Qwen3-Embedding-0.6B` (1024-dim, last-token pooling, official instruction prompt)
  - `BAAI/bge-m3` (1024-dim, CLS pooling)
  - `intfloat/multilingual-e5-large` (1024-dim, mean pooling, `query:`/`passage:` prefix)

Reads clean chunks straight from `data/bm25_index.json` (no re-chunking, zero mutation
of `data/qdrant` or `bm25_index.json`), sorts pending batches by length for 2-3x GPU
throughput, uses `fp16` on CUDA (falls back cleanly to CPU if unavailable), and is
fully resumable.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path
from typing import Any

_BACKEND_ROOT = Path(__file__).resolve().parents[1]
if str(_BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(_BACKEND_ROOT))

import torch
import torch.nn.functional as F
from transformers import AutoModel, AutoTokenizer

from app.config import get_settings
from app.rag.qdrant_store import QdrantVectorStore, _to_qdrant_point_id, build_collection_name


def _detect_pooling_and_format(model_name: str) -> tuple[str, str]:
    low = model_name.lower()
    if "qwen3" in low and "embedding" in low:
        return "last_token", "qwen3"
    if "e5" in low:
        return "mean", "e5"
    if "bge-m3" in low or "bge-" in low:
        return "cls", "plain"
    return "mean", "plain"


def _format_doc(chunk: dict[str, Any], fmt: str) -> str:
    act = str(chunk.get("act_name") or "").strip()
    sec_num = str(chunk.get("section_num") or "").strip()
    sec_title = str(chunk.get("section_title") or "").strip()
    text = str(chunk.get("text") or " ").strip()
    header_parts = [p for p in (act, f"Sec. {sec_num}" if sec_num else "", sec_title) if p]
    header = " - ".join(header_parts)
    combined = f"{header}\n{text}" if header else text
    if fmt == "e5":
        return f"passage: {combined}"
    return combined


def _pool(hidden: torch.Tensor, mask: torch.Tensor, mode: str) -> torch.Tensor:
    if mode == "cls":
        return hidden[:, 0]
    if mode == "last_token":
        # Works identically for left- and right-padded sequences.
        left_padded = bool((mask[:, -1].sum() == mask.shape[0]).item())
        if left_padded:
            return hidden[:, -1]
        seq_lengths = mask.sum(dim=1) - 1
        batch_idx = torch.arange(hidden.shape[0], device=hidden.device)
        return hidden[batch_idx, seq_lengths]
    # mean pooling
    mask_exp = mask.unsqueeze(-1).expand(hidden.size()).float()
    return (hidden.float() * mask_exp).sum(dim=1) / mask_exp.sum(dim=1).clamp(min=1e-9)


def _load_existing_point_ids(store: QdrantVectorStore) -> set[str]:
    if not store.client.collection_exists(store.collection_name):
        return set()
    existing: set[str] = set()
    next_offset: Any = None
    while True:
        records, next_offset = store.client.scroll(
            collection_name=store.collection_name,
            limit=2000,
            offset=next_offset,
            with_payload=False,
            with_vectors=False,
        )
        for rec in records:
            existing.add(str(rec.id))
        if next_offset is None or not records:
            break
    return existing


def main() -> int:
    parser = argparse.ArgumentParser(description="Build local GPU Qdrant collection from BM25 chunks.")
    parser.add_argument("--bm25", default="data/bm25_index.json")
    parser.add_argument("--model", default="Qwen/Qwen3-Embedding-0.6B")
    parser.add_argument("--provider-tag", default="local_qwen3")
    parser.add_argument("--out", default="data/qdrant_qwen3")
    parser.add_argument("--batch-size", type=int, default=64)
    parser.add_argument("--max-length", type=int, default=512)
    parser.add_argument("--upsert-every", type=int, default=512)
    parser.add_argument("--limit", type=int, default=0)
    args = parser.parse_args()

    device = "cuda" if torch.cuda.is_available() else "cpu"
    dtype = torch.float16 if device == "cuda" else torch.float32
    pooling, fmt = _detect_pooling_and_format(args.model)
    print(f"Device={device} dtype={dtype} model={args.model} pooling={pooling} fmt={fmt}", flush=True)
    if device == "cuda":
        print(f"GPU: {torch.cuda.get_device_name(0)}", flush=True)

    print(f"Loading tokenizer & model {args.model} ...", flush=True)
    padding_side = "left" if pooling == "last_token" else "right"
    tokenizer = AutoTokenizer.from_pretrained(args.model, padding_side=padding_side)
    model = AutoModel.from_pretrained(args.model, dtype=dtype).to(device)
    model.eval()

    # Probe exact output dimension
    with torch.inference_mode():
        probe = tokenizer(["dimension probe"], padding=True, truncation=True, max_length=32, return_tensors="pt").to(device)
        out_probe = model(**probe)
        vec_probe = F.normalize(_pool(out_probe.last_hidden_state, probe["attention_mask"], pooling).float(), p=2, dim=1)
        dim = int(vec_probe.shape[1])
    print(f"Confirmed embedding dimension: {dim}", flush=True)

    settings = get_settings()
    raw = json.loads(Path(args.bm25).read_text(encoding="utf-8"))
    all_chunks: list[dict[str, Any]] = list(raw.get("chunks") or [])
    total = len(all_chunks)
    out_path = Path(args.out)
    collection_name = build_collection_name(settings.qdrant_collection_prefix, args.provider_tag, dim)

    store = QdrantVectorStore(
        settings,
        embedding_provider=args.provider_tag,
        dimension=dim,
        collection_name=collection_name,
        qdrant_path=out_path,
        qdrant_url="",
    )
    store.ensure_collection(dimension=dim)
    existing_ids = _load_existing_point_ids(store)
    pending = [c for c in all_chunks if _to_qdrant_point_id(str(c.get("chunk_id") or "")) not in existing_ids]
    if args.limit > 0:
        pending = pending[: args.limit]
    print(
        f"Collection={collection_name} @ {out_path} | total={total:,} existing={len(existing_ids):,} pending={len(pending):,}",
        flush=True,
    )
    if not pending:
        store.close()
        return 0

    # Length-sort pending chunks for minimal padding overhead (2-3x faster on GPU).
    formatted_pairs = [(_format_doc(c, fmt), c) for c in pending]
    formatted_pairs.sort(key=lambda pair: len(pair[0]))

    bs = max(1, args.batch_size)
    t0 = time.perf_counter()
    embedded = 0
    buf_chunks: list[dict[str, Any]] = []
    buf_vecs: list[list[float]] = []

    try:
        with torch.inference_mode():
            for start in range(0, len(formatted_pairs), bs):
                batch_pairs = formatted_pairs[start : start + bs]
                texts = [p[0] for p in batch_pairs]
                chunks = [p[1] for p in batch_pairs]
                enc = tokenizer(
                    texts,
                    padding=True,
                    truncation=True,
                    max_length=args.max_length,
                    return_tensors="pt",
                ).to(device)
                outputs = model(**enc)
                pooled = _pool(outputs.last_hidden_state, enc["attention_mask"], pooling)
                normed = F.normalize(pooled.float(), p=2, dim=1).cpu().tolist()
                buf_chunks.extend(chunks)
                buf_vecs.extend(normed)
                embedded += len(chunks)

                if len(buf_chunks) >= args.upsert_every or embedded == len(formatted_pairs):
                    store.upsert_chunks(buf_chunks, buf_vecs, batch_size=256)
                    buf_chunks.clear()
                    buf_vecs.clear()
                    elapsed = time.perf_counter() - t0
                    rate = embedded / max(elapsed, 0.001)
                    rem = len(formatted_pairs) - embedded
                    eta_min = (rem / max(rate, 0.001)) / 60.0
                    total_done = len(existing_ids) + embedded
                    if embedded <= args.upsert_every or embedded % (args.upsert_every * 4) < bs or embedded == len(formatted_pairs):
                        print(
                            f"PROGRESS {total_done:,}/{total:,} ({total_done/total*100:.2f}%) | "
                            f"+{embedded:,} in {elapsed:.1f}s ({rate:.1f} chunks/s) | ETA {eta_min:.2f}m",
                            flush=True,
                        )
    finally:
        store.close()
    elapsed = time.perf_counter() - t0
    print(
        f"DONE: embedded +{embedded:,} chunks into {collection_name} ({out_path}) in {elapsed/60:.2f}m.",
        flush=True,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
