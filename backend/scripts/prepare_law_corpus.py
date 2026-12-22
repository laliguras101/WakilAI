"""Audit, deterministically clean, and visually convert Nepalese statutory PDFs for WakilAI."""

from __future__ import annotations

import argparse
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor, as_completed
import io
import json
import os
import re
import sys
import tempfile
import threading
import time
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Optional

import pypdf
import pypdfium2 as pdfium
from google import genai
from google.genai import types

_BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(_BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(_BACKEND_DIR))

from app.ingestion.chunker import chunk_document
from app.ingestion.extractors import PreetiConverter, clean_extracted_text, extract_bytes
from app.ingestion.nepal_sources import (
    DEFAULT_LOCAL_CORPUS_DIR,
    infer_act_name_from_path,
    infer_category_from_path_or_name,
)

# Corrupt Devanagari / broken PDF CMap / Preeti artifact patterns observed across legacy Nepal Law Commission PDFs.
_CORRUPT_NEPALI_RE = re.compile(
    r"धमधि|संशोिन|गने\s+(?:ऐन|ननयमािली|ननयमावली|नियमावली)|िुनेछ|नपे\s*ाल|िामी|प्रस्िा|पररच्छेद|व्र्त्ति|सम्भनु|ददएक[ोाी]?|धियम|बिाएको"
    r"|अमधकार|अनिकार|ननयमा[वि]ली|नमनत|प्रारम्ि|गररएको|किधव्य|यवषय|सवधसामान्य|मिकूल|खबरर्दारी|सयकनेछ|प्रस्र्|सैननक|नसनिल|एनिएशन"
    r"|अनसु\s*न्धान|ाे|ाै"
    r"|[^\s\u094D]\s+[\u093E-\u094C\u0902]"
    r"|([\u0905-\u0939])\1{3,}"
    r"|[\u0900-\u097F]\s+M(?:\s+[\u0900-\u097F(\[०-९0-9]|$)"
    r"|[\u0900-\u097F]\s+=\s+[\u0900-\u097F]"
    r"|[\u0900-\u097F]¥(?!य)[\u0900-\u097F]"
)

# Foreign scripts, intra-word ASCII/Latin-1 glued to Devanagari, standalone Latin artifacts, or English filler words injected into Nepali sentences.
_CROSS_SCRIPT_LEAK_RE = re.compile(
    r"[\u0100-\u024F\u0370-\u03FF\u0400-\u04FF\u0530-\u05FF\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF"
    r"\u0980-\u0DFF\u0E00-\u0EFF\u0F00-\u0FFF\u1000-\u137F\u1780-\u17FF\u1E00-\u1EFF"
    r"\u1100-\u11FF\u3040-\u318F\u4E00-\u9FFF\uAC00-\uD7AF\uFB50-\uFDFF\uFE70-\uFEFF]"
    r"|[\u0900-\u0963\u0966-\u097F][A-Za-z\u00C0-\u00FF]{1,12}"
    r"|[A-Za-z\u00C0-\u00FF]{1,12}[\u0900-\u0963\u0966-\u097F]"
    r"|[\u0900-\u097F]\s+(?:and|or|the|of|to|in|for|with|by|from|as|on|at|is|are|be|not)\s+[\u0900-\u097F]"
    r"|[\u0900-\u097F]\s+[A-WYZa-wyz]\s+[\u0900-\u097F]"
)

# LLM refusal, truncation, or placeholder omission chatter that must never enter the corpus.
_LLM_TRUNCATION_RE = re.compile(
    r"(?:\*\(Note:\s*Due to the length"
    r"|Due to the length of the (?:Act|document|Rules?|Ordinance|Regulation)"
    r"|omitted for brevity"
    r"|For brevity in this response"
    r"|\[truncated\]"
    r"|\bThe remaining sections\s+\d+"
    r"|follow the exact same (?:pattern|structure|format)"
    r"|\[HS Codes\b[^\]]*\]"
    r"|\[Schedule\s*\d*\s*details omitted[^\]]*\]"
    r"|\[text continues as per source\]"
    r"|\[Full text as provided in source\]"
    r"|\[बाँकी पाठ ऐन बमोजिम\]"
    r"|I will continue with the (?:next|remaining) sections"
    r"|provides the first few sections as a sample"
    r"|processed the first (?:three|four|few) sections as a sample"
    r"|As an AI\b|I cannot transcribe|unable to transcribe)",
    re.I,
)

# Split structured Markdown on horizontal rules OR missing-separator `## ` structured block boundaries.
_STRUCTURED_BLOCK_SPLIT_RE = re.compile(
    r"\n---+\s*\n|\n(?=##\s+(?:Section\s+cont\b|[^\n]*\(Continued\)|[^\n]+:\s*Continued\b|[^\n]+\n+(?:-\s*@[a-zA-Z0-9_]+\s*:)))",
    re.I,
)
_CONTINUED_META_RE = re.compile(r"^-\s*@section\s*:\s*(?:Continued|cont)\b", re.M | re.I)
_CONTINUED_HEADING_RE = re.compile(
    r"^##\s+(?:Section\s+cont\b|[^\n]*:\s*Continued\s*$|[^\n]*\(Continued\))",
    re.I | re.M,
)
_CHAPTER_HEADER_ONLY_RE = re.compile(
    r"^(?:##\s*)?(?:Part|Chapter|परिच्छेद|भाग)\b",
    re.I,
)

_PRIORITY_DIRS = (
    "Constitution",
    "Codes",
    "Acts",
    "Ordinances",
    "Formation_Orders",
    "Rules_and_Regulations",
    "Rules",
    "Guidelines",
    "Policies",
)

_GEMINI_SYSTEM_PROMPT = """You are an expert Nepalese statutory document converter for WakilAI Legal RAG.
Read the attached rendered PDF page images visually and transcribe EVERY statutory provision verbatim into WakilAI structured Markdown.

STRICT ACCURACY & SCHEMA RULES:
1. Output ONLY raw Markdown blocks matching the schema below. No intro/outro chatter, notes, summaries, or code fences (```).
2. Emit ONE SEPARATE block (separated by a line containing only `---`) for EACH Preamble and EACH numbered Section, Article, Rule, or Schedule. NEVER merge multiple numbered sections (e.g., 7, 8, 9...) into a single block, and NEVER omit `---` between blocks.
3. Transcribe ALL statutory text verbatim in clean UTF-8 Devanagari (`U+0900..U+097F`) or clean English.
   - PAGE 1 HEADER MANDATE: On page 1, ALWAYS transcribe the full top-of-page header block BEFORE `प्रस्तावना`/`Preamble` inside the `Preamble` block — including the Act/Rule title, Act number (`... सालको ऐन नं. ...`), Royal Seal / Authentication & Nepal Gazette publication dates (`लालमोहर र प्रकाशन मिति`, `प्रमाणीकरण र प्रकाशन मिति`), and EVERY listed amending Act (`संशोधन गर्ने ऐन` with BS dates). NEVER skip straight to `प्रस्तावना` text!
   - FULL COVERAGE MANDATE: Transcribe EVERY sub-section `(1)`, `(2)`, `(क)`, `(ख)`, proviso (`तर`), explanation (`स्पष्टीकरण`), and EVERY Schedule (`अनुसूची` / `Schedule`) table, province, district, row, and item verbatim across ALL pages in the batch (e.g., all Provinces 1–7 in Constitution Schedule-4, all tariff/fee rows). NEVER truncate, summarize, or emit `[omitted]` / `*(Note: Due to the length...)`.
4. CRITICAL SCRIPT INTEGRITY: NEVER output Cyrillic (`а`, `л`), Greek (`ι`, `δ`, `β`), Arabic (`پ`, `ا`), Hebrew (`ט`), Armenian (`ե`, `լ`), Thai (`ต`, `า`), Tibetan (`ྈ`), Korean Hangul (`리`, `의`), Gujarati/Gurmukhi/Indic (`સ`, `ਾ`), Japanese Kana (`ゅ`), Latin Extended (`ọ`), English filler words (`and`, `or`, `the`) inside Nepali sentences (use `र`, `वा`), or mixed Latin letters inside Nepali words (never `चलाun`, `नлаग्ने`, `आपूm` — write pure Devanagari `आफू`/`आफूसँग`). Every Nepali word MUST be pure Unicode Devanagari.
5. Preserve EVERY Bikram Sambat date (e.g., २०६७।१०।६, २०२६।५।१९), Act number (e.g., २०२६ सालको ऐन नं. १७), and section/article number accurately. Cross-check digits/dates against the supplied PDF reference text, while reading Devanagari spelling visually from the page images.
6. Omit watermarks (`www.lawcommission.gov.np`, diagonal `नेपाल कानून आयोग`), bare page numbers, and leading Wingdings/Symbol amendment-footnote dingbats (, , , ) before clause markers — never transcribe dingbats as Greek/Coptic/foreign symbols (e.g., never `ϡ`, `Δ`, `Ψ`).
7. Include ONLY the language(s) actually printed in the images. Do NOT invent translations or `{TODO: ...}`.
8. If a section or Schedule starts mid-sentence/mid-table at the top of page 1 of this image batch (continuation from the prior page), open that fragment with `## Section cont: Continued` and `- @section: Continued` so nothing is lost.

BLOCK SCHEMA (every block MUST include `- @section:` and body text):
## Section <number or Preamble>: <short title>

- @act: <Official Act/Rule/Order Name in English>
- @act_ne: <Official Act/Rule/Order Name in Devanagari Nepali>
- @section: <e.g., Preamble or Section 1 or Article 1 or Rule 1>
- @section_ne: <e.g., प्रस्तावना or दफा १ or धारा १ or नियम १>
- @title: <Section title in English if present or short English gloss>
- @title_ne: <Section title in Devanagari Nepali>
- @part: <Chapter/Part name if visible, else General>
- @source_language: <ne | en | bilingual>

<Verbatim full statutory text of this single section/article/rule>

---"""


@dataclass(slots=True)
class TriageItem:
    rel_path: str
    bucket: str  # clean_structured | minor_glitch | unstructured_clean | corrupt_md | missing_pdf
    pdf_path: Optional[Path]
    md_path: Optional[Path]
    page_count: int = 0


def _atomic_write_text(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        mode="w",
        encoding="utf-8",
        dir=str(path.parent),
        prefix=f".{path.stem}_",
        suffix=".tmp",
        delete=False,
    ) as tmp:
        tmp.write(text)
        tmp_path = Path(tmp.name)
    os.replace(tmp_path, path)


def normalize_devanagari_text(text: str) -> str:
    """Fix decomposed Devanagari vowel pairs (`ाे` -> `ो`, `ाै` -> `ौ`), repair Preeti `¥य` -> `र्‍य`, and strip PUA glyphs."""
    cleaned = re.sub(r"[\uf000-\uf0ff]", "", text)
    cleaned = cleaned.replace("¥य", "\u0930\u094D\u200D\u092F")
    return cleaned.replace("\u093E\u0947", "\u094B").replace("\u093E\u0948", "\u094C")


def _has_foreign_script_char(line: str) -> bool:
    """Return True if `line` contains any non-ASCII letter or non-spacing mark outside Devanagari and Latin-1."""
    for ch in line:
        cp = ord(ch)
        if cp < 128 or (0x0900 <= cp <= 0x097F):
            continue
        if 0x00C0 <= cp <= 0x00FF and ch not in {"×", "÷"}:
            continue
        cat = unicodedata.category(ch)
        if cat.startswith("L") or cat == "Mn":
            return True
    return False


def find_script_leaks(text: str) -> list[str]:
    """Return any lines containing cross-script homoglyphs, foreign letters/marks, or Latin glued to Devanagari."""
    leaks: list[str] = []
    for ln in text.splitlines():
        if _CROSS_SCRIPT_LEAK_RE.search(ln) or _has_foreign_script_char(ln):
            leaks.append(ln.strip()[:160])
    return leaks


def is_corrupt_nepali_text(text: str) -> bool:
    """Return True if text contains Preeti ASCII artifacts, broken CMap Devanagari, or cross-script leaks."""
    if PreetiConverter.is_preeti_text(text[:8000]):
        return True
    if _CORRUPT_NEPALI_RE.search(text):
        return True
    return bool(find_script_leaks(text))


def _split_structured_blocks(text: str) -> list[str]:
    """Split structured statutory Markdown into block strings on `---` or missing-separator `## ` headers.

    Separator lines are first normalized to a trailing-newline form: a slice output often ends with
    a bare `---` (no final newline), which the split regex would miss and leave glued to the end of
    the last block — then a stitched `Continued` block ends up after a `---` inside one block.
    """
    normalized = text.replace("\r\n", "\n").replace("\r", "\n")
    normalized = re.sub(r"(?m)^[ \t]*---+[ \t]*$", "\n---\n", normalized)
    return [b.strip() for b in _STRUCTURED_BLOCK_SPLIT_RE.split(normalized) if b.strip()]


def _extract_block_parts(block: str) -> tuple[str, dict[str, str], str]:
    """Return `(heading_line, metadata_dict, body_text)` for a structured Markdown block."""
    lines = block.splitlines()
    heading = ""
    meta: dict[str, str] = {}
    body_lines: list[str] = []
    for idx, ln in enumerate(lines):
        s = ln.strip()
        if idx == 0 and s.startswith("## "):
            heading = s
            continue
        m_meta = re.match(r"^-\s*@([a-zA-Z0-9_]+)\s*:\s*(.*)$", s)
        if m_meta:
            meta[m_meta.group(1).lower()] = m_meta.group(2).strip()
            continue
        if re.match(r"^\*\*(?:English Text|Nepali Text(?:\s*\(Primary\))?|(?:English|Nepali) Translation[^*]*):\*\*$", s, re.I):
            continue
        body_lines.append(ln)
    return heading, meta, "\n".join(body_lines).strip()


def _clean_existing_structured_md(raw_text: str, stem: str) -> str:
    """Fix converter metadata glitches (`@act: np`, `{TODO: ...}`, watermarks, missing `---`) without altering wording."""
    cleaned = raw_text.replace("\r\n", "\n").replace("\r", "\n")
    cleaned = re.sub(r"(?m)^#\s+np\s*\n\s*\d+\s*\n+", "# ", cleaned)
    cleaned = re.sub(
        r"(?m)^(- @(?:act|act_ne):\s*)np\s*\n\s*\d+\s*\n+\s*([^\n]+)",
        r"\1\2",
        cleaned,
    )
    cleaned = re.sub(r"<!--.*?-->\s*", "", cleaned, flags=re.DOTALL)
    cleaned = re.sub(
        r"\*\*English Translation:\*\*\s*\n+\s*\{TODO:\s*Add English translation\}\s*",
        "",
        cleaned,
        flags=re.IGNORECASE,
    )
    cleaned = re.sub(
        r"\*\*Nepali Translation[^*]*:\*\*\s*\n+\s*\{TODO:\s*Add Nepali translation\}\s*",
        "",
        cleaned,
        flags=re.IGNORECASE,
    )
    cleaned = re.sub(r"\{TODO:\s*Add [^}]+\}\s*", "", cleaned, flags=re.IGNORECASE)

    out_lines: list[str] = []
    for line in cleaned.splitlines():
        s = line.strip()
        if s.lower() in {"www.lawcommission.gov.np", "http://www.lawcommission.gov.np"}:
            continue
        if "www.lawcommission.gov.np" in s.lower() and not s.startswith("- @"):
            line = re.sub(r"\s*https?://www\.lawcommission\.gov\.np\s*|\s*www\.lawcommission\.gov\.np\s*", " ", line, flags=re.I).strip()
            if not line:
                continue
        out_lines.append(line.rstrip())
    res = normalize_devanagari_text("\n".join(out_lines))
    res = re.sub(r"\n{3,}", "\n\n", res).strip()
    if "- @section:" in res:
        blocks = _split_structured_blocks(res)
        res = "\n\n---\n\n".join(blocks)
    elif "- @act:" in res:
        res = res.replace("- @act:", f"- @section: {stem}\n- @act:", 1)
    return res.strip() + "\n"


def _structure_constitution_en(raw_text: str) -> str:
    """Convert raw `Constitution-of-Nepal.md` into clean Article-level WakilAI Markdown blocks."""
    cleaned = clean_extracted_text(normalize_devanagari_text(raw_text), is_markdown=False)
    lines = cleaned.splitlines()
    blocks: list[str] = []
    current_part = "Preliminary"
    preamble_lines: list[str] = []
    in_preamble = False
    in_schedules = False
    current_art_num: Optional[str] = None
    current_art_title: Optional[str] = None
    current_art_lines: list[str] = []

    def flush_article() -> None:
        if current_art_num is not None and current_art_lines:
            body = "\n".join(current_art_lines).strip()
            title = current_art_title or f"Article {current_art_num}"
            is_sched = current_art_num.lower().startswith("schedule")
            heading = f"## {current_art_num}" if is_sched else f"## Article {current_art_num}: {title}"
            sec_val = current_art_num if is_sched else f"Article {current_art_num}"
            sec_ne_val = f"अनुसूची-{current_art_num.split('-')[-1]}" if is_sched else f"धारा {current_art_num}"
            blocks.append(
                f"{heading}\n\n"
                "- @act: Constitution of Nepal 2072 (2015)\n"
                "- @act_ne: नेपालको संविधान, २०७२\n"
                f"- @section: {sec_val}\n"
                f"- @section_ne: {sec_ne_val}\n"
                f"- @title: {title}\n"
                f"- @part: {current_part}\n"
                "- @source_language: en\n\n"
                f"{body}\n"
            )

    def flush_preamble() -> None:
        nonlocal in_preamble, preamble_lines
        if in_preamble and preamble_lines:
            blocks.append(
                "## Preamble: Constitution of Nepal\n\n"
                "- @act: Constitution of Nepal 2072 (2015)\n"
                "- @act_ne: नेपालको संविधान, २०७२\n"
                "- @section: Preamble\n"
                "- @section_ne: प्रस्तावना\n"
                "- @title: Preamble\n"
                "- @part: Preamble\n"
                "- @source_language: en\n\n"
                + "\n".join(preamble_lines).strip()
                + "\n"
            )
        in_preamble = False
        preamble_lines = []

    art_re = re.compile(r"^\*\*([1-9][0-9]{0,2})\.\s+([A-Z].+)$")
    part_re = re.compile(r"^(?:##\s*)?(Part[-\s]*[0-9]+.*)$", re.IGNORECASE)
    sched_re = re.compile(r"^(?:##\s*)?(Schedule[-\s]*[0-9]+)$", re.IGNORECASE)

    i = 0
    while i < len(lines):
        line = lines[i].strip()
        i += 1
        if not line or re.fullmatch(r"\d{1,3}", line):
            continue
        if line.lower().startswith("preamble"):
            in_preamble = True
            preamble_lines.append(line)
            continue
        pm = part_re.match(line)
        if pm and len(line) < 90 and not line.endswith("."):
            flush_preamble()
            flush_article()
            current_art_num = None
            current_art_lines = []
            next_nonempty = lines[i].strip() if i < len(lines) else ""
            if next_nonempty and not art_re.match(next_nonempty) and len(next_nonempty) < 90:
                current_part = f"{pm.group(1).lstrip('# ').strip()}: {next_nonempty}"
                i += 1
            else:
                current_part = pm.group(1).lstrip("# ").strip()
            continue
        sm = sched_re.match(line)
        if sm and (current_art_num is not None or in_schedules):
            flush_article()
            in_schedules = True
            current_part = "Schedules"
            current_art_num = sm.group(1).strip()
            current_art_title = current_art_num
            current_art_lines = [line.lstrip("# ").strip()]
            continue

        am = (
            art_re.match(line)
            if (not in_preamble and not in_schedules and not re.search(r"Amendment\),\s*\d{4}", line, re.I))
            else None
        )
        if am:
            flush_preamble()
            flush_article()
            current_art_num = am.group(1).strip()
            raw_rest = am.group(2).rstrip("*").strip()
            colon_idx = raw_rest.find(":")
            paren_idx = raw_rest.find("(1)")
            if colon_idx != -1 and (paren_idx == -1 or colon_idx < paren_idx):
                current_art_title = raw_rest[:colon_idx].strip()
                body_rest = raw_rest[colon_idx + 1 :].strip()
                current_art_lines = [f"{current_art_num}. {current_art_title}: {body_rest}".strip()]
            elif paren_idx != -1:
                current_art_title = raw_rest[:paren_idx].strip()
                body_rest = raw_rest[paren_idx:].strip()
                current_art_lines = [f"{current_art_num}. {current_art_title}: {body_rest}".strip()]
            else:
                # Handle bolded Article titles wrapped before `:` onto the following line (e.g. Articles 96, 129, 242/245).
                next_l = lines[i].strip().rstrip("*") if i < len(lines) else ""
                c_next = next_l.find(":")
                p_next = next_l.find("(1)")
                if (
                    next_l
                    and c_next != -1
                    and (p_next == -1 or c_next < p_next)
                    and not art_re.match(lines[i].strip())
                    and not part_re.match(next_l)
                    and not sched_re.match(next_l)
                ):
                    cont_title = next_l[:c_next].strip()
                    body_rest = next_l[c_next + 1 :].strip()
                    current_art_title = f"{raw_rest} {cont_title}".strip()
                    current_art_lines = [f"{current_art_num}. {current_art_title}: {body_rest}".strip()]
                    i += 1
                else:
                    current_art_title = raw_rest
                    current_art_lines = [f"{current_art_num}. {raw_rest}".strip()]
            continue

        clean_line = line.replace("## ", "") if line.startswith("## Schedule-") else line
        clean_line = clean_line.rstrip("*") if clean_line.endswith("**") and not clean_line.startswith("**") else clean_line
        if in_preamble:
            preamble_lines.append(clean_line)
        elif current_art_num is not None:
            current_art_lines.append(clean_line)

    flush_preamble()
    flush_article()
    return "\n---\n\n".join(blocks).strip() + "\n"


def _body_similarity(a: str, b: str) -> float:
    """Quick similarity of two normalized block bodies (first 800 chars suffice to detect repeats)."""
    import difflib

    a, b = a[:800], b[:800]
    if a == b:
        return 1.0
    if not a or not b:
        return 0.0
    sm = difflib.SequenceMatcher(None, a, b, autojunk=False)
    if sm.real_quick_ratio() < 0.92 or sm.quick_ratio() < 0.92:
        return 0.0
    return sm.ratio()


def validate_markdown(md_text: str, rel_path: str, *, page_count: Optional[int] = None) -> tuple[bool, int, str]:
    """Verify generated/cleaned Markdown parses cleanly into WakilAI chunks without corruption, truncation, or script leaks."""
    if not md_text or len(md_text.strip()) < 150:
        return False, 0, "too_short"
    if PreetiConverter.is_preeti_text(md_text[:8000]):
        return False, 0, "preeti_text"
    if _CORRUPT_NEPALI_RE.search(md_text):
        return False, 0, "corrupt_nepali_text"
    leaks = find_script_leaks(md_text)
    if leaks:
        return False, 0, f"script_leak:{leaks[0][:80]}"
    m_trunc = _LLM_TRUNCATION_RE.search(md_text)
    if m_trunc:
        return False, 0, f"llm_truncation:{m_trunc.group(0)[:60]}"
    if _CONTINUED_META_RE.search(md_text) or _CONTINUED_HEADING_RE.search(md_text):
        return False, 0, "unmerged_continued_block"

    body_chars = 0
    if "- @section:" in md_text:
        blocks = _split_structured_blocks(md_text)
        seen_body_keys: set[tuple[str, str]] = set()
        dup_head_sec_count = 0
        # (heading, section) -> normalized bodies already seen for that pair. Repeating the same heading with
        # DIFFERENT body text is legitimate for multi-page schedules/tables (each page gets its own
        # `## Section: Schedule` block with the next table rows), so only near-identical bodies count as a dup.
        # Cross-slice overlaps are already removed in _merge_converted_slices; what remains here with the
        # same heading/section and nearly identical (but not equal) wording is a genuine reprint in the PDF
        # (e.g. an amended version of the same section printed again, Bretton Woods Act), so only
        # effectively-identical repeats (>=0.995) are counted.
        seen_head_sec: dict[tuple[str, str], list[str]] = {}
        for blk in blocks:
            head, meta, body_txt = _extract_block_parts(blk)
            sec_val = meta.get("section", "")
            if not body_txt:
                is_chap = _CHAPTER_HEADER_ONLY_RE.match(head) or _CHAPTER_HEADER_ONLY_RE.match(sec_val)
                if not is_chap:
                    return False, 0, f"empty_section:{(head or sec_val)[:60]}"
                continue
            body_chars += len(body_txt)
            norm_body = re.sub(r"\s+", " ", body_txt)
            if len(norm_body) >= 60 and head:
                b_key = (head.lower(), norm_body)
                if b_key in seen_body_keys:
                    return False, 0, f"duplicate_block:{head[:60]}"
                seen_body_keys.add(b_key)
            if head and sec_val and len(norm_body) >= 60:
                hs_key = (head.lower(), sec_val.lower())
                prev_bodies = seen_head_sec.setdefault(hs_key, [])
                if any(_body_similarity(norm_body, pb) >= 0.995 for pb in prev_bodies):
                    dup_head_sec_count += 1
                    if dup_head_sec_count >= 3:
                        return False, 0, f"duplicate_blocks:{dup_head_sec_count}"
                elif len(prev_bodies) < 64:
                    prev_bodies.append(norm_body)
    else:
        body_chars = len(md_text.strip())

    if page_count is not None and page_count >= 5 and (body_chars / page_count) < 220:
        return False, 0, f"low_density:{body_chars}/{page_count}p"

    try:
        fp = Path(rel_path)
        doc = extract_bytes(md_text.encode("utf-8"), fp.name)
        chunks = chunk_document(
            doc,
            doc_id=f"val-{fp.stem[:20]}",
            act_name=infer_act_name_from_path(fp),
            category=infer_category_from_path_or_name(fp),
        )
        if not chunks:
            return False, 0, "zero_chunks"
        return True, len(chunks), "ok"
    except Exception as exc:
        return False, 0, f"chunk_err:{exc}"


def triage_corpus(data_root: Path) -> list[TriageItem]:
    """Classify all existing MDs and PDFs under `data_root`."""
    md_root = data_root / "law_commission_md"
    pdf_root = data_root / "law_commission_pdfs"

    pdf_by_key: dict[tuple[str, str], Path] = {}
    pdf_by_stem: dict[str, Path] = {}
    for p in sorted(pdf_root.rglob("*.pdf")):
        pdf_by_key[(p.parent.name.lower(), p.stem)] = p
        pdf_by_stem.setdefault(p.stem, p)

    items: list[TriageItem] = []
    seen_stems: set[str] = set()

    for md in sorted(md_root.rglob("*.md")):
        rel = str(md.relative_to(md_root))
        seen_stems.add(md.stem)
        txt = md.read_text(encoding="utf-8", errors="replace")
        pdf = pdf_by_key.get((md.parent.name.lower(), md.stem)) or pdf_by_stem.get(md.stem)
        has_meta = "- @section:" in txt
        has_np_glitch = bool(re.search(r"@act:\s*np\b", txt))
        if is_corrupt_nepali_text(txt):
            bucket = "corrupt_md"
        elif has_meta and has_np_glitch:
            bucket = "minor_glitch"
        elif has_meta:
            bucket = "clean_structured"
        else:
            bucket = "unstructured_clean"
        items.append(TriageItem(rel_path=rel, bucket=bucket, pdf_path=pdf, md_path=md))

    for pdf in sorted(pdf_root.rglob("*.pdf")):
        if pdf.stem in seen_stems:
            continue
        rel = str(pdf.relative_to(pdf_root).with_suffix(".md"))
        items.append(TriageItem(rel_path=rel, bucket="missing_pdf", pdf_path=pdf, md_path=None))

    def sort_key(it: TriageItem) -> tuple[int, int, str]:
        top = Path(it.rel_path).parts[0] if Path(it.rel_path).parts else ""
        prio = _PRIORITY_DIRS.index(top) if top in _PRIORITY_DIRS else 99
        bucket_prio = {"corrupt_md": 0, "missing_pdf": 1}.get(it.bucket, 2)
        return (bucket_prio, prio, it.rel_path)

    items.sort(key=sort_key)
    return items


def run_stage_clean(data_root: Path, out_root: Path) -> dict[str, Any]:
    """Safely normalize clean MDs into `out_root` and emit `corpus_triage_manifest.json`."""
    items = triage_corpus(data_root)
    summary: dict[str, Any] = {
        "total_items": len(items),
        "buckets": {},
        "staged_clean": [],
        "staged_failed": [],
        "needs_ocr": [],
    }

    for it in items:
        summary["buckets"][it.bucket] = summary["buckets"].get(it.bucket, 0) + 1
        out_path = out_root / it.rel_path

        if it.bucket in {"clean_structured", "minor_glitch", "unstructured_clean"} and it.md_path:
            raw = it.md_path.read_text(encoding="utf-8", errors="replace")
            if it.bucket == "unstructured_clean" and "constitution-of-nepal" in it.md_path.name.lower():
                fixed = _structure_constitution_en(raw)
            else:
                fixed = _clean_existing_structured_md(raw, it.md_path.stem)
            ok, chunk_cnt, msg = validate_markdown(fixed, it.rel_path)
            if ok:
                _atomic_write_text(out_path, fixed)
                summary["staged_clean"].append({"rel_path": it.rel_path, "chunks": chunk_cnt, "bucket": it.bucket})
            else:
                summary["staged_failed"].append({"rel_path": it.rel_path, "reason": msg})
                summary["needs_ocr"].append({"rel_path": it.rel_path, "bucket": "validation_failed", "pdf": str(it.pdf_path or "")})
        else:
            summary["needs_ocr"].append({"rel_path": it.rel_path, "bucket": it.bucket, "pdf": str(it.pdf_path or "")})

    manifest_path = data_root / "corpus_triage_manifest.json"
    _atomic_write_text(manifest_path, json.dumps(summary, indent=2, ensure_ascii=False))
    return summary


def _load_gemini_keys(cli_key: Optional[str], keys_file: Optional[Path]) -> list[str]:
    """Load one or more Gemini API keys without hardcoding or logging secrets."""
    keys: list[str] = []
    if cli_key:
        keys.append(cli_key.strip())
    if keys_file and keys_file.is_file():
        for ln in keys_file.read_text(encoding="utf-8").splitlines():
            k = ln.strip().strip('"').strip("'")
            if k:
                keys.append(k)
    if os.environ.get("GEMINI_API_KEY"):
        keys.append(os.environ["GEMINI_API_KEY"].strip())
    for env_candidate in (
        Path(r"C:\Users\bhugo\antigravity\Wakil\.env"),
        _BACKEND_DIR / ".env",
        _BACKEND_DIR.parent / ".env",
    ):
        if env_candidate.is_file():
            m = re.search(r"^GEMINI_API_KEY=(.+)$", env_candidate.read_text(encoding="utf-8"), re.M)
            if m and m.group(1).strip():
                keys.append(m.group(1).strip().strip('"').strip("'"))
    unique = list(dict.fromkeys(k for k in keys if k))
    if not unique:
        raise RuntimeError("No GEMINI_API_KEY found. Pass --api-key, --keys-file, or set GEMINI_API_KEY in .env.")
    return unique


def probe_gemini_keys(keys: list[str], model: str) -> list[str]:
    """Return only the keys that can currently generate with `model` (drops quota-0 / invalid keys).

    Never logs key material: keys are reported by 1-based position only.
    """
    usable: list[str] = []
    opts = types.HttpOptions(timeout=25000, retry_options=types.HttpRetryOptions(attempts=1))
    for idx, k in enumerate(keys, start=1):
        try:
            client = genai.Client(api_key=k, http_options=opts)
            client.models.generate_content(model=model, contents="Reply with OK only.")
            usable.append(k)
            print(f"  [probe] key#{idx}: OK", flush=True)
        except Exception as exc:  # noqa: BLE001 - probing must never abort the run
            msg = str(exc)
            if (
                "quota_limit_value': '0'" in msg
                or '"quota_limit_value": "0"' in msg
                or "API_KEY_INVALID" in msg
                or "401 UNAUTHENTICATED" in msg
                or "403 PERMISSION_DENIED" in msg
            ):
                print(f"  [probe] key#{idx}: blocked (quota limit 0 / invalid) - dropped", flush=True)
            else:
                # Transient error (503/timeout/429 window): keep the key; the pool handles backoff.
                usable.append(k)
                print(f"  [probe] key#{idx}: transient probe error ({type(exc).__name__}) - kept", flush=True)
    return usable


class _KeyPool:
    """Thread-safe Gemini key pool with per-(key, model) RPM spacing, LRU health scheduling, and backoff."""

    def __init__(self, keys: list[str], min_interval: float = 8.0) -> None:
        self._lock = threading.Lock()
        self._keys = list(keys)
        self._min_interval = min_interval
        self._cooldown_until: dict[tuple[str, str], float] = {}
        self._model_backoff_until: dict[str, float] = {}
        self._last_used: dict[tuple[str, str], float] = {}
        self._consec_429: dict[tuple[str, str], int] = {}
        self._consec_err: dict[tuple[str, str], int] = {}
        self._dead_keys: set[str] = set()
        self._dead_pairs: set[tuple[str, str]] = set()
        # HTTP read timeout must exceed the per-model wall-clock budget (thinking Flash models can take >60s per slice).
        self._clients: dict[str, genai.Client] = {
            k: genai.Client(
                api_key=k,
                http_options=types.HttpOptions(timeout=170000, retry_options=types.HttpRetryOptions(attempts=1)),
            )
            for k in keys
        }
        self._slow_clients: dict[str, genai.Client] = {
            k: genai.Client(
                api_key=k,
                http_options=types.HttpOptions(timeout=170000, retry_options=types.HttpRetryOptions(attempts=1)),
            )
            for k in keys
        }

    def is_ready_now(self, model: str) -> bool:
        with self._lock:
            now = time.monotonic()
            if self._model_backoff_until.get(model, 0.0) > now:
                return False
            return any(
                k not in self._dead_keys
                and (k, model) not in self._dead_pairs
                and self._cooldown_until.get((k, model), 0.0) <= now
                for k in self._keys
            )

    def wait_until_any_ready(self, models: list[str]) -> bool:
        """Sleep until at least one model has a ready key, or return False if all pairs are dead."""
        with self._lock:
            now = time.monotonic()
            waits: list[float] = []
            for model in models:
                alive = [k for k in self._keys if k not in self._dead_keys and (k, model) not in self._dead_pairs]
                if not alive:
                    continue
                soonest_k = min(self._cooldown_until.get((k, model), now) for k in alive)
                m_wait = self._model_backoff_until.get(model, now)
                waits.append(max(0.5, max(soonest_k, m_wait) - now))
            if not waits:
                return False
            sleep_s = min(30.0, min(waits))
        time.sleep(sleep_s)
        return True

    def acquire(self, model: str) -> tuple[str, genai.Client]:
        pool = self._slow_clients if "gemma" in model.lower() else self._clients
        while True:
            with self._lock:
                now = time.monotonic()
                alive = [k for k in self._keys if k not in self._dead_keys and (k, model) not in self._dead_pairs]
                if not alive:
                    raise RuntimeError(f"All Gemini keys exhausted/disabled for model {model}.")
                model_wait = self._model_backoff_until.get(model, 0.0) - now
                ready = [k for k in alive if self._cooldown_until.get((k, model), 0.0) <= now]
                if ready and model_wait <= 0:
                    # Prefer healthy keys first, then least recently used so 504/429-prone pairs stay back
                    best_k = min(
                        ready,
                        key=lambda k: (self._consec_err.get((k, model), 0), self._last_used.get((k, model), 0.0)),
                    )
                    pair = (best_k, model)
                    self._last_used[pair] = now
                    self._cooldown_until[pair] = now + self._min_interval
                    return best_k, pool[best_k]
                soonest = min(self._cooldown_until.get((k, model), now + 2.0) for k in alive)
                wait_s = max(0.3, min(15.0, max(soonest - now, model_wait)))
            time.sleep(wait_s)

    def mark_success(self, key: str, model: str) -> None:
        with self._lock:
            pair = (key, model)
            self._consec_429[pair] = 0
            self._consec_err[pair] = 0

    def mark_rate_limited(self, key: str, model: str, seconds: float = 25.0, *, is_429: bool = False) -> None:
        with self._lock:
            now = time.monotonic()
            pair = (key, model)
            err_hits = self._consec_err.get(pair, 0) + 1
            self._consec_err[pair] = err_hits
            if is_429:
                hits = self._consec_429.get(pair, 0) + 1
                self._consec_429[pair] = hits
                # Per-(key, model) cooldown only: the free-tier RPM limit is enforced per project/model,
                # so one key hitting 429 must not stall the other keys on the same model.
                seconds = min(90.0, seconds * hits)
            else:
                seconds = min(90.0, seconds * err_hits)
                if err_hits >= 2:
                    self._model_backoff_until[model] = max(
                        self._model_backoff_until.get(model, 0.0),
                        now + min(30.0, 10.0 * (err_hits - 1)),
                    )
            self._cooldown_until[pair] = max(self._cooldown_until.get(pair, 0.0), now + seconds)

    def key_label(self, key: str) -> str:
        try:
            return f"key#{self._keys.index(key) + 1}"
        except ValueError:
            return "key#?"

    def mark_dead(self, key: str, model: Optional[str] = None, reason: str = "") -> None:
        with self._lock:
            if model is None:
                self._dead_keys.add(key)
            else:
                self._dead_pairs.add((key, model))
        # Never log key material: keys are identified by 1-based position only.
        print(f"  [dead] {self.key_label(key)} model={model or '*'} reason={reason[:140]!r}", flush=True)

    def active_count(self) -> int:
        with self._lock:
            return len([k for k in self._keys if k not in self._dead_keys])


def _extract_slice_hint(pdf_path: Path, start_idx: int, end_idx: int, pages: Optional[list[int]] = None) -> str:
    """Extract raw/Preeti-converted PDF text for `[start_idx, end_idx)` strictly as numeral/section anchor.

    `pages` restricts the hint to specific 1-based page numbers (the pages actually attached as images).
    """
    try:
        reader = pypdf.PdfReader(str(pdf_path))
        wanted = set(pages) if pages is not None else None
        snippets: list[str] = []
        for idx in range(start_idx, end_idx):
            if wanted is not None and (idx + 1) not in wanted:
                continue
            txt = reader.pages[idx].extract_text() or ""
            if PreetiConverter.is_preeti_text(txt):
                txt = PreetiConverter.convert(txt)
            txt = clean_extracted_text(txt)
            if txt:
                snippets.append(f"[Page {idx + 1}]\n{txt[:2500]}")
        return "\n".join(snippets)[:8000]
    except Exception:
        return ""


# A page carrying only the site URL / page number has (almost) no ink outside the header/footer band.
# Measured on corpus pages: blank pages ≈ 0.04%, real text pages ≥ 3.5%. Sending an empty page to an
# LLM makes it invent a section (observed: blank last page -> made-up "Section 23: Miscellaneous").
_BLANK_INK_THRESHOLD = 0.004


def _render_ink_fraction(jpeg_bytes: bytes) -> float:
    try:
        from PIL import Image

        with Image.open(io.BytesIO(jpeg_bytes)) as im:
            gray = im.convert("L")
            w, h = gray.size
            body = gray.crop((0, int(h * 0.08), w, int(h * 0.92)))
            hist = body.histogram()
            total = sum(hist)
            return (sum(hist[:170]) / total) if total else 0.0
    except Exception:
        return 1.0


def _render_slice_images(
    pdf_doc: pdfium.PdfDocument, start_idx: int, end_idx: int, scale: float = 2.0
) -> tuple[list[bytes], list[int]]:
    """Render `[start_idx, end_idx)` PDF pages as crisp JPEGs (~120 KB/page) so corrupt CMaps never pollute Gemini.

    Pages with no visible content (header/footer only) are omitted; returns `(images, attached_1based_pages)`.
    """
    imgs: list[bytes] = []
    attached: list[int] = []
    for idx in range(start_idx, end_idx):
        pil_img = pdf_doc[idx].render(scale=scale).to_pil().convert("RGB")
        buf = io.BytesIO()
        pil_img.save(buf, format="JPEG", quality=88, optimize=True)
        data = buf.getvalue()
        if _render_ink_fraction(data) < _BLANK_INK_THRESHOLD:
            continue
        imgs.append(data)
        attached.append(idx + 1)
    return imgs, attached


def _strip_code_fences(text: str) -> str:
    s = text.strip()
    if s.startswith("```"):
        s = re.sub(r"^```[a-zA-Z0-9_-]*\n?", "", s)
        s = re.sub(r"\n?```$", "", s)
    return s.strip()


def _is_slice_acceptable(text: str) -> bool:
    """Return True if a converted slice is non-empty, uncorrupted, has no truncation chatter, and no empty sections."""
    if len(text.strip()) <= 20 or is_corrupt_nepali_text(text) or _LLM_TRUNCATION_RE.search(text):
        return False
    for blk in _split_structured_blocks(text):
        head, meta, body_txt = _extract_block_parts(blk)
        if (head or meta.get("section")) and not body_txt:
            sec_val = meta.get("section", "")
            if not (_CHAPTER_HEADER_ONLY_RE.match(head) or _CHAPTER_HEADER_ONLY_RE.match(sec_val)):
                return False
    return True


_DEV_DIGITS = "०१२३४५६७८९"
# A block whose `@section` metadata says it is a continuation ("Section 4 (Continued)", "108(2) cont.") rather
# than naming a section of its own.
_CONTINUED_LABEL_RE = re.compile(r"continued|\bcont\.?\b|निरन्तरता", re.I)
# Line at the start of a body paragraph that is really a NEW section heading: `४३. शीर्षक: body` / `52. Title: body`.
_EMBEDDED_SECTION_RE = re.compile(r"^\s*([0-9०-९]{1,3})\s*[\.।]\s+(\S.*)$")
# Non-section blocks (schedules, annexes, notes, preambles). Their bodies are forms/tables whose numbered
# items (`८. संकलन कार्य शुरु हुने मिति: –`) look like embedded sections; never split those out.
_NON_SECTION_LABEL_RE = re.compile(
    r"^(?:schedule|annex(?:ure)?|appendix|note|preamble|अनुसूची|संलग्न|दृष्टव्य|प्रस्तावना|अनुबन्ध)", re.I
)
# Some models transcribe the Law Commission's amendment marker (a circled symbol printed in the margin /
# before a substituted section) as LaTeX noise at the start of a heading line, e.g.
# `$\text{\textcircled{\textsf{M}}}$ ८. प्रहरी उपर नियन्त्रण : ...`. Strip such prefixes before matching.
_LEAD_LATEX_NOISE_RE = re.compile(r"^(?:\s*\$[^$\n]{1,160}\$\s*|\s*\\textcircled\s*\{[^{}]*\}\s*)+")
_META_ORDER = ("act", "act_ne", "section", "section_ne", "title", "title_ne", "part", "source_language")


def _to_int(num_text: str) -> Optional[int]:
    try:
        return int(num_text.translate(str.maketrans(_DEV_DIGITS, "0123456789")))
    except Exception:
        return None


def _to_dev(n: int) -> str:
    return str(n).translate(str.maketrans("0123456789", _DEV_DIGITS))


def _section_no_from_meta(meta: dict[str, str]) -> Optional[int]:
    sec = (meta.get("section") or "").strip()
    if not sec:
        return None
    m = re.match(r"^(?:Section|दफा|धारा)?\s*([0-9]+|[०-९]+)", sec, re.I)
    return _to_int(m.group(1)) if m else None


def _meta_marks_continuation(blk: str, meta: dict[str, str]) -> bool:
    """True when the block claims to be a continuation of the previous section (not a section of its own)."""
    if _CONTINUED_META_RE.search(blk):
        return True
    sec = (meta.get("section") or "").strip()
    if sec:
        return bool(_CONTINUED_LABEL_RE.search(sec))
    return False


def _render_section_block(
    meta: dict[str, str], num: int, title: str, body_text: str, *, devanagari_title: bool
) -> str:
    """Build a structured block for a section recovered from inside another block's body."""
    new_meta = dict(meta)
    new_meta["section"] = f"Section {num}"
    new_meta["section_ne"] = f"दफा {_to_dev(num)}"
    new_meta["title"] = title
    new_meta["title_ne"] = title if devanagari_title else ""
    lines = [f"## Section {num}: {title}" if title else f"## Section {num}", ""]
    for key in list(_META_ORDER) + [k for k in new_meta if k not in _META_ORDER]:
        val = new_meta.get(key, "")
        if key == "title_ne" and not val:
            continue
        if val or key in ("act", "act_ne", "section"):
            lines.append(f"- @{key}: {val}")
    lines.append("")
    lines.append(body_text.strip())
    return "\n".join(lines).strip()


def _norm_title(title: str) -> str:
    t = title.lower()
    t = re.sub(r"\((?:continued|cont\.?)\)", " ", t)
    t = _CONTINUED_LABEL_RE.sub(" ", t)
    t = re.sub(r"[^\w\u0900-\u097F]+", " ", t)
    return re.sub(r"\s+", " ", t).strip()


def _titles_similar(a: str, b: str) -> bool:
    """True when two section titles clearly name the same provision (e.g. 'Repeal and Saving' vs 'Repeal and Savings')."""
    import difflib

    na, nb = _norm_title(a), _norm_title(b)
    if not na or not nb:
        return False
    if na == nb:
        return True
    if len(na) >= 12 and len(nb) >= 12 and (na.startswith(nb[:12]) or nb.startswith(na[:12])):
        return True
    return difflib.SequenceMatcher(None, na, nb).ratio() >= 0.85


def _rename_continued_heading(blk: str, meta: dict[str, str]) -> str:
    """`## Section cont: Continued` + `@section: Section 43` -> `## Section 43: <title>` (a real section block)."""
    head, _, _ = _extract_block_parts(blk)
    if not head or not _CONTINUED_HEADING_RE.search(head):
        return blk
    sec = (meta.get("section") or "").strip()
    if not re.search(r"[0-9०-९]", sec):
        return blk
    num = _section_no_from_meta(meta)
    sec_value = f"Section {num}" if num is not None else sec
    title = (meta.get("title") or meta.get("title_ne") or "").strip()
    # Strip continuation markers from the title itself: "Right to use land (continued)" -> "Right to use land";
    # a title that is nothing but "Continued" / "(Contd.)" / "निरन्तरता (जारी)" becomes "".
    title = re.sub(r"[\(\[\{]\s*(?:continued|contd?\.?|cont'?d\.?|निरन्तरता|जारी)\s*[\)\]\}]", " ", title, flags=re.I)
    title = re.sub(r"[\s\-–—:]*\b(?:continued|contd?\.?)\s*$", "", title, flags=re.I)
    title = re.sub(r"[\s\-–—:]*निरन्तरता\s*$", "", title)
    title = re.sub(r"\s+", " ", title).strip(" -–—:")
    if title and not _norm_title(title):
        # Title is only a continuation label ("Continued", "निरन्तरता") — drop it from the new heading.
        title = ""
    new_head = f"## {sec_value}: {title}" if title else f"## {sec_value}"
    return blk.replace(head, new_head, 1)


def _split_embedded_sections(block: str, cur_hint: Optional[int] = None) -> list[str]:
    """Split a block whose body contains additional numbered sections (e.g. 43…54 inside the Section 42 block).

    Models occasionally emit several consecutive sections inside one block, as plain lines
    `४३. शीर्षक: ...`, without `---` separators or metadata. Their text is indexed either way, but splitting
    gives every section its own heading/metadata so the chunker can keep section boundaries intact.

    `cur_hint` is the last numbered section seen before this block: a chapter-heading block
    (`@section: परिच्छेद-४`) has no number of its own, so its embedded `९. ...` is found relative to it.
    """
    head, meta, body = _extract_block_parts(block)
    cur = _section_no_from_meta(meta)
    if cur is None:
        cur = cur_hint
    if cur is None or not body:
        return [block]
    lines = body.split("\n")
    starts: list[tuple[int, int, str, str, str]] = []  # (line_idx, num, title, raw_num, rest)
    last = cur
    for idx, ln in enumerate(lines):
        m = _EMBEDDED_SECTION_RE.match(_LEAD_LATEX_NOISE_RE.sub("", ln))
        if not m:
            continue
        num = _to_int(m.group(1))
        if num is None or num <= last or num > cur + 80:
            continue
        rest = m.group(2)
        cm = re.search(r"[:ः]", rest[:110])
        if not cm:
            continue
        title = rest[: cm.start()].strip()
        if not (2 <= len(title) <= 95) or "।" in title or "|" in title or "—" in title:
            continue
        if len(re.findall(r"[0-9०-९]", title)) > len(title) / 2:
            continue
        starts.append((idx, num, title, m.group(1), rest[cm.end() :].strip()))
        last = num
    if not starts:
        return [block]
    out: list[str] = []
    first_body = "\n".join(lines[: starts[0][0]]).strip()
    if first_body:
        # Keep the original block verbatim (heading + metadata) with only the leading part of the body.
        meta_lines = [ln for ln in block.split("\n") if ln.strip().startswith("- @")]
        out.append("\n".join([head, ""] + meta_lines + ["", first_body]).strip())
    for j, (idx, num, title, raw_num, rest) in enumerate(starts):
        end_idx = starts[j + 1][0] if j + 1 < len(starts) else len(lines)
        seg = list(lines[idx:end_idx])
        seg[0] = f"{raw_num}. {title}" + (f": {rest}" if rest else "")
        body_text = "\n".join(seg).strip()
        is_dev = bool(re.search(r"[\u0900-\u097F]", title))
        out.append(_render_section_block(meta, num, title, body_text, devanagari_title=is_dev))
    return out


def _merge_converted_slices(slices_md: list[str]) -> str:
    """Join multi-slice statutory Markdown outputs cleanly, stitching any Continued block into the previous section."""
    blocks: list[str] = []
    # (heading, section) -> [(slice_idx, normalized body)] for the cross-slice overlap guard below.
    seen_head_sec: dict[tuple[str, str], list[tuple[int, str]]] = {}
    # Promoted "tail-first" block waiting to be appended to the full section block that follows it:
    # (section_num, body_text, full_block_text).
    pending_tail: Optional[tuple[int, str, str]] = None
    for slice_idx, chunk_md in enumerate(slices_md):
        slice_blocks = _split_structured_blocks(chunk_md)
        for b_idx, blk in enumerate(slice_blocks):
            if len(blk) < 20:
                continue
            blk_head, blk_meta, _blk_body = _extract_block_parts(blk)
            if pending_tail is not None:
                p_num, p_body, p_full = pending_tail
                pending_tail = None
                if _section_no_from_meta(blk_meta) == p_num and not _CONTINUED_HEADING_RE.match(blk):
                    # The promoted block was the model emitting a subsection out of order: the very next
                    # block is the complete section N. Append the tail to it instead of keeping two blocks
                    # for the same section (tail-first).
                    blk = blk.rstrip() + "\n\n" + p_body.strip()
                    blk_head, blk_meta, _blk_body = _extract_block_parts(blk)
                else:
                    blocks.append(p_full)
            heading_cont = bool(_CONTINUED_HEADING_RE.match(blk))
            claims_cont = _meta_marks_continuation(blk, blk_meta) or heading_cont
            # A "Continued" heading whose metadata names a HIGHER section number than the block before it
            # (e.g. `## Section cont: Continued` + `- @section: Section 43` right after Section 42) is really
            # a new section of its own, not a continuation of the previous block.
            blk_title = (blk_meta.get("title") or blk_meta.get("title_ne") or "").strip()
            if heading_cont and not _meta_marks_continuation(blk, blk_meta) and blocks:
                prev_meta = _extract_block_parts(blocks[-1])[1]
                prev_title = (prev_meta.get("title") or prev_meta.get("title_ne") or "").strip()
                prev_num = _section_no_from_meta(prev_meta)
                this_num = _section_no_from_meta(blk_meta)
                # A continuation heading whose metadata names a HIGHER section than the previous block is a
                # new section (e.g. `## Section 16: Continued` + `- @section: 16(2)` after section 15: the
                # model transcribed only the tail of 16 on the next page). Promote it to its own block —
                # including when the title is nothing but "Continued" (some models put the sub-number in
                # `@section` and nothing else).
                # Same title as the previous block => the model mis-numbered a continuation (e.g. section 31
                # "Repeal and Savings" continued as "35(2) Repeal and Saving") — keep it stitched.
                if (
                    prev_num is not None
                    and this_num is not None
                    and this_num > prev_num
                    and not _titles_similar(blk_title, prev_title)
                ):
                    claims_cont = False
                    blk = _rename_continued_heading(blk, blk_meta)
                    # Tail-first emission: the model wrote the end of section N as a "Continued" block
                    # and then the whole of section N as the next block (e.g. बाल-श्रम ऐन section 8:
                    # `(८) …` block followed by `८. विवरण दिनु पर्ने: (१) …`). Hold this block back and
                    # append its body to the section N block that follows.
                    if pending_tail is None and b_idx + 1 < len(slice_blocks):
                        nxt_blk = slice_blocks[b_idx + 1]
                        _nh, nxt_meta, _nb = _extract_block_parts(nxt_blk)
                        if (
                            _section_no_from_meta(nxt_meta) == this_num
                            and not _CONTINUED_HEADING_RE.match(nxt_blk)
                            and not _meta_marks_continuation(nxt_blk, nxt_meta)
                        ):
                            _ph, _pm, p_body = _extract_block_parts(blk)
                            pending_tail = (this_num, p_body, blk)
                            continue
            if blocks:
                # A slice that starts mid-section sometimes comes back as bare body text (no heading and
                # no `- @...` metadata) — e.g. page 1 begins with `(२) ...` of the previous page's section.
                # Treat such a metadata-less block as a continuation of the previous block; otherwise the
                # chunker (which needs a heading or metadata) would silently drop it.
                if claims_cont or (not blk_head and not blk_meta):
                    body_lines: list[str] = []
                    for ln in blk.splitlines():
                        s = ln.strip()
                        if s.startswith("## ") or s.startswith("- @"):
                            continue
                        body_lines.append(ln)
                    cont_body = "\n".join(body_lines).strip()
                    if cont_body:
                        blocks[-1] = f"{blocks[-1].rstrip()}\n{cont_body}"
                    continue
            # Overlap guard: the same (heading, section) with a near-identical body coming from an
            # EARLIER slice is an overlap duplicate (overlapping cache slices of different page spans,
            # or a model repeating a page it had already transcribed) — drop it. Near-duplicates inside
            # ONE slice are kept: some PDFs genuinely reprint amended wording of the same sections
            # (e.g. Bretton Woods Agreement Act pages 17-20, "कोष" vs "बैंङ्क" versions).
            if blk_head and blk_meta.get("section"):
                body_n = re.sub(r"\s+", " ", _blk_body)
                key = (blk_head.lower(), blk_meta.get("section", "").lower())
                prev = seen_head_sec.get(key, [])
                # Overlaps only occur between neighbouring slices; limit the comparison to the last few
                # slices (and 24 bodies) so big table/schedule docs with hundreds of `Schedule` blocks
                # stay linear instead of comparing every block with every earlier one.
                if len(body_n) >= 60 and any(
                    si != slice_idx and _body_similarity(body_n, pb) >= 0.92
                    for si, pb in prev
                    if si >= slice_idx - 3
                ):
                    continue
                prev.append((slice_idx, body_n))
                seen_head_sec[key] = prev[-24:]
            blocks.append(blk)
        if pending_tail is not None:
            # The block after the promoted one was not a usable attach target — keep the promoted block.
            blocks.append(pending_tail[2])
            pending_tail = None
    # Split blocks that swallowed following numbered sections into their own section blocks.
    final_blocks: list[str] = []
    prev_num: Optional[int] = None
    for blk in blocks:
        _bh, _bm, _bb = _extract_block_parts(blk)
        if _NON_SECTION_LABEL_RE.match((_bm.get("section") or "").strip()):
            # Schedule/annex/note blocks hold forms and tables, not statutory sections — keep verbatim.
            final_blocks.append(blk)
            continue
        parts = _split_embedded_sections(blk, cur_hint=prev_num)
        for p in parts:
            _h, p_meta, _b = _extract_block_parts(p)
            n = _section_no_from_meta(p_meta)
            if n is not None:
                prev_num = n
        final_blocks.extend(parts)
    return normalize_devanagari_text("\n\n---\n\n".join(final_blocks).strip()) + "\n"


_MODEL_RR_LOCK = threading.Lock()
_MODEL_RR = 0


def _rotate_models(models: list[str]) -> list[str]:
    """Round-robin the model preference order so concurrent slices spread across ALL usable models.

    Each (key, project, model) has its own free-tier RPM budget, so rotating models lets several
    model pools run in parallel instead of draining the first model while the others sit idle.
    """
    global _MODEL_RR
    uniq = list(dict.fromkeys(models))
    if len(uniq) <= 1:
        return uniq
    with _MODEL_RR_LOCK:
        start = _MODEL_RR
        _MODEL_RR += 1
    if len(models) != len(uniq):
        # Weighted list (`name*N` repeats): rotate proportionally across the weighted fast models, fallbacks after.
        k = start % len(models)
        return list(dict.fromkeys(models[k:] + models[:k])) + [m for m in uniq if m not in models]
    # Spread across the first few (fast) models in round-robin; slower fallback models keep their order after them.
    fast_n = min(4, len(uniq))
    fast = uniq[:fast_n]
    k = start % fast_n
    return fast[k:] + fast[:k] + uniq[fast_n:]


def _model_timeout_s(model: str) -> float:
    """Wall-clock budget per slice call: fast lite/gemma models need seconds; thinking Flash models need minutes."""
    low = model.lower()
    if "gemma" in low:
        # Gemma dense models regularly take 80-160s for a 4-page image slice; 75s killed most calls in round 2.
        return 160.0
    if "lite" in low or "hydrogen" in low or "omni" in low:
        return 75.0
    return 160.0


def _call_with_hard_timeout(
    client: genai.Client,
    model: str,
    contents: list[Any],
    config: types.GenerateContentConfig,
    timeout_s: float = 45.0,
) -> Any:
    """Guard against Windows/httpx socket hangs by enforcing a daemon-thread wall-clock deadline."""
    result: dict[str, Any] = {}

    def _target() -> None:
        try:
            result["resp"] = client.models.generate_content(model=model, contents=contents, config=config)
        except Exception as exc:
            result["exc"] = exc

    t = threading.Thread(target=_target, daemon=True)
    t.start()
    t.join(timeout=timeout_s)
    if t.is_alive():
        raise TimeoutError(f"Hard wall-clock timeout ({timeout_s:.0f}s) calling {model}")
    if "exc" in result:
        raise result["exc"]
    return result.get("resp")


def _render_and_hint(
    pdf_path_str: str, start: int, end: int, scale: float = 2.0
) -> tuple[list[bytes], str, list[int]]:
    """Render `[start, end)` pages to JPEG bytes + extract the digit/section hint.

    Returns `(images, hint, attached_pages)` where blank pages are left out of all three so a model can
    never hallucinate content for them. Runs inside a ProcessPoolExecutor: pypdfium2 is a C extension
    that crashes the process (`bad_variant_access`) if several threads render concurrently, so rendering
    must never happen in the request threads.
    """
    pdf_path = Path(pdf_path_str)
    pdf_doc = pdfium.PdfDocument(pdf_path_str)
    try:
        imgs, attached = _render_slice_images(pdf_doc, start, end, scale=scale)
    finally:
        pdf_doc.close()
    hint = _extract_slice_hint(pdf_path, start, end, pages=attached) if attached else ""
    return imgs, hint, attached


def _compose_cached_slices(doc_cache: Path, start: int, end: int) -> Optional[str]:
    """Reuse already-converted smaller cache slices that exactly tile `[start+1, end]`.

    Lets the slice size grow (e.g. 2 -> 4 pages for higher TPM use) without reconverting pages that
    already have a 2-page cache file: p0001_0002.md + p0003_0004.md cover a 4-page request p0001_0004.
    Each contributing file must itself be acceptable; otherwise return None (the range is reconverted).
    """
    files: dict[tuple[int, int], Path] = {}
    try:
        for f in doc_cache.glob("png_p*.md"):
            m = re.match(r"png_p(\d+)_(\d+)\.md$", f.name)
            if m:
                files[(int(m.group(1)), int(m.group(2)))] = f
    except OSError:
        return None
    if not files:
        return None
    parts: list[str] = []
    cur = start + 1
    while cur <= end:
        cands = [(b, f) for (a, b), f in files.items() if a == cur and cur <= b <= end]
        if not cands:
            return None
        b, f = max(cands, key=lambda x: x[0])
        try:
            t = normalize_devanagari_text(f.read_text(encoding="utf-8"))
        except OSError:
            return None
        if len(t.strip()) <= 30 or not _is_slice_acceptable(t):
            return None
        parts.append(t.strip())
        cur = b + 1
    return "\n\n".join(parts) if parts else None


def _process_slice(
    pdf_path: Path,
    *,
    act_hint: str,
    start: int,
    end: int,
    total_pages: int,
    doc_cache: Path,
    key_pool: _KeyPool,
    models: list[str],
    render_pool: Any,
) -> tuple[int, Optional[str], str]:
    """Render and convert a single `[start, end)` page slice, returning `(start, text, error)`."""
    cache_file = doc_cache / f"png_p{start + 1:04d}_{end:04d}.md"
    if cache_file.is_file():
        cached = normalize_devanagari_text(cache_file.read_text(encoding="utf-8"))
        if len(cached.strip()) > 30 and _is_slice_acceptable(cached):
            return start, cached, ""
    composed = _compose_cached_slices(doc_cache, start, end)
    if composed is not None:
        return start, composed, ""

    # pypdfium2 is NOT thread-safe: render pages + read the digit hint in a worker process.
    img_list, ref_hint, attached_pages = render_pool.submit(_render_and_hint, str(pdf_path), start, end).result()
    if not img_list:
        # Every page in this slice is blank (URL/page number only). An LLM given a blank page invents
        # sections, so return nothing for the slice and leave it out of the merged Markdown.
        print(f"  [blank] {pdf_path.name} p{start + 1}-{end}/{total_pages}: skipped (blank pages)", flush=True)
        return start, "", ""

    attached_label = ", ".join(str(p) for p in attached_pages)
    p1_mandate = (
        "PAGE 1 REQUIREMENT: Include the full top-of-page header block (Act title, `सालको ऐन नं.`, Gazette/assent dates, and amending Acts) at the top of the Preamble block before `प्रस्तावना`.\n"
        if 1 in attached_pages
        else ""
    )
    user_prompt = (
        f"Statute filename hint: {act_hint}\n"
        f"Rendered page images: page {attached_label} (slice pages {start + 1}-{end} of {total_pages}; blank pages are not attached).\n"
        "Transcribe ALL attached page images verbatim into WakilAI structured Markdown. Do not invent any text for pages that are not attached.\n"
        f"{p1_mandate}"
        "IMPORTANT: Give EVERY numbered Section/Article/Rule/Schedule/दफा/धारा/नियम/अनुसूची its OWN `---` block, and NEVER truncate Schedules or omit rows.\n"
    )
    if ref_hint:
        user_prompt += (
            "\nDigit/section reference from PDF (use ONLY to verify Bikram Sambat dates & section numbers; "
            "NEVER copy garbled Devanagari from here):\n"
            f"---\n{ref_hint}\n---\n"
        )

    contents: list[Any] = [types.Part.from_bytes(data=b, mime_type="image/jpeg") for b in img_list]
    contents.append(user_prompt)

    converted_md: Optional[str] = None
    last_err = ""
    max_attempts = 10
    bad_request_models: set[str] = set()
    unique_models = list(dict.fromkeys(models))
    saw_recitation = False
    recitation_only_attempts = 0
    for _attempt in range(max_attempts):
        rotated = [m for m in _rotate_models(models) if m not in bad_request_models]
        ready_models = [m for m in rotated if key_pool.is_ready_now(m)]
        if not ready_models:
            candidates = [m for m in unique_models if m not in bad_request_models]
            if not candidates or not key_pool.wait_until_any_ready(candidates):
                last_err = f"All Gemini keys exhausted/disabled across models {candidates or unique_models}."
                break
            ready_models = [m for m in rotated if key_pool.is_ready_now(m)] or rotated
        exhausted_models = 0
        attempt_had_text = False
        for mdl in ready_models:
            key_str = ""
            try:
                key_str, client = key_pool.acquire(mdl)
                resp = _call_with_hard_timeout(
                    client,
                    mdl,
                    contents,
                    types.GenerateContentConfig(
                        system_instruction=_GEMINI_SYSTEM_PROMPT,
                        temperature=0.0,
                    ),
                    timeout_s=_model_timeout_s(mdl),
                )
                candidate = normalize_devanagari_text(_strip_code_fences(resp.text or ""))
                if _is_slice_acceptable(candidate):
                    key_pool.mark_success(key_str, mdl)
                    converted_md = candidate
                    break
                key_pool.mark_success(key_str, mdl)
                finish = ""
                try:
                    fr = resp.candidates[0].finish_reason if resp.candidates else None
                    finish = (getattr(fr, "name", "") or str(fr or "")).upper()
                except Exception:  # noqa: BLE001
                    finish = ""
                if candidate.strip():
                    attempt_had_text = True
                if not candidate.strip() or "RECITATION" in finish:
                    # The model declined to reproduce this page range verbatim (recitation filter) or
                    # returned an empty/blocked candidate. The key is healthy; the 4-page context is
                    # simply too recognisable, so callers fall back to smaller sub-slices below.
                    saw_recitation = True
                    last_err = f"recitation/empty_output(finish={finish or 'EMPTY'})"
                    continue
                leaks = find_script_leaks(candidate)
                last_err = f"rejected_output(leaks={leaks[:1]})"
            except RuntimeError as pool_err:
                last_err = str(pool_err)
                exhausted_models += 1
                continue
            except Exception as exc:
                full_err = str(exc)
                last_err = full_err[:180]
                if any(code in full_err for code in ("401 UNAUTHENTICATED", "403 PERMISSION_DENIED")) or (
                    "400 INVALID_ARGUMENT" in full_err and ("API key" in full_err or "API_KEY_INVALID" in full_err)
                ):
                    if key_str:
                        key_pool.mark_dead(key_str, reason=full_err)
                elif "404" in full_err or "NOT_FOUND" in full_err:
                    if key_str:
                        key_pool.mark_dead(key_str, mdl, reason=full_err)
                elif "400 INVALID_ARGUMENT" in full_err:
                    # Request-specific rejection (e.g. oversized payload / an image the model refused). It says
                    # nothing about the key's health, so do NOT mark the pair dead — just skip this model for
                    # this slice and surface the reason in the slice result.
                    bad_request_models.add(mdl)
                    print(
                        f"  [400] {pdf_path.name} p{start + 1}-{end}/{total_pages} model={mdl}: {full_err[:160]!r}",
                        flush=True,
                    )
                elif "429" in full_err or "RESOURCE_EXHAUSTED" in full_err:
                    if key_str:
                        if (
                            "PerDay" in full_err
                            or "GenerateRequestsPerDay" in full_err
                            or "'quota_limit_value': '0'" in full_err
                            or '"quota_limit_value": "0"' in full_err
                        ):
                            key_pool.mark_dead(key_str, mdl, reason=full_err)
                        else:
                            key_pool.mark_rate_limited(key_str, mdl, seconds=20.0, is_429=True)
                elif "503" in full_err or "504" in full_err or "DEADLINE_EXCEEDED" in full_err or "timed out" in full_err.lower():
                    if key_str:
                        key_pool.mark_rate_limited(key_str, mdl, seconds=15.0)
        if converted_md is not None or exhausted_models >= len(unique_models):
            break
        if unique_models and len(bad_request_models) >= len(unique_models):
            # Every model rejected this slice as a bad request; retrying the same images cannot help.
            break
        if saw_recitation and not attempt_had_text:
            # Every model answered with the recitation filter / an empty candidate: retrying the same
            # page range cannot help either — fall through to the sub-slice fallback below.
            recitation_only_attempts += 1
            if recitation_only_attempts >= 2:
                break
        if _attempt >= 2 and (_attempt == 2 or _attempt % 4 == 0):
            print(f"  [retry#{_attempt}] {pdf_path.name} p{start + 1}-{end}/{total_pages}: {last_err[:100]}", flush=True)
        # Brief inter-attempt pause when all keys in rotation are hitting transient RPM/TPM limits
        if "429" in last_err or "RESOURCE_EXHAUSTED" in last_err:
            time.sleep(2.0)

    if converted_md is None and saw_recitation and (end - start) > 1:
        # Recitation fallback: the exact 4-page context was recognised and refused, so transcribe the
        # halves as smaller slices (cached as their own png_pXXXX_YYYY.md files) and merge them.
        mid = (start + end) // 2
        print(f"  [split] {pdf_path.name} p{start + 1}-{end}/{total_pages}: recitation filter hit; retrying as p{start + 1}-{mid} + p{mid + 1}-{end}", flush=True)
        _, left_md, left_err = _process_slice(
            pdf_path, act_hint=act_hint, start=start, end=mid, total_pages=total_pages,
            doc_cache=doc_cache, key_pool=key_pool, models=models, render_pool=render_pool,
        )
        if left_md is None:
            return start, None, f"recitation_split_left: {left_err}"
        _, right_md, right_err = _process_slice(
            pdf_path, act_hint=act_hint, start=mid, end=end, total_pages=total_pages,
            doc_cache=doc_cache, key_pool=key_pool, models=models, render_pool=render_pool,
        )
        if right_md is None:
            return start, None, f"recitation_split_right: {right_err}"
        combined = _merge_converted_slices([t for t in (left_md, right_md) if t.strip()])
        if len(combined.strip()) <= 30 or not _is_slice_acceptable(combined):
            return start, None, "recitation_split_invalid"
        print(f"  [split-ok] {pdf_path.name} p{start + 1}-{end}/{total_pages}", flush=True)
        return start, combined, ""

    if converted_md is None:
        return start, None, last_err

    _atomic_write_text(cache_file, converted_md)
    print(f"  [cached] {pdf_path.name} p{start + 1}-{end}/{total_pages}", flush=True)
    return start, converted_md, ""


def _convert_single_pdf(
    item: TriageItem,
    *,
    out_root: Path,
    cache_root: Path,
    key_pool: _KeyPool,
    models: list[str],
    slice_pages: int,
    slice_pool: ThreadPoolExecutor,
    render_pool: Any,
) -> dict[str, Any]:
    assert item.pdf_path is not None
    total_pages = len(pypdf.PdfReader(str(item.pdf_path)).pages)
    out_path = out_root / item.rel_path
    if out_path.is_file():
        existing = out_path.read_text(encoding="utf-8", errors="replace")
        ok, chunks_n, _ = validate_markdown(existing, item.rel_path, page_count=total_pages)
        if ok:
            return {"rel_path": item.rel_path, "status": "skipped_existing", "chunks": chunks_n}

    doc_cache = cache_root / item.rel_path.replace("\\", "__").replace("/", "__")
    doc_cache.mkdir(parents=True, exist_ok=True)
    act_hint = infer_act_name_from_path(item.pdf_path)

    ranges = [(start, min(total_pages, start + slice_pages)) for start in range(0, total_pages, slice_pages)]
    futs = [
        slice_pool.submit(
            _process_slice,
            item.pdf_path,
            act_hint=act_hint,
            start=s,
            end=e,
            total_pages=total_pages,
            doc_cache=doc_cache,
            key_pool=key_pool,
            models=models,
            render_pool=render_pool,
        )
        for s, e in ranges
    ]

    ordered: dict[int, str] = {}
    for fut in as_completed(futs):
        s_idx, text_out, err = fut.result()
        if text_out is None:
            return {
                "rel_path": item.rel_path,
                "status": "failed_slice",
                "slice": f"{s_idx + 1}",
                "error": err,
            }
        ordered[s_idx] = text_out

    slice_outputs = [ordered[s] for s, _ in ranges]
    merged_md = _merge_converted_slices(slice_outputs)
    ok, chunks_n, reason = validate_markdown(merged_md, item.rel_path, page_count=total_pages)
    if not ok:
        return {"rel_path": item.rel_path, "status": "validation_failed", "reason": reason}

    _atomic_write_text(out_path, merged_md)
    return {
        "rel_path": item.rel_path,
        "status": "converted",
        "pages": total_pages,
        "chunks": chunks_n,
    }


def _is_staged_valid(out_path: Path, rel_path: str) -> bool:
    if not out_path.is_file():
        return False
    ok, _, _ = validate_markdown(out_path.read_text(encoding="utf-8", errors="replace"), rel_path)
    return ok


def run_ocr_batch(
    data_root: Path,
    out_root: Path,
    *,
    api_keys: list[str],
    workers: int,
    limit: Optional[int],
    max_pages: Optional[int],
    slice_pages: int,
    models: list[str],
    category_filter: Optional[str],
    min_interval: float = 8.0,
    doc_workers: Optional[int] = None,
) -> dict[str, Any]:
    """Run parallel resumable Gemini Vision conversion across pending PDFs using rotated key pool.

    A model entry may carry a rotation weight as ``name*N`` (e.g. ``gemini-3.1-flash-lite*3``) so the
    round-robin sends more slices to the fast/clean models while keeping slower ones as helpers.
    """
    weights: dict[str, int] = {}
    for tok in models:
        name, _, w = str(tok).partition("*")
        name = name.strip()
        if not name:
            continue
        try:
            weights[name] = max(weights.get(name, 1), int(w)) if w else max(1, weights.get(name, 1))
        except ValueError:
            weights[name] = max(1, weights.get(name, 1))
    models = [name for name, n in weights.items() for _ in range(n)]
    if not models:
        raise RuntimeError("No models supplied for --convert.")
    if len(api_keys) > 1 and models:
        print(f"Probing {len(api_keys)} Gemini keys with {models[0]}...", flush=True)
        api_keys = probe_gemini_keys(api_keys, models[0]) or api_keys
        print(f"Usable keys after probe: {len(api_keys)}", flush=True)
    items = [
        it
        for it in triage_corpus(data_root)
        if it.pdf_path and not _is_staged_valid(out_root / it.rel_path, it.rel_path)
    ]
    if category_filter:
        low = category_filter.lower()
        items = [it for it in items if low in it.rel_path.lower()]
    if max_pages is not None:
        filtered: list[TriageItem] = []
        for it in items:
            try:
                n = len(pypdf.PdfReader(str(it.pdf_path)).pages)
            except Exception:
                n = 9999
            if n <= max_pages:
                it.page_count = n
                filtered.append(it)
        items = filtered
    if limit is not None:
        items = items[:limit]

    cache_root = data_root / ".conversion_cache"
    cache_root.mkdir(parents=True, exist_ok=True)
    key_pool = _KeyPool(api_keys, min_interval=min_interval)
    results: list[dict[str, Any]] = []

    # Rendering + hint extraction is CPU work done in worker processes; the old cap of 4 starved the slice workers.
    render_workers = max(1, min(8, workers))
    doc_workers = max(1, min(doc_workers or workers, 32, max(1, len(items))))
    print(f"  [pool] docs={doc_workers} slices={workers} render_procs={render_workers} models={models}", flush=True)
    with (
        ThreadPoolExecutor(max_workers=doc_workers) as doc_pool,
        ThreadPoolExecutor(max_workers=max(1, workers)) as slice_pool,
        ProcessPoolExecutor(max_workers=render_workers) as render_pool,
    ):
        futs = {
            doc_pool.submit(
                _convert_single_pdf,
                it,
                out_root=out_root,
                cache_root=cache_root,
                key_pool=key_pool,
                models=models,
                slice_pages=slice_pages,
                slice_pool=slice_pool,
                render_pool=render_pool,
            ): it
            for it in items
        }
        for fut in as_completed(futs):
            res = fut.result()
            results.append(res)
            print(json.dumps(res, ensure_ascii=False), flush=True)

    return {
        "processed": len(results),
        "converted": sum(1 for r in results if r["status"] == "converted"),
        "skipped_existing": sum(1 for r in results if r["status"] == "skipped_existing"),
        "failed": [r for r in results if r["status"] not in {"converted", "skipped_existing"}],
        "active_keys_remaining": key_pool.active_count(),
    }


def _parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Clean, triage, and convert WakilAI statutory corpus.")
    p.add_argument("--data-root", type=Path, default=DEFAULT_LOCAL_CORPUS_DIR)
    p.add_argument("--out-dir", type=Path, default=None, help="Defaults to <data-root>/law_commission_md_clean")
    p.add_argument("--stage-clean", action="store_true", help="Copy/fix clean MDs into out-dir and emit triage manifest.")
    p.add_argument("--convert", action="store_true", help="Convert corrupt/missing PDFs via parallel Gemini Vision.")
    p.add_argument("--verify", action="store_true", help="Validate all staged .md files in out-dir via WakilAI chunker.")
    p.add_argument("--workers", type=int, default=6)
    p.add_argument("--doc-workers", type=int, default=None, help="Documents processed concurrently (default: same as --workers, capped at 32).")
    p.add_argument("--limit", type=int, default=None)
    p.add_argument("--max-pages", type=int, default=None)
    p.add_argument("--slice-pages", type=int, default=2)
    p.add_argument("--category", type=str, default=None)
    p.add_argument("--api-key", type=str, default=None)
    p.add_argument("--keys-file", type=Path, default=None, help="Optional newline-separated file of Gemini API keys.")
    p.add_argument(
        "--models",
        type=str,
        default="gemini-3.1-flash-lite,gemini-3.5-flash-lite",
    )
    p.add_argument(
        "--min-interval",
        type=float,
        default=8.0,
        help="Seconds between calls per (key, model) pair; free-tier limit is 15 requests/min per model per project.",
    )
    return p.parse_args()


def main() -> int:
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8", errors="replace")
    args = _parse_args()
    data_root: Path = args.data_root
    out_root: Path = args.out_dir or (data_root / "law_commission_md_clean")

    if not any((args.stage_clean, args.convert, args.verify)):
        args.stage_clean = True

    if args.stage_clean:
        s1 = run_stage_clean(data_root, out_root)
        print(
            "STAGE 1 SUMMARY:",
            json.dumps(
                {
                    "buckets": s1["buckets"],
                    "staged_clean": len(s1["staged_clean"]),
                    "staged_failed": len(s1["staged_failed"]),
                    "needs_ocr": len(s1["needs_ocr"]),
                },
                ensure_ascii=False,
            ),
        )

    if args.convert:
        keys = _load_gemini_keys(args.api_key, args.keys_file)
        models = [m.strip() for m in args.models.split(",") if m.strip()]
        s2 = run_ocr_batch(
            data_root,
            out_root,
            api_keys=keys,
            workers=args.workers,
            limit=args.limit,
            max_pages=args.max_pages,
            slice_pages=args.slice_pages,
            models=models,
            category_filter=args.category,
            min_interval=args.min_interval,
            doc_workers=args.doc_workers,
        )
        print("STAGE 2 SUMMARY:", json.dumps(s2, ensure_ascii=False))

    if args.verify:
        total, ok_n, bad = 0, 0, []
        total_chunks = 0
        for p in sorted(out_root.rglob("*.md")):
            total += 1
            rel = str(p.relative_to(out_root))
            ok, n, reason = validate_markdown(p.read_text(encoding="utf-8", errors="replace"), rel)
            if ok:
                ok_n += 1
                total_chunks += n
            else:
                bad.append({"rel_path": rel, "reason": reason})
        print(
            "VERIFY SUMMARY:",
            json.dumps(
                {"total_staged_md": total, "valid": ok_n, "total_chunks": total_chunks, "invalid": bad[:20]},
                ensure_ascii=False,
            ),
        )
        return 0 if not bad else 1

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
