"""Resumable multi-key blue-green Qdrant indexer for Gemini Embedding 2 (`gemini-embedding-2`).

Reads clean statutory chunks straight from `data/bm25_index.json` (no re-chunking,
no mutation of the live `fastembed_384` Qdrant store or BM25 index) and writes
L2-normalized embeddings into a separate Qdrant directory (`data/qdrant_gemini2`,
collection `wakil_nepal_laws_gemini_768` by default).

Supports a pool of API keys via `GEMINI_EMBED_API_KEYS` (comma/whitespace/newline
separated) or `GEMINI_EMBED_API_KEY` (falling back to `settings.gemini_api_key`).
Keys are NEVER logged; only numeric slots (`Key #1`, `Key #2`, ...) are printed.
Each key respects its own RPM cooldown independently, retires cleanly on daily
quota (RPD), and Qdrant writes happen safely on the single main thread.
"""

from __future__ import annotations

import argparse
import collections
import concurrent.futures
import json
import math
import os
import re
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

_BACKEND_ROOT = Path(__file__).resolve().parents[1]
if str(_BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(_BACKEND_ROOT))

from google import genai
from google.genai import types

from app.config import get_settings
from app.rag.qdrant_store import QdrantVectorStore, _to_qdrant_point_id, build_collection_name

_RETRY_DELAY_RE = re.compile(
    r"(?:retry\s+(?:in|after)\s+|retryDelay[\"']?\s*[:=]\s*[\"']?)([0-9]+(?:\.[0-9]+)?)\s*s?",
    flags=re.IGNORECASE,
)


@dataclass
class _KeySlot:
    index: int  # 1-based label only (never logs key text)
    client: genai.Client
    ready_at: float = 0.0
    in_flight: bool = False
    retired: bool = False
    retire_reason: str = ""
    embedded_chunks: int = 0
    consecutive_errors: int = 0


def _l2_normalize(vec: list[float]) -> list[float]:
    norm = math.sqrt(sum(x * x for x in vec))
    if norm <= 1e-12:
        return vec
    return [x / norm for x in vec]


def _chunk_title(chunk: dict[str, Any]) -> str:
    act = str(chunk.get("act_name") or "").strip()
    sec_num = str(chunk.get("section_num") or "").strip()
    sec_title = str(chunk.get("section_title") or "").strip()
    parts = [p for p in (act, f"Sec. {sec_num}" if sec_num else "", sec_title) if p]
    return (" - ".join(parts)[:180]) if parts else "none"


def _is_daily_quota(exc: Exception) -> bool:
    low = str(exc).lower()
    return (
        "perday" in low
        or "per day" in low
        or "requestsperday" in low
        or "daily" in low
    )


def _is_auth_fatal(exc: Exception) -> bool:
    low = str(exc).lower()
    return (
        "api_key_invalid" in low
        or "api key not valid" in low
        or "403" in low
        or "permission_denied" in low
        or "401" in low
        or "unauthenticated" in low
    )


def _is_rate_limit(exc: Exception) -> bool:
    low = f"{type(exc).__name__} {exc}".lower()
    return "429" in low or "resource_exhausted" in low or "quota" in low


def _retry_delay(exc: Exception) -> float:
    m = _RETRY_DELAY_RE.search(str(exc))
    if m:
        try:
            return min(max(float(m.group(1)) + 1.5, 4.0), 75.0)
        except ValueError:
            pass
    return 62.0


def _extract_quota_summary(exc: Exception) -> str:
    txt = str(exc)
    parts = re.findall(r"(?:quotaMetric|quotaId|quotaValue|limit)['\"]?\s*[:=]\s*['\"]?([^,'\"}\]]+)", txt)
    if parts:
        return " | ".join(parts[:6])
    return re.sub(r"AIza[0-9A-Za-z_\-]+|AQ\.[0-9A-Za-z_\-]+", "[REDACTED]", txt)[:180]


def _load_existing_point_ids(store: QdrantVectorStore) -> set[str]:
    if not store.client.collection_exists(store.collection_name):
        return set()
    existing: set[str] = set()
    next_offset: Any = None
    while True:
        records, next_offset = store.client.scroll(
            collection_name=store.collection_name,
            limit=1000,
            offset=next_offset,
            with_payload=False,
            with_vectors=False,
        )
        for rec in records:
            existing.add(str(rec.id))
        if next_offset is None or not records:
            break
    return existing


def _parse_api_keys(args: argparse.Namespace, fallback_key: str) -> tuple[list[str], str]:
    raw_pool = (os.environ.get(args.api_keys_env) or "").strip()
    if raw_pool:
        parts = [p.strip() for p in re.split(r"[\s,;]+", raw_pool) if p.strip()]
        unique = list(dict.fromkeys(parts))
        return unique, args.api_keys_env
    single = (os.environ.get(args.api_key_env) or "").strip()
    if single:
        return [single], args.api_key_env
    if fallback_key:
        return [fallback_key], "settings.gemini_api_key"
    return [], "none"


def _call_embed(
    slot: _KeySlot,
    *,
    model: str,
    dim: int,
    chunks: list[dict[str, Any]],
) -> tuple[int, list[list[float]]]:
    contents = [
        types.Content(
            parts=[
                types.Part.from_text(
                    text=f"title: {_chunk_title(c)} | text: {(c.get('text') or ' ').strip()[:12000]}"
                )
            ]
        )
        for c in chunks
    ]
    resp = slot.client.models.embed_content(
        model=model,
        contents=contents,
        config=types.EmbedContentConfig(output_dimensionality=dim),
    )
    if len(resp.embeddings) != len(chunks):
        raise RuntimeError(
            f"Expected {len(chunks)} embeddings, received {len(resp.embeddings)}"
        )
    vecs = [_l2_normalize([float(x) for x in item.values]) for item in resp.embeddings]
    return slot.index, vecs


def main() -> int:
    parser = argparse.ArgumentParser(description="Build resumable multi-key Gemini Embedding 2 Qdrant collection.")
    parser.add_argument("--bm25", default="data/bm25_index.json")
    parser.add_argument("--out", default="data/qdrant_gemini2")
    parser.add_argument("--model", default="gemini-embedding-2")
    parser.add_argument("--dim", type=int, default=768)
    parser.add_argument("--batch-size", type=int, default=50)
    parser.add_argument("--key-interval", type=float, default=0.5, help="Min seconds between calls on same key before backoff.")
    parser.add_argument("--limit", type=int, default=0, help="Embed at most N new chunks (0 = all).")
    parser.add_argument("--api-keys-env", default="GEMINI_EMBED_API_KEYS")
    parser.add_argument("--api-key-env", default="GEMINI_EMBED_API_KEY")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    settings = get_settings()
    keys, key_source = _parse_api_keys(args, (settings.gemini_api_key or "").strip())
    if not keys:
        print("ERROR: No Gemini API keys available.", file=sys.stderr)
        return 1
    print(f"Loaded {len(keys)} unique API key slot(s) from {key_source}.", flush=True)

    bm25_path = Path(args.bm25)
    print(f"Loading chunks from {bm25_path} ...", flush=True)
    raw = json.loads(bm25_path.read_text(encoding="utf-8"))
    all_chunks: list[dict[str, Any]] = list(raw.get("chunks") or [])
    total = len(all_chunks)
    print(f"Loaded {total:,} chunks.", flush=True)

    out_path = Path(args.out)
    collection_name = build_collection_name(settings.qdrant_collection_prefix, "gemini", args.dim)
    store = QdrantVectorStore(
        settings,
        embedding_provider="gemini",
        dimension=args.dim,
        collection_name=collection_name,
        qdrant_path=out_path,
        qdrant_url="",
    )
    store.ensure_collection(dimension=args.dim)
    existing_ids = _load_existing_point_ids(store)
    pending = [c for c in all_chunks if _to_qdrant_point_id(str(c.get("chunk_id") or "")) not in existing_ids]
    print(
        f"Collection: {collection_name} @ {out_path} | existing={len(existing_ids):,} pending={len(pending):,}",
        flush=True,
    )
    if args.limit > 0:
        pending = pending[: args.limit]
        print(f"Limiting run to {len(pending):,} pending chunks.", flush=True)
    if args.dry_run or not pending:
        store.close()
        return 0

    bs = max(1, min(args.batch_size, 50))
    queue: collections.deque[list[dict[str, Any]]] = collections.deque(
        pending[i : i + bs] for i in range(0, len(pending), bs)
    )
    slots = [_KeySlot(index=i + 1, client=genai.Client(api_key=k)) for i, k in enumerate(keys)]
    in_flight: dict[concurrent.futures.Future[tuple[int, list[list[float]]]], tuple[_KeySlot, list[dict[str, Any]]]] = {}

    t0 = time.perf_counter()
    embedded = 0
    last_log_embedded = 0
    exit_code = 0

    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=len(slots)) as executor:
            while queue or in_flight:
                now = time.monotonic()
                active_slots = [s for s in slots if not s.retired]
                if not active_slots and not in_flight:
                    total_done = len(existing_ids) + embedded
                    print(
                        f"ALL_KEYS_EXHAUSTED at {total_done:,}/{total:,} ({total_done/total*100:.2f}%) "
                        f"| +{embedded:,} this run. Supply additional API keys to resume.",
                        flush=True,
                    )
                    exit_code = 2
                    break

                # Submit ready key slots without blocking
                for slot in active_slots:
                    if not queue:
                        break
                    if slot.in_flight or slot.ready_at > now:
                        continue
                    batch = queue.popleft()
                    slot.in_flight = True
                    fut = executor.submit(_call_embed, slot, model=args.model, dim=args.dim, chunks=batch)
                    in_flight[fut] = (slot, batch)

                if not in_flight:
                    next_ready = min(s.ready_at for s in active_slots)
                    wait_s = max(0.1, min(next_ready - time.monotonic(), 5.0))
                    time.sleep(wait_s)
                    continue

                done, _ = concurrent.futures.wait(
                    in_flight.keys(),
                    timeout=1.0,
                    return_when=concurrent.futures.FIRST_COMPLETED,
                )
                for fut in done:
                    slot, batch = in_flight.pop(fut)
                    slot.in_flight = False
                    try:
                        _, vecs = fut.result()
                    except Exception as exc:
                        if _is_auth_fatal(exc):
                            slot.retired = True
                            slot.retire_reason = f"auth/access ({_extract_quota_summary(exc)})"
                            print(f"  [Key #{slot.index} RETIRED] {slot.retire_reason}", flush=True)
                            queue.appendleft(batch)
                            continue
                        if _is_rate_limit(exc) and _is_daily_quota(exc):
                            slot.retired = True
                            slot.retire_reason = f"RPD ({_extract_quota_summary(exc)})"
                            remaining_active = sum(1 for s in slots if not s.retired)
                            print(
                                f"  [Key #{slot.index} RETIRED - DAILY QUOTA] {slot.retire_reason} "
                                f"| embedded={slot.embedded_chunks:,} | active_keys={remaining_active}/{len(slots)}",
                                flush=True,
                            )
                            queue.appendleft(batch)
                            continue
                        if _is_rate_limit(exc):
                            delay = _retry_delay(exc)
                            slot.ready_at = time.monotonic() + delay
                            print(
                                f"  [Key #{slot.index} cooldown {delay:.1f}s] {_extract_quota_summary(exc)}",
                                flush=True,
                            )
                            queue.appendleft(batch)
                            continue
                        slot.consecutive_errors += 1
                        if slot.consecutive_errors >= 5:
                            slot.retired = True
                            slot.retire_reason = f"repeated errors: {type(exc).__name__}"
                            print(f"  [Key #{slot.index} RETIRED] {slot.retire_reason}", flush=True)
                        else:
                            delay = min(4.0 * slot.consecutive_errors, 20.0)
                            slot.ready_at = time.monotonic() + delay
                            print(
                                f"  [Key #{slot.index} transient {type(exc).__name__}] sleep {delay:.1f}s: "
                                f"{_extract_quota_summary(exc)}",
                                flush=True,
                            )
                        # Split oversized failing batch once only if it wasn't a quota issue
                        if len(batch) > 10 and "payload" in str(exc).lower():
                            for sub_i in range(len(batch) - 10, -1, -10):
                                queue.appendleft(batch[sub_i : sub_i + 10])
                        else:
                            queue.appendleft(batch)
                        continue

                    slot.consecutive_errors = 0
                    slot.ready_at = time.monotonic() + max(0.0, args.key_interval)
                    store.upsert_chunks(batch, vecs, batch_size=len(batch))
                    slot.embedded_chunks += len(batch)
                    embedded += len(batch)
                    total_done = len(existing_ids) + embedded
                    if embedded == len(batch) or (embedded - last_log_embedded) >= 500 or (not queue and not in_flight):
                        last_log_embedded = embedded
                        elapsed = time.perf_counter() - t0
                        rate = embedded / max(elapsed, 0.001)
                        rem = max(0, len(pending) - embedded)
                        eta_min = (rem / max(rate, 0.001)) / 60.0
                        active_cnt = sum(1 for s in slots if not s.retired)
                        print(
                            f"PROGRESS {total_done:,}/{total:,} ({total_done/total*100:.2f}%) | "
                            f"+{embedded:,} in {elapsed:.1f}s ({rate:.1f} chunks/s, {rate*60:.0f}/min) | "
                            f"active_keys={active_cnt}/{len(slots)} | ETA {eta_min:.1f}m",
                            flush=True,
                        )
    finally:
        store.close()

    if exit_code == 0:
        summary = ", ".join(f"K{s.index}:{s.embedded_chunks}" for s in slots)
        print(f"DONE: embedded +{embedded:,} chunks into {collection_name} ({out_path}). Per-key: {summary}", flush=True)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
