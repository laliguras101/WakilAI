"""Non-destructive MD & corpus quality audit script for WakilAI.

Inspects `corpus_manifest.json`, `reindex_summary.json`, and optionally a
directory of cleaned markdown files (`--md-dir`). Never mutates any index or
source markdown file. Writes reports to `backend/data/corpus_audit_report.{json,md}`.
"""

from __future__ import annotations

import argparse
import collections
import json
import re
import sys
from pathlib import Path
from typing import Any

BACKEND_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(BACKEND_DIR))

from app.ingestion.text_quality import score_text_quality as text_quality_score  # noqa: E402

_SECTION_HEADER_RE = re.compile(
    r"(?:^|\n)\s*(?:#{1,4}\s*)?(?:Section|Article|दफा|धारा)\s*[0-9०-९]{1,4}",
    re.IGNORECASE,
)


def audit_manifest(data_dir: Path) -> dict[str, Any]:
    manifest_path = data_dir / "corpus_manifest.json"
    if not manifest_path.exists():
        return {"error": f"Missing {manifest_path}"}
    raw = json.loads(manifest_path.read_text(encoding="utf-8"))
    raw_docs = raw.get("documents") if isinstance(raw, dict) else raw
    if isinstance(raw_docs, dict):
        docs = list(raw_docs.values())
    elif isinstance(raw_docs, list):
        docs = raw_docs
    else:
        return {"error": "Unexpected corpus_manifest.json structure"}

    categories: collections.Counter[str] = collections.Counter()
    languages: collections.Counter[str] = collections.Counter()
    titles: collections.Counter[str] = collections.Counter()
    low_chunks: list[dict[str, Any]] = []
    empty_docs: list[str] = []

    for doc in docs:
        if not isinstance(doc, dict):
            continue
        cat = str(doc.get("category") or "OTHER")
        lang = str(doc.get("language") or "UNKNOWN")
        title = str(doc.get("act_name") or doc.get("title") or "").strip()
        chunk_count = int(doc.get("chunks_count") or doc.get("chunk_count") or 0)
        categories[cat] += 1
        languages[lang] += 1
        if title:
            titles[title.lower()] += 1
        if chunk_count == 0:
            empty_docs.append(title or str(doc.get("doc_id") or "?"))
        elif chunk_count <= 2:
            low_chunks.append({"title": title, "chunks": chunk_count, "category": cat})

    duplicates = [{"title": k, "count": v} for k, v in titles.items() if v > 1]
    duplicates.sort(key=lambda x: -x["count"])
    return {
        "total_documents": len(docs),
        "categories": dict(categories.most_common()),
        "languages": dict(languages.most_common()),
        "empty_documents": empty_docs[:50],
        "very_small_documents": low_chunks[:50],
        "duplicate_title_groups": duplicates[:40],
    }


def audit_markdown_dir(md_dir: Path, *, sample_limit: int = 1000) -> dict[str, Any]:
    if not md_dir.exists():
        return {"error": f"Markdown directory not found: {md_dir}"}
    files = sorted(md_dir.rglob("*.md"))[:sample_limit]
    low_quality: list[dict[str, Any]] = []
    missing_sections: list[str] = []
    tiny_files: list[dict[str, Any]] = []
    scores: list[float] = []

    for fp in files:
        try:
            text = fp.read_text(encoding="utf-8", errors="replace")
        except Exception as exc:
            low_quality.append({"file": str(fp.relative_to(md_dir)), "error": str(exc)})
            continue
        char_len = len(text.strip())
        if char_len < 400:
            tiny_files.append({"file": str(fp.relative_to(md_dir)), "chars": char_len})
        q = float(text_quality_score(text[:12000]))
        scores.append(q)
        if q < 0.45:
            low_quality.append(
                {
                    "file": str(fp.relative_to(md_dir)),
                    "quality": round(q, 3),
                    "chars": char_len,
                }
            )
        if char_len >= 1200 and not _SECTION_HEADER_RE.search(text):
            missing_sections.append(str(fp.relative_to(md_dir)))

    low_quality.sort(key=lambda x: float(x.get("quality", 0.0)))
    avg_q = round(sum(scores) / len(scores), 3) if scores else 0.0
    return {
        "scanned_files": len(files),
        "avg_quality_score": avg_q,
        "low_quality_count": len(low_quality),
        "low_quality_files": low_quality[:60],
        "tiny_files_count": len(tiny_files),
        "tiny_files": tiny_files[:40],
        "missing_section_headers_count": len(missing_sections),
        "missing_section_headers": missing_sections[:60],
    }


def _to_markdown(report: dict[str, Any]) -> str:
    lines = ["# WakilAI Corpus & MD Quality Audit", ""]
    man = report.get("manifest") or {}
    if "error" in man:
        lines.append(f"- Manifest: {man['error']}")
    else:
        lines.append(f"- **Total indexed documents**: {man.get('total_documents')}")
        lines.append(f"- **Categories**: `{json.dumps(man.get('categories'), ensure_ascii=False)}`")
        lines.append(f"- **Languages**: `{json.dumps(man.get('languages'), ensure_ascii=False)}`")
        lines.append(f"- **Empty docs**: {len(man.get('empty_documents') or [])}")
        lines.append(f"- **Very small docs (≤2 chunks)**: {len(man.get('very_small_documents') or [])}")
        lines.append(f"- **Duplicate title groups**: {len(man.get('duplicate_title_groups') or [])}")
        if man.get("duplicate_title_groups"):
            lines.append("\n## Top Duplicate Titles")
            for dup in man["duplicate_title_groups"][:15]:
                lines.append(f"- `{dup['title']}` × {dup['count']}")

    md = report.get("markdown") or {}
    if md and "error" not in md:
        lines.extend(
            [
                "",
                "## Markdown Quality Scan",
                f"- **Scanned `.md` files**: {md.get('scanned_files')}",
                f"- **Average quality score**: {md.get('avg_quality_score')}",
                f"- **Low-quality files (<0.45)**: {md.get('low_quality_count')}",
                f"- **Tiny files (<400 chars)**: {md.get('tiny_files_count')}",
                f"- **Missing section headers**: {md.get('missing_section_headers_count')}",
            ]
        )
        if md.get("low_quality_files"):
            lines.append("\n### Lowest-Quality Files to Clean First")
            for item in md["low_quality_files"][:25]:
                lines.append(
                    f"- `{item.get('file')}` — quality `{item.get('quality')}`, chars `{item.get('chars')}`"
                )
    elif md.get("error"):
        lines.append(f"\n- Markdown scan skipped: {md['error']}")

    return "\n".join(lines) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description="Non-destructive WakilAI corpus & MD audit.")
    parser.add_argument("--data-dir", type=Path, default=BACKEND_DIR / "data")
    parser.add_argument("--md-dir", type=Path, default=None)
    args = parser.parse_args()

    md_dir = args.md_dir
    if md_dir is None:
        summary_path = args.data_dir / "reindex_summary.json"
        if summary_path.exists():
            try:
                summary = json.loads(summary_path.read_text(encoding="utf-8"))
                candidate = summary.get("md_root")
                if candidate:
                    md_dir = Path(candidate)
            except Exception:
                pass

    report: dict[str, Any] = {"manifest": audit_manifest(args.data_dir)}
    if md_dir is not None:
        report["markdown"] = audit_markdown_dir(md_dir)

    out_json = args.data_dir / "corpus_audit_report.json"
    out_md = args.data_dir / "corpus_audit_report.md"
    out_json.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    out_md.write_text(_to_markdown(report), encoding="utf-8")
    print(f"WROTE {out_json} and {out_md}")
    print(_to_markdown(report))


if __name__ == "__main__":
    main()
