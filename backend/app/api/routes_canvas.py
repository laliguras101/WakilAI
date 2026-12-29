"""Gemini Canvas document generation/editing & multimodal document extraction endpoints."""

from __future__ import annotations

import base64
import io
import json
import re
import uuid
import zipfile
from typing import Any, Literal, Optional
from xml.etree import ElementTree as ET

from fastapi import APIRouter, Depends, HTTPException, status
from pydantic import BaseModel, Field

from app.api.dependencies import get_pipeline, raise_for_llm_error
from app.llm.providers import LLMConfigurationError, LLMProviderError
from app.pipeline import WakilRAGPipeline
from app.schemas import ChatAttachmentItem, LLMOverride

router = APIRouter(prefix="/api/v1", tags=["Canvas & Extraction"])

_QUICK_ACTION_INSTRUCTIONS: dict[str, str] = {
    "shorter": "Tighten the document significantly so it is concise and direct while preserving every essential legal obligation, date, amount, and citation.",
    "longer": "Expand the document with thorough, enforceable standard Nepalese legal clauses (definitions, obligations, notice, dispute resolution, governing law, remedies, signatures) without fabricating unverified section numbers.",
    "formal": "Rewrite in polished, formal legal register appropriate for filing, signing, or official notice in Nepal.",
    "plain": "Rewrite in clear, plain, accessible language that an everyday citizen can understand while keeping exact legal obligations and numbers intact.",
    "translate_np": "Translate the complete document accurately into natural, formal Nepali (Devanagari), preserving legal structure, headings, placeholders, numbers, and citations.",
    "translate_en": "Translate the complete document accurately into clear, formal English, preserving structure, headings, placeholders, numbers, and citations.",
    "review_clauses": "Review every clause for missing safeguards, ambiguous obligations, unfair terms, or Nepal-law compliance gaps, and add a crisp `## Review Notes & Suggested Revisions` section at the end (plus tighten risky clauses inline).",
    "add_citations": "Check applicable Nepalese statutes using `search_nepal_law` and add accurate inline statutory references `[Act Name, Sec. X]` where verified. Never invent section numbers.",
}


class CanvasGenerateRequest(BaseModel):
    prompt: str = Field(..., min_length=1, max_length=8000)
    doc_type: str = Field(default="document", max_length=48)
    language: Literal["auto", "EN", "NP"] = "auto"
    llm: Optional[LLMOverride] = None


class TemplateUsedMeta(BaseModel):
    id: str
    title: str
    authority: str = ""
    source_url: str = ""
    is_official_download: bool = False


class CanvasGenerateResponse(BaseModel):
    doc_id: str
    title: str
    doc_type: str
    language: str
    content_markdown: str
    summary: str
    citations: list[str] = Field(default_factory=list)
    template_used: Optional[TemplateUsedMeta] = None


class CanvasEditRequest(BaseModel):
    title: str = Field(default="Untitled Document", max_length=200)
    content_markdown: str = Field(..., min_length=1, max_length=80000)
    instruction: str = Field(default="", max_length=4000)
    quick_action: Optional[
        Literal[
            "shorter",
            "longer",
            "formal",
            "plain",
            "translate_np",
            "translate_en",
            "review_clauses",
            "add_citations",
        ]
    ] = None
    selected_text: Optional[str] = Field(default=None, max_length=12000)
    language: Literal["auto", "EN", "NP"] = "auto"
    llm: Optional[LLMOverride] = None


class CanvasEditResponse(BaseModel):
    title: str
    content_markdown: str
    change_summary: str
    citations: list[str] = Field(default_factory=list)


class DocumentExtractRequest(BaseModel):
    attachment: ChatAttachmentItem
    instruction: Optional[str] = Field(default=None, max_length=2000)
    language: Literal["auto", "EN", "NP"] = "auto"
    llm: Optional[LLMOverride] = None


class ExtractedField(BaseModel):
    label: str
    value: str


class DocumentExtractResponse(BaseModel):
    title: str
    doc_type: str
    language: str
    summary: str
    extracted_markdown: str
    key_fields: list[ExtractedField] = Field(default_factory=list)
    page_count: int = 1
    used_multimodal_ocr: bool = False
    can_open_in_canvas: bool = True


def extract_docx_text(raw_bytes: bytes, max_chars: int = 24000) -> str:
    """Pure-stdlib `.docx` text + table extractor (zero extra packages)."""
    try:
        with zipfile.ZipFile(io.BytesIO(raw_bytes)) as zf:
            xml_bytes = zf.read("word/document.xml")
    except Exception:
        return ""
    try:
        root = ET.fromstring(xml_bytes)
    except Exception:
        return ""
    ns = {"w": "http://schemas.openxmlformats.org/wordprocessingml/2006/main"}
    blocks: list[str] = []
    body = root.find("w:body", ns)
    if body is None:
        return ""
    for child in body:
        tag = child.tag.rsplit("}", 1)[-1]
        if tag == "p":
            runs = [t.text for t in child.findall(".//w:t", ns) if t.text]
            line = "".join(runs).strip()
            if line:
                blocks.append(line)
        elif tag == "tbl":
            rows_md: list[str] = []
            for r_idx, row in enumerate(child.findall("w:tr", ns)):
                cells: list[str] = []
                for cell in row.findall("w:tc", ns):
                    c_text = " ".join(
                        "".join(t.text for t in p.findall(".//w:t", ns) if t.text).strip()
                        for p in cell.findall(".//w:p", ns)
                    ).strip()
                    cells.append(c_text.replace("|", "\\|"))
                if any(cells):
                    rows_md.append("| " + " | ".join(cells) + " |")
                    if r_idx == 0:
                        rows_md.append("| " + " | ".join("---" for _ in cells) + " |")
            if rows_md:
                blocks.append("\n".join(rows_md))
    return "\n\n".join(blocks)[:max_chars]


def _extract_json_object(raw: str) -> dict[str, Any]:
    text = (raw or "").strip()
    if text.startswith("```"):
        text = re.sub(r"^```(?:json)?\s*", "", text, flags=re.IGNORECASE)
        text = re.sub(r"\s*```$", "", text)
    start = text.find("{")
    end = text.rfind("}")
    if start >= 0 and end > start:
        try:
            parsed = json.loads(text[start : end + 1])
            if isinstance(parsed, dict):
                return parsed
        except Exception:
            pass
    return {}


@router.post("/canvas/generate", response_model=CanvasGenerateResponse)
async def canvas_generate(
    body: CanvasGenerateRequest,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> CanvasGenerateResponse:
    """Draft a grounded, standalone Nepalese legal document for the Canvas editor."""
    try:
        from app.llm.tools import ToolRunState, openai_tool_specs
        from app.schemas import SearchFilter

        state = ToolRunState()
        executor = pipeline._make_tool_executor(
            state=state,
            top_k=6,
            filters=None,
            web_max_results=4,
            nepal_legal_web_only=True,
            rag_enabled=True,
            web_enabled=False,
            user_query=body.prompt,
        )
        lang_hint = (
            "Write in Nepali (Devanagari)."
            if body.language == "NP"
            else ("Write in English." if body.language == "EN" else "Match the user's language.")
        )
        # Automatically resolve & cache best matching official Nepal legal template (no prompt approval needed).
        from app.templates.fetcher import search_official_templates

        template_meta: Optional[TemplateUsedMeta] = None
        template_context = ""
        try:
            tpl_search = await search_official_templates(
                pipeline.template_store,
                body.prompt,
                doc_type=body.doc_type,
                language=body.language,
                web_search=pipeline.web_search,
                max_local=2,
                max_web=3,
                auto_download_top=True,
            )
            chosen = (
                tpl_search["auto_downloaded"][0]
                if tpl_search.get("auto_downloaded")
                else (tpl_search["local_templates"][0] if tpl_search.get("local_templates") else None)
            )
            if chosen:
                template_meta = TemplateUsedMeta(
                    id=str(chosen.get("id") or ""),
                    title=str(chosen.get("title") or ""),
                    authority=str(chosen.get("authority") or ""),
                    source_url=str(chosen.get("source_url") or ""),
                    is_official_download=bool(chosen.get("is_official_download")),
                )
                template_context = (
                    f"\n\nOfficial reference template selected automatically:\n"
                    f"Title: {template_meta.title}\n"
                    f"Authority: {template_meta.authority}\n"
                    f"Source: {template_meta.source_url}\n"
                    f"Structure:\n{str(chosen.get('content_markdown') or '')[:6000]}\n"
                    "Follow this official Nepal structure/clauses closely while customizing all details to the user's request."
                )
        except Exception:
            pass

        messages = [
            {
                "role": "system",
                "content": (
                    "You are Wakil Canvas, a Nepalese legal document drafting engine. "
                    "Use `search_nepal_law` to ground applicable governing law, notice periods, "
                    "and statutory requirements before drafting. Never invent section numbers. "
                    "Return ONLY a JSON object with keys: "
                    "`title` (string), `doc_type` (agreement|notice|letter|petition|contract|policy|document), "
                    "`language` (EN|NP), `summary` (1 short sentence), and `content_markdown` "
                    "(complete, publication-ready Markdown document with `[PLACEHOLDER]` markers for "
                    "unknown party/date/ID details and signature blocks where appropriate). "
                    f"{lang_hint}{template_context}"
                ),
            },
            {
                "role": "user",
                "content": f"Draft a {body.doc_type}: {body.prompt.strip()}",
            },
        ]
        res = await pipeline.llm_router.complete_with_tools(
            messages,
            tool_executor=executor,
            tools=openai_tool_specs(include_rag=True, include_web=False, include_memory=False),
            llm=body.llm,
            max_tokens=4096,
        )
        parsed = _extract_json_object(res.content)
        content_md = str(parsed.get("content_markdown") or res.content or "").strip()
        if not content_md:
            raise ValueError("Document generator returned empty content.")
        title = str(parsed.get("title") or body.prompt[:60]).strip() or "Untitled Document"
        doc_type = str(parsed.get("doc_type") or body.doc_type or "document").strip().lower()
        language = "NP" if str(parsed.get("language") or "").upper() == "NP" else "EN"
        summary = str(parsed.get("summary") or f"Drafted {title}.").strip()
        citations = [
            c.citation_label or c.act_name
            for c in state.citations
            if (c.citation_label or c.act_name)
        ]
        return CanvasGenerateResponse(
            doc_id=f"doc_{uuid.uuid4().hex[:12]}",
            title=title[:160],
            doc_type=doc_type[:48],
            language=language,
            content_markdown=content_md,
            summary=summary[:300],
            citations=list(dict.fromkeys(citations))[:10],
            template_used=template_meta,
        )
    except (LLMConfigurationError, LLMProviderError) as exc:
        raise_for_llm_error(exc)
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc


@router.post("/canvas/edit", response_model=CanvasEditResponse)
async def canvas_edit(
    body: CanvasEditRequest,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> CanvasEditResponse:
    """Apply an inline instruction or Gemini Canvas quick action to a document."""
    instruction_parts: list[str] = []
    if body.quick_action and body.quick_action in _QUICK_ACTION_INSTRUCTIONS:
        instruction_parts.append(_QUICK_ACTION_INSTRUCTIONS[body.quick_action])
    if body.instruction.strip():
        instruction_parts.append(body.instruction.strip())
    if not instruction_parts:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Provide either `instruction` or `quick_action`.",
        )
    combined_instruction = "\n".join(instruction_parts)
    use_rag = body.quick_action in ("add_citations", "review_clauses") or any(
        w in combined_instruction.lower()
        for w in ("section", "act", "law", "cite", "nepal", "ऐन", "दफा", "धारा", "कानुन")
    )
    try:
        from app.llm.tools import ToolRunState, openai_tool_specs

        state = ToolRunState()
        executor = pipeline._make_tool_executor(
            state=state,
            top_k=6,
            filters=None,
            web_max_results=3,
            nepal_legal_web_only=True,
            rag_enabled=use_rag,
            web_enabled=False,
            user_query=combined_instruction,
        )
        sel_block = (
            f"\n\n### SELECTED PASSAGE TO FOCUS ON\n{body.selected_text.strip()}\n"
            if (body.selected_text or "").strip()
            else ""
        )
        messages = [
            {
                "role": "system",
                "content": (
                    "You are Wakil Canvas, editing an existing Markdown legal document like Gemini Canvas. "
                    "Apply the requested edits faithfully and return the COMPLETE updated document. "
                    "Never invent Nepalese statutory section numbers; use `search_nepal_law` if citing law. "
                    "Return ONLY a JSON object with keys: "
                    "`title` (string — keep existing unless asked to rename), "
                    "`change_summary` (1 concise sentence summarizing what changed), and "
                    "`content_markdown` (full updated Markdown document)."
                ),
            },
            {
                "role": "user",
                "content": (
                    f"### CURRENT TITLE\n{body.title.strip()}\n\n"
                    f"### CURRENT DOCUMENT (MARKDOWN)\n{body.content_markdown}"
                    f"{sel_block}\n\n"
                    f"### EDIT INSTRUCTION\n{combined_instruction}"
                ),
            },
        ]
        res = await pipeline.llm_router.complete_with_tools(
            messages,
            tool_executor=executor,
            tools=openai_tool_specs(include_rag=use_rag, include_web=False, include_memory=False)
            if use_rag
            else None,
            llm=body.llm,
            max_tokens=4096,
        )
        parsed = _extract_json_object(res.content)
        updated_md = str(parsed.get("content_markdown") or res.content or "").strip()
        if not updated_md:
            raise ValueError("Canvas edit returned empty content.")
        updated_title = str(parsed.get("title") or body.title).strip() or body.title
        change_summary = str(parsed.get("change_summary") or "Document updated.").strip()
        citations = [
            c.citation_label or c.act_name
            for c in state.citations
            if (c.citation_label or c.act_name)
        ]
        return CanvasEditResponse(
            title=updated_title[:160],
            content_markdown=updated_md,
            change_summary=change_summary[:300],
            citations=list(dict.fromkeys(citations))[:10],
            template_used=template_meta,
        )
    except (LLMConfigurationError, LLMProviderError) as exc:
        raise_for_llm_error(exc)
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc


@router.post("/documents/extract", response_model=DocumentExtractResponse)
async def extract_document(
    body: DocumentExtractRequest,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> DocumentExtractResponse:
    """Gemini-style multimodal document extraction (scanned PDFs, photos, Devanagari OCR, DOCX, text)."""
    att = body.attachment
    name = (att.name or "document").strip()
    mime = (att.mime_type or "application/octet-stream").strip().lower()
    try:
        raw_bytes = base64.b64decode(att.data)
    except Exception as exc:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid base64 attachment payload.",
        ) from exc

    extracted_text = ""
    binary_parts: list[dict[str, Any]] = []
    page_count = 1
    used_multimodal = False

    if mime == "application/pdf" or name.lower().endswith(".pdf"):
        try:
            import pypdf

            reader = pypdf.PdfReader(io.BytesIO(raw_bytes))
            page_count = max(1, len(reader.pages))
            pages = [(p.extract_text() or "").strip() for p in reader.pages[:20]]
            extracted_text = "\n\n".join(p for p in pages if p)
        except Exception:
            try:
                import fitz

                doc = fitz.open(stream=raw_bytes, filetype="pdf")
                page_count = max(1, len(doc))
                pages = [doc[i].get_text("text").strip() for i in range(min(len(doc), 20))]
                extracted_text = "\n\n".join(p for p in pages if p)
                doc.close()
            except Exception:
                extracted_text = ""
        # Use Gemini native multimodal PDF reading whenever scanned/sparse OR small enough to preserve tables/layout/Devanagari.
        avg_chars = len(extracted_text) / max(1, page_count)
        if len(raw_bytes) <= 12 * 1024 * 1024 and (avg_chars < 150 or not extracted_text.strip()):
            binary_parts.append({"mime_type": "application/pdf", "data": raw_bytes})
            used_multimodal = True
        elif len(raw_bytes) <= 6 * 1024 * 1024:
            binary_parts.append({"mime_type": "application/pdf", "data": raw_bytes})
            used_multimodal = True
    elif mime.startswith("image/") or name.lower().endswith((".png", ".jpg", ".jpeg", ".webp")):
        resolved_mime = mime if mime.startswith("image/") else "image/jpeg"
        binary_parts.append({"mime_type": resolved_mime, "data": raw_bytes})
        used_multimodal = True
    elif name.lower().endswith(".docx") or "wordprocessingml" in mime:
        extracted_text = extract_docx_text(raw_bytes, max_chars=24000)
    elif mime.startswith("text/") or name.lower().endswith((".txt", ".md", ".csv", ".json")):
        extracted_text = raw_bytes.decode("utf-8", errors="replace").strip()[:24000]

    if not extracted_text.strip() and not binary_parts:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Unsupported or unreadable document format: {name} ({mime}).",
        )

    user_instruction = (body.instruction or "").strip() or (
        "Extract the complete text faithfully (preserving headings, clauses, tables, numbers, "
        "dates, amounts, Nepali Devanagari script if present, and signatures), provide a concise "
        "summary, and list key structured fields (parties, dates, amounts, deadlines, references)."
    )
    user_msg: dict[str, Any] = {
        "role": "user",
        "content": (
            f"Attached document name: {name} ({mime})\n"
            f"Task: {user_instruction}\n\n"
            + (
                f"### PRE-EXTRACTED TEXT LAYER\n{extracted_text[:20000]}"
                if extracted_text.strip()
                else "(No embedded text layer — read directly from the attached image/PDF.)"
            )
        ),
    }
    if binary_parts:
        user_msg["_gemini_binary_parts"] = binary_parts

    messages = [
        {
            "role": "system",
            "content": (
                "You are Wakil Document Extractor, performing Gemini-quality OCR and structured "
                "extraction on legal and everyday documents (English & Nepali Devanagari). "
                "Never hallucinate illegible text — mark unclear text as `[unclear]`. "
                "Return ONLY a JSON object with keys: "
                "`title` (string), `doc_type` (agreement|notice|letter|receipt|id|certificate|petition|report|document), "
                "`language` (EN|NP), `summary` (1–3 concise sentences), "
                "`extracted_markdown` (clean faithful Markdown preserving structure/tables/clauses), "
                "and `key_fields` (array of `{label, value}` objects for real extracted metadata "
                "such as Parties, Date, Amount, Duration, Case/Ref No., Authority, Deadline — omit absent fields)."
            ),
        },
        user_msg,
    ]
    try:
        res = await pipeline.llm_router.complete_with_tools(
            messages,
            tool_executor=lambda _n, _a: _noop_tool(),
            tools=None,
            llm=body.llm,
            max_tokens=4096,
        )
        parsed = _extract_json_object(res.content)
        ext_md = str(parsed.get("extracted_markdown") or extracted_text or res.content).strip()
        raw_fields = parsed.get("key_fields")
        fields: list[ExtractedField] = []
        if isinstance(raw_fields, list):
            for entry in raw_fields[:18]:
                if isinstance(entry, dict) and entry.get("label") and entry.get("value"):
                    fields.append(
                        ExtractedField(
                            label=str(entry["label"]).strip()[:80],
                            value=str(entry["value"]).strip()[:300],
                        )
                    )
        return DocumentExtractResponse(
            title=str(parsed.get("title") or name).strip()[:160],
            doc_type=str(parsed.get("doc_type") or "document").strip().lower()[:48],
            language="NP" if str(parsed.get("language") or "").upper() == "NP" else "EN",
            summary=str(parsed.get("summary") or f"Extracted content from {name}.").strip()[:600],
            extracted_markdown=ext_md,
            key_fields=fields,
            page_count=page_count,
            used_multimodal_ocr=used_multimodal,
            can_open_in_canvas=True,
        )
    except (LLMConfigurationError, LLMProviderError) as exc:
        raise_for_llm_error(exc)


async def _noop_tool() -> dict[str, Any]:
    return {}
