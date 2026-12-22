"""Incrementally add a folder of statutory PDFs to an existing WakilAI corpus.

Extraction + chunking runs in a process pool (same logic as `build_corpus.py`);
embedding and indexing run in this process and merge into the existing
`qdrant/`, `bm25_index.json`, and `corpus_manifest.json` instead of replacing
them.

* Files already represented in the manifest are skipped by SHA-256.
* PDFs whose normalized stem matches an existing Markdown-sourced document
  are skipped by title (the Markdown is the canonical text for those) unless
  `--no-skip-md-titles` is passed.
* Existing manifest documents that have BM25 chunks but no dense vectors in
  Qdrant are backfilled automatically.
* Re-running is resumable: anything already recorded in the manifest is
  skipped, and the manifest + BM25 index are checkpointed every
  `--checkpoint-every` documents.

Usage (from the backend directory):
    python scripts/add_pdfs_to_corpus.py --source "C:/path/to/law_commission_pdfs"
"""

from __future__ import annotations

import argparse
import asyncio
import collections
import hashlib
import json
import os
import re
import sys
import tempfile
import time
from concurrent.futures import ProcessPoolExecutor, as_completed
from pathlib import Path

_BACKEND_ROOT = Path(__file__).resolve().parents[1]
if str(_BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(_BACKEND_ROOT))

MIN_QUALITY_DEFAULT = 0.25


def _norm_stem(name: str) -> str:
    """Lower-case alphanumeric/Devanagari-only stem used for title similarity."""
    stem = Path(name).stem.lower()
    return re.sub(r"[^a-z0-9\u0900-\u097F]+", "", stem)


def _write_json_atomic(path: Path, payload: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        mode="w",
        encoding="utf-8",
        dir=str(path.parent),
        prefix=f".{path.name}_",
        suffix=".tmp",
        delete=False,
    ) as tmp:
        json.dump(payload, tmp, ensure_ascii=False, indent=1)
        tmp_path = Path(tmp.name)
    os.replace(tmp_path, path)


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
        doc_id = f"doc-{sha256[:16]}"
        chunks = chunk_document(
            extracted,
            doc_id=doc_id,
            act_name=act,
            category=category,
            language=extracted.language,
            max_chars=1200,
            chunk_overlap=200,
        )
        qualities = [float(c.metadata.get("text_quality", 1.0)) for c in chunks]
        kept = [c for c, q in zip(chunks, qualities) if q >= min_quality]
        if not kept:
            return {
                "path": str(fp),
                "error": (
                    f"no usable chunks: all {len(chunks)} chunks below min_quality={min_quality} "
                    f"(avg q={round(sum(qualities) / len(qualities), 3) if qualities else 0.0})"
                ),
                "seconds": round(time.perf_counter() - started, 2),
                "chunks": [],
                "chunks_dropped": len(chunks),
            }
        return {
            "path": str(fp),
            "sha256": sha256,
            "doc_id": doc_id,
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
            "metadata": dict(extracted.metadata),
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


def _manifest_entry(doc: dict, min_quality: float) -> dict:
    return {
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
            "min_text_quality": min_quality,
            **{k: v for k, v in (doc.get("metadata") or {}).items() if k in ("preeti_pages", "pypdf_fallback_pages")},
        },
    }


async def add_pdfs(
    source: Path,
    out: Path,
    *,
    workers: int,
    min_quality: float,
    limit: int,
    skip_md_titles: bool,
    checkpoint_every: int,
) -> dict:
    from app.config import Settings
    from app.pipeline import WakilRAGPipeline

    manifest_path = out / "corpus_manifest.json"
    if manifest_path.exists():
        manifest_raw = json.loads(manifest_path.read_text(encoding="utf-8"))
        manifest: dict = dict(manifest_raw.get("documents", {}))
    else:
        manifest = {}

    existing_sha = {str(m.get("sha256")) for m in manifest.values() if m.get("sha256")}
    md_stems = {
        _norm_stem(str(m.get("file_name") or ""))
        for m in manifest.values()
        if str(m.get("file_name") or "").lower().endswith((".md", ".markdown"))
    }
    md_stems.discard("")

    all_files = sorted(source.rglob("*.pdf"))
    if not all_files:
        raise SystemExit(f"No PDFs found under {source}")

    to_process: list[tuple[Path, str]] = []
    skipped_existing_sha: list[str] = []
    skipped_md_title: list[str] = []
    for fp in all_files:
        rel = str(fp.relative_to(source))
        try:
            sha = hashlib.sha256(fp.read_bytes()).hexdigest()
        except Exception as exc:  # noqa: BLE001
            print(f"SKIP unreadable {rel}: {exc}", flush=True)
            continue
        if sha in existing_sha:
            skipped_existing_sha.append(rel)
            continue
        if skip_md_titles and _norm_stem(fp.name) in md_stems:
            skipped_md_title.append(rel)
            continue
        to_process.append((fp, sha))
    if limit:
        to_process = to_process[:limit]

    print(
        f"ADD: {len(all_files)} PDFs under {source} | "
        f"{len(skipped_existing_sha)} already embedded (sha256) | "
        f"{len(skipped_md_title)} covered by Markdown docs | "
        f"{len(to_process)} to process | workers={workers}",
        flush=True,
    )

    errors: list[dict] = []
    duplicates: list[str] = []
    docs: list[dict] = []
    seen_sha = set(existing_sha)
    extract_started = time.perf_counter()
    if to_process:
        with ProcessPoolExecutor(max_workers=workers) as pool:
            futures = {pool.submit(worker_extract, str(p), min_quality): p for p, _ in to_process}
            for done, fut in enumerate(as_completed(futures), start=1):
                p = futures[fut]
                rel = str(p.relative_to(source))
                res = fut.result()
                if res.get("error"):
                    errors.append({"file": str(p), "rel": rel, "error": res["error"]})
                    print(f"[EXTRACT {done}/{len(to_process)}] ERROR {rel[:80]} :: {res['error'][:140]}", flush=True)
                    continue
                if res["sha256"] in seen_sha:
                    duplicates.append(rel)
                    continue
                seen_sha.add(res["sha256"])
                docs.append(res)
                if done % 25 == 0 or done == len(to_process):
                    print(
                        f"[EXTRACT {done}/{len(to_process)}] {len(docs)} docs ready, "
                        f"{len(errors)} errors, {round(time.perf_counter() - extract_started, 1)}s",
                        flush=True,
                    )
    print(
        f"EXTRACT DONE in {round(time.perf_counter() - extract_started, 1)}s: "
        f"{len(docs)} docs, {len(duplicates)} in-batch duplicates, {len(errors)} errors",
        flush=True,
    )

    settings = Settings(
        qdrant_path=out / "qdrant",
        bm25_path=out / "bm25_index.json",
        manifest_path=out / "corpus_manifest.json",
        raw_data_dir=out / "raw",
    )
    settings.ensure_data_dirs()
    pipeline = WakilRAGPipeline(settings=settings)
    await pipeline.startup()
    try:
        retriever = pipeline.retriever
        provider = retriever.embedding_provider
        qdrant = retriever.qdrant_store
        bm25 = retriever.bm25_store
        print(
            f"INDEX: provider={provider.provider_name} model={provider.model_name} dim={provider.dimension} "
            f"bm25_chunks={bm25.count_docs()} qdrant_points={qdrant.count_points()}",
            flush=True,
        )

        # 1) Backfill dense vectors for manifest docs that exist only in BM25.
        from qdrant_client import models as qmodels

        backfilled_chunks = 0
        backfilled_docs = 0
        for doc_id in list(manifest.keys()):
            chunks = bm25.list_doc_chunks(doc_id)
            if not chunks:
                continue
            if qdrant.client.collection_exists(qdrant.collection_name):
                qfilter = qmodels.Filter(
                    must=[qmodels.FieldCondition(key="doc_id", match=qmodels.MatchValue(value=doc_id))]
                )
                have = int(
                    qdrant.client.count(
                        collection_name=qdrant.collection_name, count_filter=qfilter, exact=True
                    ).count
                )
            else:
                have = 0
            if have >= len(chunks):
                continue
            await retriever.index_chunks(chunks)
            backfilled_chunks += len(chunks)
            backfilled_docs += 1
            print(f"[BACKFILL] {doc_id} {len(chunks)} chunks embedded into Qdrant", flush=True)
        if backfilled_docs:
            print(f"BACKFILL DONE: {backfilled_docs} docs / {backfilled_chunks} chunks", flush=True)

        # 2) Index the new documents, deferring the O(n) BM25 rebuild/save to checkpoints.
        def defer_bm25_persist() -> None:
            bm25.__dict__["save"] = lambda: None
            bm25.__dict__["_rebuild_model"] = lambda: None

        def flush_state() -> None:
            bm25.__dict__.pop("save", None)
            bm25.__dict__.pop("_rebuild_model", None)
            bm25._rebuild_model()
            bm25.save()
            _write_json_atomic(manifest_path, {"version": 1, "documents": manifest})
            defer_bm25_persist()

        defer_bm25_persist()
        index_started = time.perf_counter()
        total_new_chunks = 0
        pending = 0
        final_bm25_chunks: int | None = None
        final_qdrant_points: int | None = None
        try:
            for i, doc in enumerate(docs, start=1):
                rel = str(Path(doc["path"]).relative_to(source))
                try:
                    await retriever.index_chunks(doc["chunks"])
                except Exception as exc:  # noqa: BLE001 - keep the batch running
                    errors.append(
                        {"file": doc["path"], "rel": rel, "error": f"indexing: {type(exc).__name__}: {exc}"[:400]}
                    )
                    print(f"[INDEX {i}/{len(docs)}] ERROR {rel[:80]} :: {exc}"[:220], flush=True)
                    continue
                total_new_chunks += len(doc["chunks"])
                manifest[doc["doc_id"]] = _manifest_entry(doc, min_quality)
                pending += 1
                if pending >= checkpoint_every or i == len(docs):
                    flush_state()
                    pending = 0
                    print(
                        f"[INDEX {i}/{len(docs)}] +{len(doc['chunks'])} chunks (total new {total_new_chunks}) | "
                        f"manifest={len(manifest)} | bm25={bm25.count_docs()} | "
                        f"elapsed={round(time.perf_counter() - index_started, 1)}s",
                        flush=True,
                    )
        finally:
            flush_state()
        index_seconds = round(time.perf_counter() - index_started, 1)
        final_bm25_chunks = bm25.count_docs()
        final_qdrant_points = qdrant.count_points()
    finally:
        await pipeline.shutdown()

    summary = {
        "source": str(source),
        "out": str(out),
        "files_total": len(all_files),
        "skipped_existing_sha": len(skipped_existing_sha),
        "skipped_md_title": len(skipped_md_title),
        "processed_candidates": len(to_process),
        "docs_indexed": len(docs),
        "duplicates_in_batch": duplicates,
        "errors": errors,
        "backfilled_docs": backfilled_docs,
        "backfilled_chunks": backfilled_chunks,
        "new_chunks_indexed": total_new_chunks,
        "chunks_dropped_low_quality": sum(d["chunks_dropped"] for d in docs),
        "extract_seconds": round(time.perf_counter() - extract_started, 1),
        "index_seconds": index_seconds,
        "manifest_documents": len(manifest),
        "bm25_chunks": final_bm25_chunks,
        "qdrant_points": final_qdrant_points,
        "embedding_provider": provider.provider_name if "provider" in locals() else None,
        "categories_new": dict(collections.Counter(d["category"] for d in docs)),
        "languages_new": dict(collections.Counter(d["language"] for d in docs)),
        "skip_md_title_files": skipped_md_title,
    }
    _write_json_atomic(out / "add_pdfs_summary.json", summary)
    print(json.dumps({k: v for k, v in summary.items() if k not in ("errors", "skip_md_title_files", "duplicates_in_batch")}, ensure_ascii=False, indent=1), flush=True)
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", required=True, type=Path, help="Directory containing statutory PDFs.")
    parser.add_argument("--out", default=Path("data"), type=Path, help="Existing corpus data directory (default: backend/data).")
    parser.add_argument("--workers", type=int, default=max((os.cpu_count() or 4) - 4, 2))
    parser.add_argument("--min-quality", type=float, default=MIN_QUALITY_DEFAULT)
    parser.add_argument("--limit", type=int, default=0, help="Only process the first N candidate PDFs (0 = all).")
    parser.add_argument("--no-skip-md-titles", action="store_true", help="Also ingest PDFs covered by existing Markdown documents.")
    parser.add_argument("--checkpoint-every", type=int, default=25)
    args = parser.parse_args()

    out = args.out if args.out.is_absolute() else (_BACKEND_ROOT / args.out)
    source = args.source if args.source.is_absolute() else (Path.cwd() / args.source)
    asyncio.run(
        add_pdfs(
            source.resolve(),
            out.resolve(),
            workers=max(1, args.workers),
            min_quality=args.min_quality,
            limit=max(0, args.limit),
            skip_md_titles=not args.no_skip_md_titles,
            checkpoint_every=max(1, args.checkpoint_every),
        )
    )


if __name__ == "__main__":
    main()
