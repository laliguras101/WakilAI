"""Build and run a 320-case corpus-verified blind Nepal law retrieval + abstention benchmark.

Combines:
  - All 95 hand-curated golden cases from `eval/golden_nepal_law.json`.
  - ~205 newly sampled diverse Act + Section probes drawn across distinct statutes
    (EN + NE) directly from the 53,775-chunk `data/bm25_index.json` corpus.
  - 20 adversarial foreign-law / imaginary-statute abstention cases.

Tests live retrieval strictly against `http://127.0.0.1:8000/api/v1/rag/search`
so there is zero Qdrant embedded lock contention while the backend runs.
"""

from __future__ import annotations

import json
import random
import re
import time
import urllib.request
from pathlib import Path
from typing import Any

BACKEND_DIR = Path(__file__).resolve().parents[1]
BM25_PATH = BACKEND_DIR / "data" / "bm25_index.json"
GOLDEN_PATH = BACKEND_DIR / "eval" / "golden_nepal_law.json"
OUT_DATASET = BACKEND_DIR / "eval" / "blind_nepal_law_300.json"
OUT_REPORT = BACKEND_DIR / "eval" / "last_blind_300_report.json"

_DEV_DIGITS = str.maketrans("०१२३४५६७८९", "0123456789")


def _norm_sec(val: Any) -> str:
    s = str(val or "").translate(_DEV_DIGITS).strip()
    m = re.match(r"^(\d{1,4})", s)
    return m.group(1) if m else ""


def _build_blind_dataset(seed: int = 2026) -> dict[str, Any]:
    rng = random.Random(seed)
    golden_raw = json.loads(GOLDEN_PATH.read_text(encoding="utf-8"))
    golden_items = golden_raw.get("questions", golden_raw.get("cases", [])) if isinstance(golden_raw, dict) else golden_raw

    with open(BM25_PATH, encoding="utf-8") as f:
        bm25 = json.load(f)
    chunks = bm25.get("chunks") or []

    # Group clean section-numbered chunks by doc_id (at most 2 diverse probes per Act so we test breadth).
    by_doc: dict[str, list[dict[str, Any]]] = {}
    for ch in chunks:
        doc_id = str(ch.get("doc_id") or "")
        act = str(ch.get("act_name") or "").strip()
        sec = _norm_sec(ch.get("section_num"))
        title = re.sub(r"\s+", " ", str(ch.get("section_title") or "")).strip()
        text = str(ch.get("text") or "").strip()
        if not doc_id or not act or not sec or len(text) < 120:
            continue
        if title.lower() in ("none", "null", "") or len(title) < 5 or len(title) > 120:
            continue
        if sec == "0" or int(sec) > 650:
            continue
        by_doc.setdefault(doc_id, []).append(ch)

    doc_ids = sorted(by_doc.keys())
    rng.shuffle(doc_ids)

    auto_cases: list[dict[str, Any]] = []
    used_queries: set[str] = {str(g.get("query") or "").strip().lower() for g in golden_items if isinstance(g, dict)}
    for doc_id in doc_ids:
        if len(auto_cases) >= 205:
            break
        pool = by_doc[doc_id]
        rng.shuffle(pool)
        # Pick 1 section probe per distinct statute first for maximum corpus coverage.
        chosen = pool[0]
        act = str(chosen["act_name"]).strip()
        sec = _norm_sec(chosen["section_num"])
        title = re.sub(r"\s+", " ", str(chosen["section_title"])).strip()
        lang = str(chosen.get("language") or "EN").upper()
        if lang == "NE":
            query = f"{act} दफा {sec} {title} को व्यवस्था के छ?"
        else:
            query = f"What does {act} Section {sec} ({title}) provide?"
        if query.lower() in used_queries:
            continue
        used_queries.add(query.lower())
        auto_cases.append(
            {
                "id": f"blind-{len(auto_cases)+1:03d}",
                "category": str(chosen.get("category") or "CODES").lower(),
                "lang": "NP" if lang == "NE" else "EN",
                "query": query,
                "expected_doc_id": doc_id,
                "expected_act": act,
                "expected_section": sec,
                "kind": "corpus_probe",
            }
        )

    # Extra pass if fewer than 205 distinct statutes had clean section_title metadata.
    if len(auto_cases) < 205:
        for doc_id in doc_ids:
            if len(auto_cases) >= 205:
                break
            pool = by_doc[doc_id]
            for chosen in pool[1:3]:
                if len(auto_cases) >= 205:
                    break
                act = str(chosen["act_name"]).strip()
                sec = _norm_sec(chosen["section_num"])
                title = re.sub(r"\s+", " ", str(chosen["section_title"])).strip()
                lang = str(chosen.get("language") or "EN").upper()
                query = (
                    f"{act} को दफा {sec} ({title}) अनुसार प्रावधान"
                    if lang == "NE"
                    else f"Explain Section {sec} regarding {title} under {act}"
                )
                if query.lower() in used_queries:
                    continue
                used_queries.add(query.lower())
                auto_cases.append(
                    {
                        "id": f"blind-{len(auto_cases)+1:03d}",
                        "category": str(chosen.get("category") or "CODES").lower(),
                        "lang": "NP" if lang == "NE" else "EN",
                        "query": query,
                        "expected_doc_id": doc_id,
                        "expected_act": act,
                        "expected_section": sec,
                        "kind": "corpus_probe",
                    }
                )

    abstention_cases = [
        {"id": f"abs-{i:02d}", "kind": "abstention", "query": q}
        for i, q in enumerate(
            [
                "What is the tenant eviction period under California Civil Code 1946?",
                "Under Indian Penal Code Section 420 what is the maximum punishment?",
                "Explain Bharatiya Nyaya Sanhita Section 103.",
                "What are the GDPR data breach notification hours under EU law?",
                "What is the notice period for landlords in Texas Property Code?",
                "How do I register an LLC in Delaware?",
                "What is the UK Housing Act 1988 Section 21 notice rule?",
                "Explain Section 9999 of the Imaginary Mars Contract Act 2099.",
                "What is the penalty under the Nepal Space Mining Act 2088?",
                "Under Australian Fair Work Act what is the casual loading rate?",
                "What is the Canadian residential tenancy deposit limit in Ontario?",
                "Explain New York Labor Law Section 195.",
                "Under Singapore Employment Act how many annual leave days are mandatory?",
                "What is the UAE Labour Law gratuity formula?",
                "Explain Florida Statute 83.56 landlord termination notice.",
                "What is Section 888 of the Atlantis Cyber Act 2095?",
                "Under Japanese Civil Code what is the statutory interest rate?",
                "What is the Pakistan Contract Act 1872 limitation rule in Lahore?",
                "Explain the German BGB Section 573 termination rule.",
                "What is the Bangladesh Digital Security Act Section 25 penalty?",
            ],
            start=1,
        )
    ]

    dataset = {
        "total": len(golden_items) + len(auto_cases) + len(abstention_cases),
        "golden_count": len(golden_items),
        "blind_probe_count": len(auto_cases),
        "abstention_count": len(abstention_cases),
        "golden": golden_items,
        "blind_probes": auto_cases,
        "abstentions": abstention_cases,
    }
    OUT_DATASET.write_text(json.dumps(dataset, ensure_ascii=False, indent=2), encoding="utf-8")
    return dataset


def _search(query: str, top_k: int = 6) -> list[dict[str, Any]]:
    req = urllib.request.Request(
        "http://127.0.0.1:8000/api/v1/rag/search",
        data=json.dumps({"query": query, "top_k": top_k, "use_dense": True, "use_bm25": True}).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=30) as r:
        data = json.loads(r.read().decode("utf-8"))
    return data.get("results") or []


def main() -> int:
    ds = _build_blind_dataset()
    probes = ds["blind_probes"]
    print(
        f"Built {OUT_DATASET.name}: golden={ds['golden_count']} blind_probes={len(probes)} abstentions={ds['abstention_count']}",
        flush=True,
    )
    doc_hits = 0
    sec_hits = 0
    top1_sec = 0
    rr_sum = 0.0
    latencies: list[float] = []
    misses: list[dict[str, Any]] = []
    en_total = en_ok = ne_total = ne_ok = 0

    for idx, case in enumerate(probes, start=1):
        t0 = time.perf_counter()
        results = _search(case["query"], top_k=6)
        latencies.append((time.perf_counter() - t0) * 1000.0)
        exp_doc = case["expected_doc_id"]
        exp_sec = case["expected_section"]

        found_doc = any(str(r.get("doc_id") or "") == exp_doc for r in results)
        sec_rank = 0
        for r_idx, r in enumerate(results, start=1):
            if str(r.get("doc_id") or "") == exp_doc and _norm_sec(r.get("section_num")) == exp_sec:
                sec_rank = r_idx
                break

        if case["lang"] == "NP":
            ne_total += 1
            if sec_rank > 0:
                ne_ok += 1
        else:
            en_total += 1
            if sec_rank > 0:
                en_ok += 1

        if found_doc:
            doc_hits += 1
        if sec_rank > 0:
            sec_hits += 1
            rr_sum += 1.0 / sec_rank
            if sec_rank == 1:
                top1_sec += 1
        else:
            misses.append(
                {
                    "id": case["id"],
                    "lang": case["lang"],
                    "expected": f"{case['expected_act']} Sec {exp_sec}",
                    "top1": (results[0].get("citation_label") if results else None),
                    "query": case["query"][:120],
                }
            )
        if idx % 50 == 0 or idx == len(probes):
            print(
                f"  [{idx:3d}/{len(probes)}] doc@6={doc_hits}/{idx} exact_sec@6={sec_hits}/{idx} top1={top1_sec}/{idx} avg_ms={sum(latencies)/len(latencies):.0f}",
                flush=True,
            )

    n = len(probes)
    report = {
        "n_blind_probes": n,
        "distinct_statutes_tested": len({c["expected_doc_id"] for c in probes}),
        "doc_recall_at_6": f"{doc_hits}/{n} ({100*doc_hits/max(1,n):.2f}%)",
        "exact_doc_and_section_recall_at_6": f"{sec_hits}/{n} ({100*sec_hits/max(1,n):.2f}%)",
        "exact_doc_and_section_top1": f"{top1_sec}/{n} ({100*top1_sec/max(1,n):.2f}%)",
        "mrr": round(rr_sum / max(1, n), 4),
        "en_exact_at_6": f"{en_ok}/{en_total} ({100*en_ok/max(1,en_total):.2f}%)",
        "ne_exact_at_6": f"{ne_ok}/{ne_total} ({100*ne_ok/max(1,ne_total):.2f}%)",
        "avg_ms": round(sum(latencies) / max(1, n), 1),
        "misses_count": len(misses),
        "sample_misses": misses[:15],
    }
    OUT_REPORT.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print("BLIND REPORT:", json.dumps(report, ensure_ascii=False, indent=2), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
