"""Repeatable accuracy evaluation harness for WakilAI across all 10 categories.

Supports:
  --mode retrieval : Fast offline recall@k evaluation against live HybridRetriever (Qdrant + BM25 + reranker).
  --mode e2e       : Full API evaluation against running FastAPI `/api/v1/chat` (checks RAG, web triggers, grounding score).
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

DEFAULT_EVAL_PATH = Path(__file__).resolve().parent / "golden_nepal_law.json"


def _act_hit(chunks: list[Any], expected_acts: list[str]) -> bool:
    if not expected_acts:
        return True
    blob = " | ".join(
        f"{getattr(c, 'act_name', '')} {getattr(c, 'citation_label', '')} {getattr(c, 'text', '')[:250]}"
        for c in chunks
    ).lower()
    return any(term.lower() in blob for term in expected_acts)


def _section_hit(chunks: list[Any], expected_sections: list[str]) -> bool:
    if not expected_sections:
        return True
    secs = {str(getattr(c, "section_num", "") or "").strip() for c in chunks}
    blob = " ".join(
        f"{getattr(c, 'citation_label', '')} {getattr(c, 'text', '')[:200]}"
        for c in chunks
    ).lower()
    return any(s in secs or f" {s}" in blob for s in expected_sections)


async def run_retrieval_eval(items: list[dict[str, Any]], *, top_k: int) -> dict[str, Any]:
    from app.config import get_settings
    from app.rag.hybrid_retriever import HybridRetriever

    settings = get_settings()
    retriever = HybridRetriever(settings=settings)
    per_cat: dict[str, dict[str, Any]] = collections.defaultdict(
        lambda: {"total": 0, "act_hits": 0, "section_hits": 0, "latencies_ms": []}
    )
    failures: list[dict[str, Any]] = []

    for item in items:
        if not item.get("expect_rag") or item.get("expect_abstain"):
            continue
        t0 = time.perf_counter()
        resp = await retriever.search(query=item["query"], top_k=top_k)
        ms = (time.perf_counter() - t0) * 1000
        cat = item["category"]
        a_ok = _act_hit(resp.results, item.get("expected_acts") or [])
        s_ok = _section_hit(resp.results, item.get("expected_sections") or [])
        per_cat[cat]["total"] += 1
        per_cat[cat]["act_hits"] += int(a_ok)
        per_cat[cat]["section_hits"] += int(s_ok)
        per_cat[cat]["latencies_ms"].append(ms)
        if not (a_ok and s_ok):
            failures.append(
                {
                    "id": item["id"],
                    "category": cat,
                    "query": item["query"],
                    "act_hit": a_ok,
                    "section_hit": s_ok,
                    "top_hits": [
                        f"{c.act_name} sec={c.section_num} ({c.score:.4f})"
                        for c in resp.results[:3]
                    ],
                }
            )

    summary_rows: dict[str, Any] = {}
    total = act_ok = sec_ok = 0
    for cat, st in sorted(per_cat.items()):
        t = st["total"]
        total += t
        act_ok += st["act_hits"]
        sec_ok += st["section_hits"]
        summary_rows[cat] = {
            "total": t,
            "act_recall": round(st["act_hits"] / t, 3) if t else 0.0,
            "section_recall": round(st["section_hits"] / t, 3) if t else 0.0,
            "avg_ms": round(sum(st["latencies_ms"]) / t, 1) if t else 0.0,
        }
    return {
        "mode": "retrieval",
        "top_k": top_k,
        "total_rag_items": total,
        "overall_act_recall": round(act_ok / total, 4) if total else 0.0,
        "overall_section_recall": round(sec_ok / total, 4) if total else 0.0,
        "by_category": summary_rows,
        "failures": failures,
    }


async def run_e2e_eval(
    items: list[dict[str, Any]],
    *,
    base_url: str,
    limit: int,
) -> dict[str, Any]:
    import httpx

    selected = items[:limit] if limit > 0 else items
    per_cat: dict[str, dict[str, Any]] = collections.defaultdict(
        lambda: {"total": 0, "passed": 0, "grounding_scores": [], "latencies_ms": []}
    )
    failures: list[dict[str, Any]] = []

    async with httpx.AsyncClient(timeout=120.0) as client:
        for item in selected:
            t0 = time.perf_counter()
            try:
                r = await client.post(
                    f"{base_url.rstrip('/')}/api/v1/chat",
                    json={"query": item["query"], "language": "auto", "temporary_chat": True},
                )
            except Exception as exc:
                ms = (time.perf_counter() - t0) * 1000
                cat = item["category"]
                per_cat[cat]["total"] += 1
                per_cat[cat]["latencies_ms"].append(ms)
                failures.append({"id": item["id"], "error": repr(exc)})
                continue
            ms = (time.perf_counter() - t0) * 1000
            cat = item["category"]
            per_cat[cat]["total"] += 1
            per_cat[cat]["latencies_ms"].append(ms)
            if r.status_code != 200:
                failures.append({"id": item["id"], "http": r.status_code})
                continue
            data = r.json()
            answer = str(data.get("answer") or "")
            reasons: list[str] = []
            if not answer.strip():
                reasons.append("empty_answer")
            if item.get("expect_web") and not data.get("used_web_search"):
                reasons.append("missed_web")
            if item.get("expect_rag") and not item.get("expect_abstain") and not data.get("used_rag"):
                reasons.append("missed_rag")
            gr = data.get("grounding_report") or {}
            score = float(gr.get("grounding_score") or 0.0)
            unverified = list(gr.get("unverified_claims") or [])
            if data.get("citations") or data.get("web_results"):
                per_cat[cat]["grounding_scores"].append(score)
            if not reasons:
                per_cat[cat]["passed"] += 1
            else:
                failures.append(
                    {
                        "id": item["id"],
                        "query": item["query"],
                        "reasons": reasons,
                        "used_rag": data.get("used_rag"),
                        "used_web": data.get("used_web_search"),
                        "unverified_claims": unverified,
                        "grounding": gr,
                    }
                )
    return {
        "mode": "e2e",
        "base_url": base_url,
        "by_category": {
            cat: {
                "total": st["total"],
                "pass_rate": round(st["passed"] / st["total"], 3) if st["total"] else 0.0,
                "avg_grounding": round(sum(st["grounding_scores"]) / len(st["grounding_scores"]), 3)
                if st["grounding_scores"]
                else None,
                "avg_ms": round(sum(st["latencies_ms"]) / st["total"], 1) if st["total"] else 0.0,
            }
            for cat, st in sorted(per_cat.items())
        },
        "failures": failures,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Run WakilAI 108-item golden evaluation.")
    parser.add_argument("--eval-file", type=Path, default=DEFAULT_EVAL_PATH)
    parser.add_argument("--mode", choices=("retrieval", "e2e"), default="retrieval")
    parser.add_argument("--top-k", type=int, default=6)
    parser.add_argument("--base-url", default="http://127.0.0.1:8000")
    parser.add_argument("--limit", type=int, default=0)
    args = parser.parse_args()

    items = json.loads(args.eval_file.read_text(encoding="utf-8"))
    if args.mode == "retrieval":
        report = asyncio.run(run_retrieval_eval(items, top_k=args.top_k))
    else:
        report = asyncio.run(run_e2e_eval(items, base_url=args.base_url, limit=args.limit))

    out_path = BACKEND_DIR / "eval" / f"last_{args.mode}_report.json"
    out_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(report, ensure_ascii=False, indent=2))
    print(f"SAVED {out_path}")


if __name__ == "__main__":
    main()
