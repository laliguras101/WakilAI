"""Seed `backend/data/nkp_cache.db` with real official Supreme Court rulings from `nkp.gov.np`.

Polite, rate-limited direct HTTP fetches of public, non-gated `nkp.gov.np/full_detail/{id}`
pages (zero CAPTCHA bypass). Also purges generic homepage stub entries lacking decision IDs.
"""

from __future__ import annotations

import argparse
import re
import ssl
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

_BACKEND_ROOT = Path(__file__).resolve().parents[1]
if str(_BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(_BACKEND_ROOT))

from app.nkp.store import NKPStore, parse_nkp_detail_html


def _fetch(url: str, ctx: ssl.SSLContext) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 WakilAI-NKPIndexer/1.0"})
    with urllib.request.urlopen(req, timeout=15, context=ctx) as resp:
        return resp.read().decode("utf-8", errors="replace")


def _discover_detail_ids(ctx: ssl.SSLContext, max_ids: int) -> list[int]:
    ordered: list[int] = []
    seen: set[int] = set()

    def _add(val: int) -> None:
        if val not in seen and len(ordered) < max_ids:
            seen.add(val)
            ordered.append(val)

    # 1. Harvest featured/recent links right off nkp.gov.np homepage first (guaranteed real).
    try:
        home = _fetch("https://nkp.gov.np/", ctx)
        for m in re.findall(r"/full_detail/(\d{3,6})", home):
            _add(int(m))
    except Exception as exc:
        print(f"Home discovery warn: {exc}", flush=True)
    # 2. Seed known active ranges descending (verified live on nkp.gov.np) for broad BS-year coverage.
    for n in (10245, 10244, 10243, 10240, 10235, 10230):
        _add(n)
    for seed_range in (
        range(10650, 10300, -1),
        range(10300, 9600, -2),
        range(9600, 8200, -4),
        range(8200, 6800, -8),
    ):
        for n in seed_range:
            if len(ordered) >= max_ids:
                break
            _add(n)
    return ordered[:max_ids]


def main() -> int:
    parser = argparse.ArgumentParser(description="Seed real official NKP Supreme Court precedents into SQLite FTS5.")
    parser.add_argument("--db", default="data/nkp_cache.db")
    parser.add_argument("--limit", type=int, default=80, help="Target number of valid parsed decisions.")
    parser.add_argument("--scan-cap", type=int, default=220, help="Max detail IDs to probe.")
    parser.add_argument("--sleep", type=float, default=0.25)
    args = parser.parse_args()

    store = NKPStore(db_path=args.db)
    purged = store.purge_generic_stubs()
    print(f"Purged {purged} generic stub row(s). Current valid count: {store.count()}", flush=True)

    ctx = ssl.create_default_context()
    existing = store.existing_urls()
    candidates = [
        nid
        for nid in _discover_detail_ids(ctx, max_ids=args.scan_cap)
        if f"https://nkp.gov.np/full_detail/{nid}" not in existing
    ]
    print(
        f"Already cached={len(existing)}. Probing up to {len(candidates)} NEW public "
        f"nkp.gov.np detail pages (target={args.limit} new saved)...",
        flush=True,
    )

    saved = 0
    errors = 0
    t0 = time.perf_counter()
    for idx, nid in enumerate(candidates, start=1):
        if saved >= args.limit:
            break
        url = f"https://nkp.gov.np/full_detail/{nid}"
        try:
            html_str = _fetch(url, ctx)
            if any(k in html_str.lower() for k in ("recaptcha", "hcaptcha", "cf-challenge")):
                print("CAPTCHA encountered; stopping cleanly.", flush=True)
                break
            rec = parse_nkp_detail_html(html_str, url)
            if rec:
                out = store.upsert_structured_precedent(rec, query_origin="nkp_official_seed", source="nkp_official")
                if out:
                    saved += 1
                    if saved <= 5 or saved % 15 == 0:
                        print(f"  [{saved:3d}/{args.limit}] {out['decision_id']} | {out['title'][:75]}", flush=True)
        except Exception:
            errors += 1
        if args.sleep > 0:
            time.sleep(args.sleep)

    dt = time.perf_counter() - t0
    total = store.count()
    store.close()
    print(f"DONE: saved={saved} errors={errors} total_nkp_decisions={total} in {dt:.1f}s", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
