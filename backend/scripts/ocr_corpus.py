"""GPU OCR recovery for corrupted Nepali statutory PDFs (optional `ocr` extras).

The Law Commission PDFs often carry a broken text layer (legacy fonts or bad
ToUnicode maps).  This script renders pages with PyMuPDF and reads them with
EasyOCR (`ne` + `en`) on CUDA, but only for pages whose extracted text scores
below `--min-quality`, and writes one JSON line per page so the run is
resumable.

Usage (from the backend directory):
    python scripts/ocr_corpus.py --source "D:/law_commission_pdfs" --out data/ocr_pages.jsonl
    python scripts/ocr_corpus.py --source ... --out ... --max-docs 25 --min-quality 0.5

Requires the optional OCR extras:
    pip install easyocr pymupdf torch   # install the CUDA torch build for GPU
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

_BACKEND_ROOT = Path(__file__).resolve().parents[1]
if str(_BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(_BACKEND_ROOT))

from app.ingestion.text_quality import score_text_quality  # noqa: E402


def _iter_pdfs(source: Path) -> list[Path]:
    return sorted(source.rglob("*.pdf")) if source.is_dir() else [source]


def _load_done(out: Path) -> set[str]:
    done: set[str] = set()
    if out.exists():
        for line in out.read_text(encoding="utf-8").splitlines():
            try:
                done.add(json.loads(line)["source_path"])
            except Exception:
                continue
    return done


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path, help="PDF file or directory.")
    parser.add_argument("--out", required=True, type=Path, help="JSONL output (resumable).")
    parser.add_argument(
        "--min-quality",
        type=float,
        default=0.95,
        help="OCR pages scoring below this (0..1). The score is 1 - bad_word_ratio, "
        "so 0.95 still recovers pages with ~5%% corrupted words; 1.0 OCRs everything.",
    )
    parser.add_argument("--max-docs", type=int, default=0, help="Limit documents (0 = all).")
    parser.add_argument("--max-pages", type=int, default=0, help="Limit pages per document (0 = all).")
    parser.add_argument("--dpi", type=int, default=200)
    parser.add_argument("--device", default="auto", choices=["auto", "cuda", "cpu"])
    args = parser.parse_args()

    import numpy as np
    import pymupdf
    import pypdf
    import easyocr

    gpu = args.device == "cuda" or (args.device == "auto" and _cuda_available())
    print(f"EasyOCR ne+en device={'cuda' if gpu else 'cpu'}", flush=True)
    reader = easyocr.Reader(["ne", "en"], gpu=gpu, verbose=False)

    out = args.out
    out.parent.mkdir(parents=True, exist_ok=True)
    done = _load_done(out)
    pdfs = _iter_pdfs(args.source)
    if args.max_docs:
        pdfs = pdfs[: args.max_docs]
    written = 0
    started = time.perf_counter()
    with out.open("a", encoding="utf-8") as fh:
        for i, pdf_path in enumerate(pdfs, start=1):
            key = str(pdf_path.resolve())
            if key in done:
                continue
            try:
                reader_pdf = pypdf.PdfReader(str(pdf_path))
            except Exception as exc:
                print(f"[{i}/{len(pdfs)}] SKIP unreadable {pdf_path.name}: {exc}", flush=True)
                continue
            doc_started = time.perf_counter()
            ocr_pages = 0
            with pymupdf.open(pdf_path) as doc:
                limit = doc.page_count if not args.max_pages else min(doc.page_count, args.max_pages)
                for page_idx in range(limit):
                    extracted = ""
                    if page_idx < len(reader_pdf.pages):
                        try:
                            extracted = reader_pdf.pages[page_idx].extract_text() or ""
                        except Exception:
                            extracted = ""
                    if score_text_quality(extracted) >= args.min_quality:
                        continue
                    page = doc[page_idx]
                    pix = page.get_pixmap(dpi=args.dpi)
                    img = np.frombuffer(pix.samples, dtype=np.uint8).reshape(pix.height, pix.width, pix.n)
                    if pix.n == 4:
                        img = img[:, :, :3]
                    lines = reader.readtext(img, detail=0, paragraph=True)
                    ocr_text = "\n".join(lines).strip()
                    if not ocr_text:
                        continue
                    ocr_pages += 1
                    fh.write(json.dumps({
                        "source_path": key,
                        "page_number": page_idx + 1,
                        "ocr_text": ocr_text,
                        "extracted_chars": len(extracted),
                        "quality_before": score_text_quality(extracted),
                        "quality_after": score_text_quality(ocr_text),
                    }, ensure_ascii=False) + "\n")
                    fh.flush()
                    written += 1
            print(
                f"[{i}/{len(pdfs)}] {ocr_pages} pages OCR'd in {round(time.perf_counter() - doc_started, 1)}s "
                f"| total pages {written} | {pdf_path.name[:60]}",
                flush=True,
            )
    print(f"DONE {written} pages in {round(time.perf_counter() - started, 1)}s -> {out}", flush=True)


def _cuda_available() -> bool:
    try:
        import torch

        return bool(torch.cuda.is_available())
    except Exception:
        return False


if __name__ == "__main__":
    main()