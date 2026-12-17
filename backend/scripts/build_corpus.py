"""Parallel Nepal Law Commission corpus builder (extract -> chunk -> embed -> index).

Stage A extracts and chunks PDFs in a process pool (mirroring
`IngestionPipeline.ingest_file`: same act/category inference, chunk sizes,
Devanagari repair and quality scoring).  Stage B indexes everything in one
process: FastEmbed embeddings (CUDA when available) are written to Qdrant and
BM25 with the expensive whole-index BM25 rebuild/persist deferred to the end.

Usage (from the backend directory):
    python scripts/build_corpus.py --source "D:/law_commission_pdfs" --out data
    python scripts/build_corpus.py --source ... --out ... --workers 12 --min-quality 0.25

The produced `bm25_index.json` and `qdrant/` store are build artifacts (hundreds
of MB) and must stay out of git; only this script and the manifest format are
versioned.  Re-running is idempotent per document via the SHA-256 manifest.
"""

from __future__ import annotations

import argparse
import asyncio
import collections
import hashlib
import json
import sys
import time
from concurrent.futures import ProcessPoolExecutor, as_completed
from pathlib import Path

_BACKEND_ROOT = Path(__file__).resolve().parents[1]
if str(_BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(_BACKEND_ROOT))

MIN_QUALITY_DEFAULT = 0.25
EMBED_BATCH_SIZE = 512


def worker_extract(path_str: str, min_quality: float) -> dict:
    """Extract + chunk one PDF (runs inside a worker process)."""
    from app.ingestion.chunker import chunk_document
    from app.ingestion.extractors import extract_bytes
    from app.ingestion.nepal_sources import (
        infer_act_name_from_path,
        infer_category_from_path_or_name,
    )

    fp = Path(path_str)
    started = time.perf_counter()
    try:
        content = fp.read_bytes()
        extracted = extract_bytes(content, fp.name, source_path=str(fp))
        act = infer_act_name_from_path(fp)
        category = infer_category_from_path_or_name(fp)
        sha256 = hashlib.sha256(content).hexdigest()
        chunks = chunk_document(
            extracted,
            doc_id=f"doc-{sha256[:16]}",
            act_name=act,
            category=category,
            language=extracted.language,
            max_chars=1200,
            chunk_overlap=200,
        )
        qualities = [float(c.metadata.get("text_quality", 1.0)) for c in chunks]
        kept = [c for c, q in zip(chunks, qualities) if q >= min_quality]
        return {
            "path": str(fp),
            "sha256": sha256,
            "doc_id": f"doc-{sha256[:16]}",
            "file_name": fp.name,
            "file_size_bytes": len(content),
            "title": extracted.title or fp.stem,
            "act_name": act,
            "category": category.value,
            "language": extracted.language,
            "page_count": extracted.page_count,
            "chunks": [c.model_dump(mode="json") for c in kept],
            "chunks_dropped": len(chunks) - len(kept),
            "quality_avg": round(sum(qualities) / len(qualities), 3) if qualities else 1.0,
            "quality_min": round(min(qualities), 3) if qualities else 1.0,
            "seconds": round(time.perf_counter() - started, 2),
            "error": None,
        }
    except Exception as exc:  # noqa: BLE001 - per-file failure isolation
        return {
            "path": str(fp),
            "error": f"{type(exc).__name__}: {exc}"[:400],
            "seconds": round(time.perf_counter() - started, 2),
            "chunks": [],
            "chunks_dropped": 0,
        }


async def build(source: Path, out: Path, workers: int, min_quality: float) -> dict:
    from app.config import Settings
    from app.pipeline import WakilRAGPipeline

    files = sorted(source.rglob("*.pdf"))
    if not files:
        raise SystemExit(f"No PDFs found under {source}")
    print(f"BUILD: {len(files)} PDFs, {workers} workers -> {out}", flush=True)
    out.mkdir(parents=True, exist_ok=True)

    started = time.perf_counter()
    docs: list[dict] = []
    seen_sha: set[str] = set()
    errors: list[dict] = []
    duplicates = 0
    with ProcessPoolExecutor(max_workers=workers) as pool:
        futures = [pool.submit(worker_extract, str(f), min_quality) for f in files]
        for done, fut in enumerate(as_completed(futures), start=1):
            res = fut.result()
            if res.get("error"):
                errors.append({"file": res["path"], "error": res["error"]})
                print(f"[{done}/{len(files)}] ERROR {res['path'][-70:]} :: {res['error'][:120]}", flush=True)
                continue
            if res["sha256"] in seen_sha:
                duplicates += 1
                continue
            seen_sha.add(res["sha256"])
            docs.append(res)
            if done % 50 == 0 or done == len(files):
                print(
                    f"[{done}/{len(files)}] last: {res['category']} {res['language']} "
                    f"{len(res['chunks'])}ch(+{res['chunks_dropped']} dropped) q={res['quality_avg']}",
                    flush=True,
                )
    extract_seconds = round(time.perf_counter() - started, 1)
    print(f"EXTRACT DONE {extract_seconds}s: {len(docs)} docs, {duplicates} dupes, {len(errors)} errors", flush=True)

    settings = Settings(
        qdrant_path=out / "qdrant",
        bm25_path=out / "bm25_index.json",
        manifest_path=out / "corpus_manifest.json",
        raw_data_dir=out / "raw",
    )
    settings.ensure_data_dirs()
    pipeline = WakilRAGPipeline(settings=settings)
    await pipeline.startup()
    retriever = pipeline.retriever
    provider = retriever.embedding_provider
    bm25 = retriever.bm25_store
    # upsert_chunks rewrites the whole index per call; defer rebuild+persist.
    bm25.__dict__["save"] = lambda: None
    bm25.__dict__["_rebuild_model"] = lambda: None
    original_embed = provider.embed_documents

    async def large_batch_embed(texts, batch_size=EMBED_BATCH_SIZE):
        return await original_embed(texts, batch_size=EMBED_BATCH_SIZE)

    provider.embed_documents = large_batch_embed

    index_started = time.perf_counter()
    total_chunks = 0
    try:
        for i, doc in enumerate(docs, start=1):
            await retriever.index_chunks(doc["chunks"])
            total_chunks += len(doc["chunks"])
            if i % 50 == 0 or i == len(docs):
                print(f"INDEX [{i}/{len(docs)}] {total_chunks} chunks in {round(time.perf_counter() - index_started, 1)}s", flush=True)
    finally:
        bm25.__dict__.pop("save", None)
        bm25.__dict__.pop("_rebuild_model", None)
        bm25._rebuild_model()
        bm25.save()
    index_seconds = round(time.perf_counter() - index_started, 1)

    manifest = {"version": 1, "documents": {}}
    for doc in docs:
        manifest["documents"][doc["doc_id"]] = {
            "doc_id": doc["doc_id"],
            "title": doc["title"],
            "act_name": doc["act_name"],
            "category": doc["category"],
            "language": doc["language"],
            "file_name": doc["file_name"],
            "source_path": doc["path"],
            "source_url": None,
            "sha256": doc["sha256"],
            "file_size_bytes": doc["file_size_bytes"],
            "page_count": doc["page_count"],
            "chunks_count": len(doc["chunks"]),
            "status": "INDEXED",
            "ingested_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "metadata": {
                "quality_avg": doc["quality_avg"],
                "quality_min": doc["quality_min"],
                "chunks_dropped_low_quality": doc["chunks_dropped"],
            },
        }
    (out / "corpus_manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=1), encoding="utf-8"
    )

    health = await pipeline.health()
    summary = {
        "files_total": len(files),
        "docs_indexed": len(docs),
        "duplicate_sha": duplicates,
        "errors": errors,
        "extract_seconds": extract_seconds,
        "index_seconds": index_seconds,
        "total_chunks": total_chunks,
        "chunks_dropped_low_quality": sum(d["chunks_dropped"] for d in docs),
        "bm25_index_mb": round((out / "bm25_index.json").stat().st_size / 1_000_000, 1),
        "categories": dict(collections.Counter(d["category"] for d in docs)),
        "languages": dict(collections.Counter(d["language"] for d in docs)),
        "qdrant_points": health.qdrant_points,
        "bm25_docs": health.bm25_docs,
        "embedding_provider": provider.provider_name,
    }
    print(json.dumps(summary, ensure_ascii=False, indent=1), flush=True)
    (out / "build_summary.json").write_text(
        json.dumps(summary, ensure_ascii=False, indent=1), encoding="utf-8"
    )
    await pipeline.shutdown()
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path, help="Directory containing statutory PDFs.")
    parser.add_argument("--out", default=Path("data"), type=Path, help="Output directory for the built corpus (default: backend/data).")
    parser.add_argument("--workers", type=int, default=max((__import__("os").cpu_count() or 4) - 4, 2))
    parser.add_argument("--min-quality", type=float, default=MIN_QUALITY_DEFAULT)
    args = parser.parse_args()
    asyncio.run(build(args.source, args.out, args.workers, args.min_quality))


if __name__ == "__main__":
    main()