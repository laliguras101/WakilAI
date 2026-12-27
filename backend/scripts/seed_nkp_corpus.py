"""Seed `backend/data/nkp_cache.db` with real official Supreme Court rulings from `nkp.gov.np`.

Polite, rate-limited direct HTTP fetches of public, non-gated `nkp.gov.np/full_detail/{id}`
pages (zero CAPTCHA bypass — stops cleanly on any challenge). Resumable across runs.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import re
import ssl
import sys
import threading
import time
import urllib.request
from pathlib import Path

_BACKEND_ROOT = Path(__file__).resolve().parents[1]
if str(_BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(_BACKEND_ROOT))

from app.nkp.store import NKPStore, parse_nkp_detail_html


def _fetch(url: str, ctx: ssl.SSLContext) -> str:
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "Mozilla/5.0 WakilAI-NKPIndexer/1.0"},
    )
    with urllib.request.urlopen(req, timeout=15, context=ctx) as resp:
        return resp.read().decode("utf-8", errors="replace")


def _discover_detail_ids(ctx: ssl.SSLContext, max_ids: int) -> list[int]:
    """Order IDs to maximize modern BS 2070-2082 coverage plus balanced BS 2046-2069 rulings."""
    ordered: list[int] = []
    seen: set[int] = set()

    def _add(val: int) -> None:
        if val not in seen and len(ordered) < max_ids:
            seen.add(val)
            ordered.append(val)

    # 1. Harvest featured/recent links right off nkp.gov.np homepage first.
    try:
        home = _fetch("https://nkp.gov.np/", ctx)
        for m in re.findall(r"/full_detail/(\d{3,6})", home):
            _add(int(m))
    except Exception as exc:
        print(f"Home discovery warn: {exc}", flush=True)

    # 2. Fill every gap across modern BS 2072-2082 rulings (IDs 8250..10618).
    for n in range(10618, 8249, -1):
        _add(n)

    # 3. Broad coverage across BS 2046-2071 (IDs 5800..8249).
    for n in range(8249, 5799, -1):
        _add(n)

    # 4. Earlier landmark Supreme Court decisions (IDs 4500..5799).
    for n in range(5799, 4499, -1):
        _add(n)

    return ordered[:max_ids]


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Seed real official NKP Supreme Court precedents into SQLite FTS5."
    )
    parser.add_argument("--db", default="backend/data/nkp_cache.db")
    parser.add_argument("--limit", type=int, default=0, help="Max NEW decisions to save (0 = use --target-total).")
    parser.add_argument("--target-total", type=int, default=4000, help="Stop once DB holds this many total decisions.")
    parser.add_argument("--scan-cap", type=int, default=6500, help="Max detail IDs to consider.")
    parser.add_argument("--workers", type=int, default=4, help="Polite concurrent HTTP workers.")
    parser.add_argument("--sleep", type=float, default=0.12, help="Per-worker delay between requests (seconds).")
    args = parser.parse_args()

    store = NKPStore(db_path=args.db)
    purged = store.purge_generic_stubs()
    start_count = store.count()
    target_new = args.limit if args.limit > 0 else max(0, args.target_total - start_count)
    print(
        f"Purged {purged} generic stub row(s). Current valid count: {start_count}. Target new: {target_new}.",
        flush=True,
    )
    if target_new <= 0:
        print(f"Already at or above target ({start_count}). Nothing to fetch.", flush=True)
        store.close()
        return 0

    ctx = ssl.create_default_context()
    existing = store.existing_urls()
    candidates = [
        nid
        for nid in _discover_detail_ids(ctx, max_ids=args.scan_cap)
        if f"https://nkp.gov.np/full_detail/{nid}" not in existing
    ]
    print(
        f"Already cached={len(existing)}. Probing up to {len(candidates)} NEW public "
        f"nkp.gov.np detail pages (workers={args.workers}, sleep={args.sleep}s)...",
        flush=True,
    )

    saved = 0
    empty = 0
    errors = 0
    probed = 0
    stop_event = threading.Event()
    counter_lock = threading.Lock()
    t0 = time.perf_counter()

    def _worker(nid: int) -> None:
        nonlocal saved, empty, errors, probed
        if stop_event.is_set():
            return
        url = f"https://nkp.gov.np/full_detail/{nid}"
        try:
            html_str = _fetch(url, ctx)
            low = html_str.lower()
            if any(k in low for k in ("recaptcha", "hcaptcha", "cf-challenge", "verify you are human")):
                print(f"CAPTCHA/challenge encountered at ID {nid}; stopping cleanly.", flush=True)
                stop_event.set()
                return
            rec = parse_nkp_detail_html(html_str, url)
            if rec:
                out = store.upsert_structured_precedent(
                    rec,
                    query_origin="nkp_official_seed",
                    source="nkp_official",
                )
                with counter_lock:
                    probed += 1
                    if out:
                        saved += 1
                        if saved <= 5 or saved % 100 == 0:
                            elapsed = time.perf_counter() - t0
                            rate = saved / max(0.1, elapsed)
                            print(
                                f"  [{saved:4d}/{target_new}] total={start_count + saved} "
                                f"({rate:.2f}/s, probed={probed}, err={errors}) {out['decision_id']} | {out['title'][:65]}",
                                flush=True,
                            )
                        if saved >= target_new:
                            stop_event.set()
                    else:
                        empty += 1
            else:
                with counter_lock:
                    probed += 1
                    empty += 1
        except Exception:
            with counter_lock:
                probed += 1
                errors += 1
        if args.sleep > 0 and not stop_event.is_set():
            time.sleep(args.sleep)

    workers = max(1, min(6, int(args.workers)))
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
        futures = []
        for nid in candidates:
            if stop_event.is_set():
                break
            futures.append(pool.submit(_worker, nid))
            # Avoid queuing thousands when target already met.
            if len(futures) >= max(200, target_new + 150) and workers > 1:
                concurrent.futures.wait(futures[:64], return_when=concurrent.futures.ALL_COMPLETED)
                futures = futures[64:]
        concurrent.futures.wait(futures)

    dt = time.perf_counter() - t0
    total = store.count()
    store.close()
    print(
        f"DONE: saved={saved} empty={empty} errors={errors} probed={probed} "
        f"total_nkp_decisions={total} in {dt:.1f}s",
        flush=True,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
