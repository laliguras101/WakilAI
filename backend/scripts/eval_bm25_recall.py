"""Compare `BM25Store` (legacy RAM) vs `QdrantSparseBM25Store` (Okapi + Modifier.IDF) on golden & blind Nepal law eval sets."""

from __future__ import annotations

import json
import statistics
import time
from pathlib import Path
from typing import Any

from qdrant_client import QdrantClient

from app.rag.bm25_store import BM25Store, normalize_nepali_digits
from app.rag.qdrant_sparse import (
    DEFAULT_SPARSE_COLLECTION,
    QdrantSparseBM25Store,
    ensure_sparse_collection,
)

EVAL_DIR = Path("/app/eval")
DATA_DIR = Path("/app/data")


def _load_cases(path: Path) -> list[dict[str, Any]]:
    if not path.exists():
        return []
    raw = json.loads(path.read_text(encoding="utf-8"))
    if isinstance(raw, list):
        return [c for c in raw if isinstance(c, dict)]
    if isinstance(raw, dict):
        return [
            c
            for c in (
                raw.get("cases")
                or raw.get("questions")
                or raw.get("blind_probes")
                or []
            )
            if isinstance(c, dict)
        ]
    return []


def _norm_sec(val: Any) -> str:
    return normalize_nepali_digits(str(val or "")).strip()


def _act_match(hits: list[dict[str, Any]], expected_acts: list[str], top_n: int = 6) -> int | None:
    if not expected_acts:
        return 1
    for rank, h in enumerate(hits[:top_n], start=1):
        blob = f"{h.get('act_name', '')} {h.get('citation_label', '')} {str(h.get('text', ''))[:250]}".lower()
        if any(term.lower() in blob for term in expected_acts):
            return rank
    return None


def _sec_match(hits: list[dict[str, Any]], expected_sections: list[str], top_n: int = 6) -> int | None:
    if not expected_sections:
        return 1
    wanted = {_norm_sec(s) for s in expected_sections if _norm_sec(s)}
    for rank, h in enumerate(hits[:top_n], start=1):
        if _norm_sec(h.get("section_num")) in wanted:
            return rank
    return None


def _doc_match(hits: list[dict[str, Any]], doc_id: str, top_n: int = 10) -> int | None:
    if not doc_id:
        return None
    for rank, h in enumerate(hits[:top_n], start=1):
        if str(h.get("doc_id") or "") == doc_id:
            return rank
    return None


def eval_golden(legacy: BM25Store, sparse: QdrantSparseBM25Store, cases: list[dict[str, Any]]) -> None:
    rag_cases = [c for c in cases if c.get("expect_rag") and not c.get("expect_abstain")]
    print(f"\n=== GOLDEN EVAL ({len(rag_cases)} RAG cases) ===", flush=True)
    stats: dict[str, dict[str, Any]] = {
        "legacy": {"act6": 0, "sec6": 0, "sec_n": 0, "top1": 0, "mrr6": 0.0, "ms": []},
        "sparse": {"act6": 0, "sec6": 0, "sec_n": 0, "top1": 0, "mrr6": 0.0, "ms": []},
    }
    overlaps: list[float] = []
    regressions: list[str] = []

    for c in rag_cases:
        q = str(c["query"])
        exp_acts = list(c.get("expected_acts") or [])
        exp_secs = list(c.get("expected_sections") or [])
        t0 = time.perf_counter()
        lh = legacy.search_bm25(q, limit=10)
        stats["legacy"]["ms"].append((time.perf_counter() - t0) * 1000.0)
        t1 = time.perf_counter()
        sh = sparse.search_bm25(q, limit=10)
        stats["sparse"]["ms"].append((time.perf_counter() - t1) * 1000.0)

        l_ids = {str(h.get("chunk_id")) for h in lh}
        s_ids = {str(h.get("chunk_id")) for h in sh}
        overlaps.append(len(l_ids & s_ids) / max(1, len(l_ids)))

        l_act = _act_match(lh, exp_acts, 6)
        s_act = _act_match(sh, exp_acts, 6)
        l_sec = _sec_match(lh, exp_secs, 6) if exp_secs else None
        s_sec = _sec_match(sh, exp_secs, 6) if exp_secs else None

        for key, hits, ar, sr in (("legacy", lh, l_act, l_sec), ("sparse", sh, s_act, s_sec)):
            if ar is not None:
                stats[key]["act6"] += 1
                stats[key]["mrr6"] += 1.0 / ar
                if ar == 1:
                    stats[key]["top1"] += 1
            if exp_secs:
                stats[key]["sec_n"] += 1
                if sr is not None:
                    stats[key]["sec6"] += 1

        if (l_act is not None and s_act is None) or (exp_secs and l_sec is not None and s_sec is None):
            regressions.append(f"REGR {c.get('id')}: l_act={l_act} s_act={s_act} l_sec={l_sec} s_sec={s_sec} q={q[:55]}")
        elif (l_act is None and s_act is not None) or (exp_secs and l_sec is None and s_sec is not None):
            regressions.append(f"GAIN {c.get('id')}: l_act={l_act} s_act={s_act} l_sec={l_sec} s_sec={s_sec} q={q[:55]}")

    n = max(1, len(rag_cases))
    for key in ("legacy", "sparse"):
        s = stats[key]
        p50 = statistics.median(s["ms"])
        p95 = sorted(s["ms"])[int(0.95 * (len(s["ms"]) - 1))]
        print(
            f"{key:6s}: act@6={s['act6']}/{len(rag_cases)} ({100*s['act6']/n:.1f}%) "
            f"top1={s['top1']}/{len(rag_cases)} "
            f"sec@6={s['sec6']}/{s['sec_n']} "
            f"mrr@6={s['mrr6']/n:.4f} p50={p50:.1f}ms p95={p95:.1f}ms",
            flush=True,
        )
    print(f"avg_overlap@10={statistics.mean(overlaps):.4f}", flush=True)
    for line in regressions[:12]:
        print(" ", line, flush=True)


def eval_blind(legacy: BM25Store, sparse: QdrantSparseBM25Store, cases: list[dict[str, Any]], label: str) -> None:
    probes = [c for c in cases if c.get("expected_doc_id") and c.get("query")]
    if not probes:
        return
    print(f"\n=== {label} ({len(probes)} corpus probes) ===", flush=True)
    stats: dict[str, dict[str, Any]] = {
        "legacy": {"doc6": 0, "doc10": 0, "sec6": 0, "sec_n": 0, "mrr10": 0.0, "ms": []},
        "sparse": {"doc6": 0, "doc10": 0, "sec6": 0, "sec_n": 0, "mrr10": 0.0, "ms": []},
    }
    overlaps: list[float] = []
    for c in probes:
        q = str(c["query"])
        doc_id = str(c["expected_doc_id"])
        exp_sec = _norm_sec(c.get("expected_section"))

        t0 = time.perf_counter()
        lh = legacy.search_bm25(q, limit=10)
        stats["legacy"]["ms"].append((time.perf_counter() - t0) * 1000.0)
        t1 = time.perf_counter()
        sh = sparse.search_bm25(q, limit=10)
        stats["sparse"]["ms"].append((time.perf_counter() - t1) * 1000.0)

        l_ids = {str(h.get("chunk_id")) for h in lh}
        s_ids = {str(h.get("chunk_id")) for h in sh}
        overlaps.append(len(l_ids & s_ids) / max(1, len(l_ids)))

        for key, hits in (("legacy", lh), ("sparse", sh)):
            dr = _doc_match(hits, doc_id, 10)
            if dr is not None:
                stats[key]["doc10"] += 1
                stats[key]["mrr10"] += 1.0 / dr
                if dr <= 6:
                    stats[key]["doc6"] += 1
            if exp_sec:
                stats[key]["sec_n"] += 1
                for h in hits[:6]:
                    if str(h.get("doc_id") or "") == doc_id and _norm_sec(h.get("section_num")) == exp_sec:
                        stats[key]["sec6"] += 1
                        break

    n = max(1, len(probes))
    for key in ("legacy", "sparse"):
        s = stats[key]
        p50 = statistics.median(s["ms"])
        p95 = sorted(s["ms"])[int(0.95 * (len(s["ms"]) - 1))]
        print(
            f"{key:6s}: doc@6={s['doc6']}/{len(probes)} ({100*s['doc6']/n:.1f}%) "
            f"doc@10={s['doc10']}/{len(probes)} ({100*s['doc10']/n:.1f}%) "
            f"exact_sec@6={s['sec6']}/{s['sec_n']} ({100*s['sec6']/max(1,s['sec_n']):.1f}%) "
            f"mrr@10={s['mrr10']/n:.4f} p50={p50:.1f}ms p95={p95:.1f}ms",
            flush=True,
        )
    print(f"avg_overlap@10={statistics.mean(overlaps):.4f}", flush=True)


def eval_citation_lookup(legacy: BM25Store, sparse: QdrantSparseBM25Store) -> None:
    samples = [
        "Muluki Criminal Code 2074, Sec. 177",
        "Constitution of Nepal, Article 17",
        "Companies Act 2063, Sec. 9",
    ]
    print("\n=== CITATION LOOKUP ===", flush=True)
    for lbl in samples:
        lc = [c.get("chunk_id") for c in legacy.lookup_by_citation(lbl, limit=4)]
        sc = [c.get("chunk_id") for c in sparse.lookup_by_citation(lbl, limit=4)]
        ov = len(set(lc) & set(sc)) / max(1, len(lc)) if lc else (1.0 if not sc else 0.0)
        print(f"CIT overlap={ov:.2f} l={len(lc)} s={len(sc)} label={lbl}", flush=True)


if __name__ == "__main__":
    import sys

    qc = QdrantClient(url="http://wakil-qdrant:6333", prefer_grpc=True, timeout=60)
    ensure_sparse_collection(qc, DEFAULT_SPARSE_COLLECTION)
    legacy = BM25Store(index_path=DATA_DIR / "bm25_index.json")
    sparse = QdrantSparseBM25Store(client=qc, collection_name=DEFAULT_SPARSE_COLLECTION)
    print(f"COUNTS: legacy={legacy.count_docs()} sparse={sparse.count_docs()}", flush=True)

    if "--blind-only" not in sys.argv:
        eval_golden(legacy, sparse, _load_cases(EVAL_DIR / "golden_nepal_law.json"))
    eval_blind(legacy, sparse, _load_cases(EVAL_DIR / "blind_nepal_law_300.json"), "BLIND 300")
    eval_citation_lookup(legacy, sparse)
