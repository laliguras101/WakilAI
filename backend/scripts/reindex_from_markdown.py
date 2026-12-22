"""Re-index an existing WakilAI corpus from converted structured Markdown.

Replaces the (often garbled) PDF-extracted chunks of each document with chunks
chunked from the clean, visually-converted Markdown produced by
`prepare_law_corpus.py --convert`:

* Old chunks for the document's `doc_id` are deleted from Qdrant + BM25.
* The same `doc_id` is kept (resolved by PDF SHA-256 first, then by
  normalized Markdown stem for documents originally sourced from Markdown),
  so external references and the manifest stay stable.
* The manifest entry is updated (source_path -> converted .md, chunks_count,
  metadata marker `converted_with = gemini_vision`).
* Resumable: a document whose manifest entry is already marked
  `converted_with == "gemini_vision"` and whose chunk count matches BM25 is
  skipped, so re-running after an interruption continues where it stopped.

Usage (from the backend directory):
    python scripts/reindex_from_markdown.py \
        --md-root "C:/.../law_commission_md_clean" \
        --pdf-root "C:/.../law_commission_pdfs" \
        --out data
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
CONVERTED_MARKER = "gemini_vision"


def _norm_stem(name: str) -> str:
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


def worker_chunk_md(args: tuple[str, str, float]) -> dict:
    """Extract + chunk one converted Markdown file (runs in a worker process)."""
    from app.ingestion.chunker import chunk_document
    from app.ingestion.extractors import extract_bytes
    from app.ingestion.nepal_sources import (
        infer_act_name_from_path,
        infer_category_from_path_or_name,
    )

    md_path_str, pdf_path_str, min_quality = args
    md_path = Path(md_path_str)
    pdf_path = Path(pdf_path_str) if pdf_path_str else None
    started = time.perf_counter()
    try:
        md_bytes = md_path.read_bytes()
        md_sha = hashlib.sha256(md_bytes).hexdigest()
        pdf_sha = None
        if pdf_path is not None and pdf_path.is_file():
            pdf_sha = hashlib.sha256(pdf_path.read_bytes()).hexdigest()

        extracted = extract_bytes(md_bytes, md_path.name, source_path=str(md_path))
        act = infer_act_name_from_path(md_path)
        category = infer_category_from_path_or_name(md_path)
        # doc_id resolution happens in the parent; here we only chunk.
        tmp_doc_id = "doc-reindex"
        chunks = chunk_document(
            extracted,
            doc_id=tmp_doc_id,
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
                "md_path": str(md_path),
                "error": f"no usable chunks: all {len(chunks)} below min_quality={min_quality}",
                "chunks": [],
            }
        return {
            "md_path": str(md_path),
            "md_sha256": md_sha,
            "pdf_sha256": pdf_sha,
            "file_name": pdf_path.name if pdf_path is not None else md_path.name,
            "title": extracted.title or md_path.stem,
            "act_name": act,
            "category": category.value,
            "language": extracted.language,
            "chunks": [c.model_dump(mode="json") for c in kept],
            "chunks_total": len(chunks),
            "chunks_dropped": len(chunks) - len(kept),
            "quality_avg": round(sum(qualities) / len(qualities), 3) if qualities else 1.0,
            "quality_min": round(min(qualities), 3) if qualities else 1.0,
            "seconds": round(time.perf_counter() - started, 2),
            "error": None,
        }
    except Exception as exc:  # noqa: BLE001
        return {"md_path": str(md_path), "error": f"{type(exc).__name__}: {exc}"[:400], "chunks": []}


async def reindex(
    md_root: Path,
    pdf_root: Path,
    out: Path,
    *,
    workers: int,
    min_quality: float,
    checkpoint_every: int,
    limit: int,
    only_rel: list[str] | None,
) -> dict:
    from app.config import Settings
    from app.pipeline import WakilRAGPipeline

    manifest_path = out / "corpus_manifest.json"
    manifest_raw = json.loads(manifest_path.read_text(encoding="utf-8"))
    manifest: dict = dict(manifest_raw.get("documents", {}))

    md_files = sorted(md_root.rglob("*.md"))
    if only_rel:
        wanted = {r.replace("/", "\\").lower() for r in only_rel}
        md_files = [p for p in md_files if str(p.relative_to(md_root)).lower() in wanted or p.stem.lower() in wanted]
    if limit:
        md_files = md_files[:limit]
    if not md_files:
        raise SystemExit(f"No .md files under {md_root}")

    by_pdf_sha: dict[str, str] = {}
    by_md_sha: dict[str, str] = {}
    by_md_stem: dict[str, str] = {}
    for doc_id, d in manifest.items():
        fn = str(d.get("file_name") or "")
        sha = str(d.get("sha256") or "")
        if fn.lower().endswith((".md", ".markdown")):
            if sha:
                by_md_sha[sha] = doc_id
            by_md_stem[_norm_stem(fn)] = doc_id
        elif sha:
            by_pdf_sha[sha] = doc_id

    # Resolve doc_id + skip already-converted docs before doing any work.
    tasks: list[tuple[Path, Path | None, str, dict]] = []
    skipped_done: list[str] = []
    for md in md_files:
        rel = md.relative_to(md_root)
        pdf = pdf_root / rel.with_suffix(".pdf")
        pdf = pdf if pdf.is_file() else None
        doc_id = None
        entry = None
        if pdf is not None:
            sha = hashlib.sha256(pdf.read_bytes()).hexdigest()
            doc_id = by_pdf_sha.get(sha) or f"doc-{sha[:16]}"
            entry = manifest.get(doc_id)
        if entry is None:
            doc_id = by_md_stem.get(_norm_stem(md.name)) or by_md_sha.get(hashlib.sha256(md.read_bytes()).hexdigest())
            entry = manifest.get(doc_id) if doc_id else None
        if entry is None:
            # New Markdown for a PDF that wasn't in the manifest yet.
            if doc_id is None:
                doc_id = f"doc-{hashlib.sha256(md.read_bytes()).hexdigest()[:16]}"
        elif (entry.get("metadata") or {}).get("converted_with") == CONVERTED_MARKER:
            # Only skip when the indexed content is still the current Markdown file; if the
            # Markdown was re-converted/updated, process it again.
            try:
                current_sha = hashlib.sha256(md.read_bytes()).hexdigest()
            except OSError:
                current_sha = ""
            if current_sha and (entry.get("metadata") or {}).get("converted_md_sha256") == current_sha:
                skipped_done.append(doc_id)
                continue
        tasks.append((md, pdf, doc_id, entry or {}))

    print(
        f"REINDEX: {len(md_files)} md files | {len(skipped_done)} already converted | {len(tasks)} to (re)index | workers={workers}",
        flush=True,
    )

    results: dict[str, dict] = {}
    errors: list[dict] = []
    if tasks:
        started = time.perf_counter()
        with ProcessPoolExecutor(max_workers=workers) as pool:
            futs = {pool.submit(worker_chunk_md, (str(md), str(pdf) if pdf else "", min_quality)): (md, pdf, doc_id) for md, pdf, doc_id, _ in tasks}
            for done, fut in enumerate(as_completed(futs), start=1):
                md, pdf, doc_id = futs[fut]
                res = fut.result()
                if res.get("error"):
                    errors.append({"md": str(md), "error": res["error"]})
                    print(f"[CHUNK {done}/{len(tasks)}] ERROR {md.name[:70]} :: {res['error'][:140]}", flush=True)
                    continue
                # Re-key chunks to the canonical doc_id and regenerate chunk ids deterministically.
                import uuid

                from app.ingestion.chunker import _NAMESPACE_WAKIL_CHUNK

                rekeyed = []
                for idx, c in enumerate(res["chunks"]):
                    c = dict(c)
                    c["doc_id"] = doc_id
                    c["chunk_id"] = str(uuid.uuid5(_NAMESPACE_WAKIL_CHUNK, f"{doc_id}:{idx}:{c.get('section_num') or ''}"))
                    c["chunk_index"] = idx
                    rekeyed.append(c)
                res["chunks"] = rekeyed
                results[doc_id] = res
                if done % 20 == 0 or done == len(tasks):
                    nchunks = sum(len(r["chunks"]) for r in results.values())
                    print(f"[CHUNK {done}/{len(tasks)}] {len(results)} docs, {nchunks} chunks, {len(errors)} errors, {round(time.perf_counter()-started,1)}s", flush=True)
        print(f"CHUNK DONE in {round(time.perf_counter()-started,1)}s", flush=True)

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
        qdrant = retriever.qdrant_store
        bm25 = retriever.bm25_store
        print(f"INDEX: bm25_chunks={bm25.count_docs()} qdrant_points={qdrant.count_points()}", flush=True)

        # Persist BM25 only at checkpoints (each save serializes ~200MB JSON).
        bm25.__dict__["save"] = lambda: None
        bm25.__dict__["_rebuild_model"] = lambda: None

        def flush_state() -> None:
            bm25.__dict__.pop("save", None)
            bm25.__dict__.pop("_rebuild_model", None)
            bm25._rebuild_model()
            bm25.save()
            _write_json_atomic(manifest_path, {"version": 1, "documents": manifest})
            bm25.__dict__["save"] = lambda: None
            bm25.__dict__["_rebuild_model"] = lambda: None

        started = time.perf_counter()
        removed_chunks = 0
        added_chunks = 0
        processed = 0
        pending = 0
        doc_by_id = {doc_id: entry for _, _, doc_id, entry in tasks}
        md_by_id = {doc_id: (md, pdf) for md, pdf, doc_id, _ in tasks}
        try:
            for doc_id, res in results.items():
                md, pdf = md_by_id[doc_id]
                prev = doc_by_id[doc_id] or {}
                try:
                    # Delete straight from the stores (NOT pipeline.delete_document, which also rewrites the
                    # manifest on disk and would leave it inconsistent with the indexes if we crash mid-run).
                    outcome = await retriever.delete_document(doc_id)
                    removed_chunks += int(outcome.get("qdrant_deleted", 0) or 0)
                    # Keep BM25's id -> position map in sync with the shrunk chunk list (its rebuild is deferred).
                    bm25._chunk_pos = {
                        str(c.get("chunk_id")): i for i, c in enumerate(bm25._chunks)
                    }
                except Exception as exc:  # noqa: BLE001
                    errors.append({"md": str(md), "error": f"delete: {type(exc).__name__}: {exc}"[:300]})
                    print(f"[INDEX] ERROR delete {md.name[:70]} :: {exc}"[:200], flush=True)
                    continue
                try:
                    await retriever.index_chunks(res["chunks"])
                except Exception as exc:  # noqa: BLE001
                    errors.append({"md": str(md), "error": f"index: {type(exc).__name__}: {exc}"[:300]})
                    print(f"[INDEX] ERROR index {md.name[:70]} :: {exc}"[:200], flush=True)
                    continue
                added_chunks += len(res["chunks"])
                processed += 1
                manifest[doc_id] = {
                    "doc_id": doc_id,
                    "title": prev.get("title") or res["title"],
                    "act_name": prev.get("act_name") or res["act_name"],
                    "category": prev.get("category") or res["category"],
                    "language": res["language"],
                    "file_name": res["file_name"],
                    "source_path": str(md),
                    "source_url": prev.get("source_url"),
                    "sha256": res["pdf_sha256"] or prev.get("sha256") or res["md_sha256"],
                    "file_size_bytes": (pdf.stat().st_size if pdf is not None else md.stat().st_size),
                    "page_count": prev.get("page_count") or 1,
                    "chunks_count": len(res["chunks"]),
                    "status": "INDEXED",
                    "ingested_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                    "metadata": {
                        "quality_avg": res["quality_avg"],
                        "quality_min": res["quality_min"],
                        "chunks_dropped_low_quality": res["chunks_dropped"],
                        "min_text_quality": min_quality,
                        "converted_with": CONVERTED_MARKER,
                        "converted_md_sha256": res["md_sha256"],
                        "original_sha256": res["pdf_sha256"],
                    },
                }
                pending += 1
                if pending >= checkpoint_every or processed == len(results):
                    flush_state()
                    pending = 0
                    print(
                        f"[INDEX {processed}/{len(results)}] +{len(res['chunks'])} chunks (total +{added_chunks}, -{removed_chunks}) | "
                        f"manifest={len(manifest)} | bm25={bm25.count_docs()} | elapsed={round(time.perf_counter()-started,1)}s",
                        flush=True,
                    )
        finally:
            flush_state()
        final_bm25 = bm25.count_docs()
        final_qdrant = qdrant.count_points()
    finally:
        await pipeline.shutdown()

    summary = {
        "md_root": str(md_root),
        "pdf_root": str(pdf_root),
        "out": str(out),
        "md_files_total": len(md_files),
        "skipped_already_converted": len(skipped_done),
        "docs_processed": processed,
        "errors": errors,
        "removed_old_chunks": removed_chunks,
        "added_new_chunks": added_chunks,
        "manifest_documents": len(manifest),
        "bm25_chunks": final_bm25,
        "qdrant_points": final_qdrant,
    }
    _write_json_atomic(out / "reindex_summary.json", summary)
    print(json.dumps(summary, ensure_ascii=False, indent=1), flush=True)
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--md-root", required=True, type=Path, help="Directory of converted .md files (e.g. law_commission_md_clean).")
    parser.add_argument("--pdf-root", required=True, type=Path, help="Directory of source PDFs (for SHA-256 -> doc_id mapping).")
    parser.add_argument("--out", default=Path("data"), type=Path, help="Existing corpus data directory (default: backend/data).")
    parser.add_argument("--workers", type=int, default=max((os.cpu_count() or 4) - 4, 2))
    parser.add_argument("--min-quality", type=float, default=MIN_QUALITY_DEFAULT)
    parser.add_argument("--limit", type=int, default=0, help="Only process the first N MD files (0 = all).")
    parser.add_argument("--rel", action="append", default=None, help="Only process these md relative paths / stems (repeatable).")
    parser.add_argument("--checkpoint-every", type=int, default=15)
    args = parser.parse_args()

    out = args.out if args.out.is_absolute() else (_BACKEND_ROOT / args.out)
    asyncio.run(
        reindex(
            args.md_root.resolve(),
            args.pdf_root.resolve(),
            out.resolve(),
            workers=max(1, args.workers),
            min_quality=args.min_quality,
            checkpoint_every=max(1, args.checkpoint_every),
            limit=max(0, args.limit),
            only_rel=args.rel,
        )
    )


if __name__ == "__main__":
    main()
