"""Compare Qwen3-Embedding-0.6B (+ optional BAAI/bge-reranker-v2-m3) on strict 95-item eval."""

from __future__ import annotations

import argparse
import asyncio
import json
import sys
import time
from pathlib import Path
from typing import Any

BACKEND_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(BACKEND_DIR))

from app.config import get_settings
from app.rag.bm25_store import BM25Store
from app.rag.embeddings import EmbeddingProvider
from app.rag.hybrid_retriever import HybridRetriever
from app.rag.qdrant_store import QdrantVectorStore
from app.rag.tokenizer import normalize_nepali_digits


def _act_hit(chunks: list[Any], expected_acts: list[str]) -> bool:
    if not expected_acts:
        return True
    blob = " | ".join(
        f"{getattr(c, 'act_name', '')} {getattr(c, 'citation_label', '')} {getattr(c, 'text', '')[:250]}"
        for c in chunks
    ).lower()
    return any(term.lower() in blob for term in expected_acts)


def _strict_section_rank(chunks: list[Any], expected_sections: list[str]) -> int | None:
    if not expected_sections:
        return 1
    wanted = {normalize_nepali_digits(str(s)).strip() for s in expected_sections}
    for idx, c in enumerate(chunks, start=1):
        sec = normalize_nepali_digits(str(getattr(c, "section_num", "") or "")).strip()
        if sec and sec in wanted:
            return idx
    return None


def _act_rank(chunks: list[Any], expected_acts: list[str]) -> int | None:
    if not expected_acts:
        return 1
    for idx, c in enumerate(chunks, start=1):
        blob = f"{getattr(c, 'act_name', '')} {getattr(c, 'citation_label', '')} {getattr(c, 'text', '')[:250]}".lower()
        if any(term.lower() in blob for term in expected_acts):
            return idx
    return None


async def evaluate(
    *,
    items: list[dict[str, Any]],
    qdrant_path: str,
    provider_tag: str,
    model_name: str,
    dim: int,
    reranker_enabled: bool,
    reranker_model: str,
    top_k: int,
) -> dict[str, Any]:
    base = get_settings()
    settings = base.model_copy(
        update={
            "qdrant_path": Path(qdrant_path),
            "qdrant_provider_tag": provider_tag,
            "embedding_provider": "torch_local",
            "torch_embedding_model": model_name,
            "embedding_dim": dim,
            "reranker_enabled": reranker_enabled,
            "reranker_model": reranker_model,
            "reranker_top_n": 24,
        }
    )
    embedder = EmbeddingProvider(settings=settings, provider="torch_local", model_name=model_name, dimension=dim)
    store = QdrantVectorStore(
        settings=settings,
        embedding_provider=provider_tag,
        dimension=dim,
        qdrant_path=Path(qdrant_path),
        qdrant_url="",
    )
    bm25 = BM25Store(settings=settings)
    retriever = HybridRetriever(
        settings=settings,
        embedding_provider=embedder,
        qdrant_store=store,
        bm25_store=bm25,
    )

    rag_items = [it for it in items if it.get("expect_rag") and not it.get("expect_abstain")]
    # Warm up models once so latency excludes cold load
    await retriever.search(query="test warmup privacy article 28", top_k=top_k)

    act_ok = sec_ok = sec_top1 = act_top1 = 0
    mrr_sum = 0.0
    latencies: list[float] = []
    misses: list[dict[str, Any]] = []
    for it in rag_items:
        t0 = time.perf_counter()
        resp = await retriever.search(query=it["query"], top_k=top_k)
        latencies.append((time.perf_counter() - t0) * 1000)
        a_rank = _act_rank(resp.results, it.get("expected_acts") or [])
        s_rank = _strict_section_rank(resp.results, it.get("expected_sections") or [])
        if a_rank is not None:
            act_ok += 1
            if a_rank == 1:
                act_top1 += 1
        if s_rank is not None:
            sec_ok += 1
            if s_rank == 1:
                sec_top1 += 1
        if it.get("expected_sections"):
            if s_rank is not None:
                mrr_sum += 1.0 / s_rank
        elif a_rank is not None:
            mrr_sum += 1.0 / a_rank
        if a_rank is None or s_rank is None:
            misses.append(
                {
                    "id": it["id"],
                    "query": it["query"],
                    "act_hit": a_rank is not None,
                    "strict_sec_hit": s_rank is not None,
                    "top": [f"{c.act_name[:40]} sec={c.section_num} ({c.score:.4f})" for c in resp.results[:6]],
                }
            )
    store.close()
    n = len(rag_items)
    return {
        "config": f"{model_name} + {'bge-reranker-v2-m3' if reranker_enabled else 'deterministic'}",
        "n": n,
        "act_recall_at_k": f"{act_ok}/{n} ({act_ok/n*100:.2f}%)",
        "act_top1": f"{act_top1}/{n} ({act_top1/n*100:.2f}%)",
        "strict_section_recall_at_k": f"{sec_ok}/{n} ({sec_ok/n*100:.2f}%)",
        "strict_section_top1": f"{sec_top1}/{n} ({sec_top1/n*100:.2f}%)",
        "mrr": round(mrr_sum / n, 4),
        "avg_ms": round(sum(latencies) / n, 1),
        "misses": misses,
    }


async def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--qdrant-path", default="data/qdrant_qwen3")
    parser.add_argument("--provider-tag", default="local_qwen3")
    parser.add_argument("--model", default="Qwen/Qwen3-Embedding-0.6B")
    parser.add_argument("--dim", type=int, default=1024)
    parser.add_argument("--top-k", type=int, default=6)
    parser.add_argument("--reranker", action="store_true")
    parser.add_argument("--reranker-model", default="BAAI/bge-reranker-v2-m3")
    parser.add_argument("--out", default="eval/last_local_gpu_retrieval_report.json")
    args = parser.parse_args()

    items = json.loads((Path(__file__).resolve().parent / "golden_nepal_law.json").read_text(encoding="utf-8"))
    report = await evaluate(
        items=items,
        qdrant_path=args.qdrant_path,
        provider_tag=args.provider_tag,
        model_name=args.model,
        dim=args.dim,
        reranker_enabled=args.reranker,
        reranker_model=args.reranker_model,
        top_k=args.top_k,
    )
    Path(args.out).write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    asyncio.run(main())
