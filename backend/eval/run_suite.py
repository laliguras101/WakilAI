"""Unified WakilAI evaluation suite: Routing, Caching, Observability, and Live Retrieval/NKP recall.

Runs cleanly offline (unit/router/cache) OR against a running Dockerized API via `--base-url`.
Saves JSON report to `backend/eval/last_suite_report.json`.
"""

from __future__ import annotations

import argparse
import asyncio
import collections
import json
import sys
import time
from pathlib import Path
from typing import Any

BACKEND_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(BACKEND_DIR))

from app.cache import cache_manager
from app.config import Settings
from app.llm.providers import LLMRouter


def run_routing_eval() -> dict[str, Any]:
    """Verify difficulty-aware routing saves flagship quota and bypasses cooled-down models."""
    cfg = Settings(
        default_llm_provider="gemini",
        default_gemini_model="gemini-4-helium",
        gemini_api_key="",
        gemini_api_keys="k1,k2,k3",
    )
    router = LLMRouter(settings=cfg)
    cases = [
        ("minimal", "hi", "gemini-3.1-flash-lite"),
        ("low", "what does bail mean", "gemini-3.5-flash-lite"),
        ("medium", "Eviction notice period in Nepal", "gemini-4-helium"),
        ("high", "Draft a 12-month commercial lease contract with dispute resolution clause", "gemini-4-helium"),
    ]
    rows: list[dict[str, Any]] = []
    passed = 0
    for diff, prompt, expected_primary in cases:
        routes = router._candidate_routes(override=None, difficulty=diff)
        top = routes[0].model if routes else ""
        ok = top == expected_primary
        passed += int(ok)
        rows.append(
            {
                "difficulty": diff,
                "prompt": prompt[:60],
                "expected_primary": expected_primary,
                "actual_primary": top,
                "passed": ok,
            }
        )
    # Cooldown bypass check.
    router._mark_gemini_model_cooldown("gemini-4-helium", RuntimeError("503 UNAVAILABLE"))
    cd_top = router._candidate_routes(override=None, difficulty="high")[0].model
    cd_ok = cd_top != "gemini-4-helium"
    passed += int(cd_ok)
    rows.append(
        {
            "difficulty": "high_after_503",
            "expected_primary": "not gemini-4-helium",
            "actual_primary": cd_top,
            "passed": cd_ok,
        }
    )
    return {
        "total": len(rows),
        "passed": passed,
        "pass_rate": round(passed / len(rows), 4),
        "cases": rows,
    }


def _act_hit(results: list[dict[str, Any]], expected_acts: list[str]) -> bool:
    if not expected_acts:
        return True
    blob = " | ".join(
        f"{r.get('act_name', '')} {r.get('citation_label', '')} {str(r.get('text', ''))[:250]}"
        for r in results
    ).lower()
    return any(term.lower() in blob for term in expected_acts)


def _section_hit(results: list[dict[str, Any]], expected_sections: list[str]) -> bool:
    if not expected_sections:
        return True
    secs = {str(r.get("section_num") or "").strip() for r in results}
    blob = " ".join(
        f"{r.get('citation_label', '')} {str(r.get('text', ''))[:200]}"
        for r in results
    ).lower()
    return any(s in secs or f" {s}" in blob for s in expected_sections)


async def run_live_api_eval(
    *,
    base_url: str,
    golden_path: Path,
    top_k: int = 6,
    limit: int = 0,
    clear_cache_first: bool = True,
) -> dict[str, Any]:
    import httpx

    items = json.loads(golden_path.read_text(encoding="utf-8"))
    rag_items = [i for i in items if i.get("expect_rag") and not i.get("expect_abstain")]
    if limit > 0:
        rag_items = rag_items[:limit]

    async with httpx.AsyncClient(timeout=60.0) as client:
        health_r = await client.get(f"{base_url.rstrip('/')}/health")
        health_r.raise_for_status()
        health = health_r.json()

        if clear_cache_first:
            await client.post(f"{base_url.rstrip('/')}/api/v1/admin/cache/clear")

        by_cat: dict[str, dict[str, Any]] = collections.defaultdict(
            lambda: {"total": 0, "act_hits": 0, "section_hits": 0, "cold_ms": [], "warm_ms": []}
        )
        failures: list[dict[str, Any]] = []
        warm_hits = 0

        for item in rag_items:
            t0 = time.perf_counter()
            r_cold = await client.post(
                f"{base_url.rstrip('/')}/api/v1/rag/search",
                json={"query": item["query"], "top_k": top_k},
            )
            cold_ms = (time.perf_counter() - t0) * 1000.0
            r_cold.raise_for_status()
            data = r_cold.json()
            results = list(data.get("results") or [])
            a_ok = _act_hit(results, item.get("expected_acts") or [])
            s_ok = _section_hit(results, item.get("expected_sections") or [])

            # Immediately replay same query to benchmark warm cache latency + header.
            t1 = time.perf_counter()
            r_warm = await client.post(
                f"{base_url.rstrip('/')}/api/v1/rag/search",
                json={"query": item["query"], "top_k": top_k},
            )
            warm_ms = (time.perf_counter() - t1) * 1000.0
            r_warm.raise_for_status()
            if r_warm.headers.get("x-wakil-cache") == "HIT" or r_warm.json().get("cache_hit"):
                warm_hits += 1

            cat = item["category"]
            by_cat[cat]["total"] += 1
            by_cat[cat]["act_hits"] += int(a_ok)
            by_cat[cat]["section_hits"] += int(s_ok)
            by_cat[cat]["cold_ms"].append(cold_ms)
            by_cat[cat]["warm_ms"].append(warm_ms)
            if not (a_ok and s_ok):
                failures.append(
                    {
                        "id": item["id"],
                        "category": cat,
                        "query": item["query"],
                        "act_hit": a_ok,
                        "section_hit": s_ok,
                        "top_hits": [
                            f"{c.get('act_name')} sec={c.get('section_num')}" for c in results[:3]
                        ],
                    }
                )

        prom_r = await client.get(f"{base_url.rstrip('/')}/metrics")
        obs_r = await client.get(f"{base_url.rstrip('/')}/api/v1/admin/observability")
        obs_ok = (
            prom_r.status_code == 200
            and "wakil_http_requests_total" in prom_r.text
            and obs_r.status_code == 200
            and "X-Request-ID" in obs_r.headers
        )
        obs_json = obs_r.json() if obs_r.status_code == 200 else {}

        all_cold = [v for st in by_cat.values() for v in st["cold_ms"]]
        all_warm = [v for st in by_cat.values() for v in st["warm_ms"]]
        total = len(rag_items)
        act_ok = sum(st["act_hits"] for st in by_cat.values())
        sec_ok = sum(st["section_hits"] for st in by_cat.values())
        avg_cold = sum(all_cold) / total if total else 0.0
        avg_warm = sum(all_warm) / total if total else 0.0

        return {
            "health": {
                "status": health.get("status"),
                "qdrant_points": health.get("qdrant_points"),
                "bm25_docs": health.get("bm25_docs"),
                "embedding_provider": health.get("embedding_provider"),
                "embedding_model": health.get("embedding_model"),
            },
            "retrieval": {
                "total_rag_items": total,
                "top_k": top_k,
                "act_recall": round(act_ok / total, 4) if total else 0.0,
                "section_recall": round(sec_ok / total, 4) if total else 0.0,
                "avg_cold_ms": round(avg_cold, 1),
                "avg_warm_ms": round(avg_warm, 1),
                "speedup_x": round(avg_cold / avg_warm, 1) if avg_warm > 0 else 0.0,
                "warm_cache_hits": warm_hits,
                "warm_cache_hit_rate": round(warm_hits / total, 4) if total else 0.0,
                "failures": failures,
            },
            "observability": {
                "prometheus_and_trace_ok": obs_ok,
                "cache_stats": obs_json.get("cache"),
                "rag_stage_ms": (obs_json.get("stages") or {}).get("rag_ms"),
                "http_summary": obs_json.get("http"),
            },
        }


def main() -> None:
    parser = argparse.ArgumentParser(description="Run unified WakilAI suite eval.")
    parser.add_argument("--base-url", default="http://127.0.0.1:8000")
    parser.add_argument("--golden", type=Path, default=BACKEND_DIR / "eval" / "golden_nepal_law.json")
    parser.add_argument("--top-k", type=int, default=6)
    parser.add_argument("--limit", type=int, default=0)
    parser.add_argument("--offline-only", action="store_true")
    args = parser.parse_args()

    cache_manager.clear_all()
    report: dict[str, Any] = {
        "ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "routing": run_routing_eval(),
    }
    if not args.offline_only:
        report["live_api"] = asyncio.run(
            run_live_api_eval(
                base_url=args.base_url,
                golden_path=args.golden,
                top_k=args.top_k,
                limit=args.limit,
            )
        )

    out_path = BACKEND_DIR / "eval" / "last_suite_report.json"
    out_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(report, ensure_ascii=False, indent=2))
    print(f"SAVED {out_path}")


if __name__ == "__main__":
    main()
