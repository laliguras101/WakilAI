"""Live official Nepal `.gov.np` template search, safe download, and Markdown extraction."""

from __future__ import annotations

import hashlib
import io
import ipaddress
import logging
import re
import socket
import ssl
import urllib.parse
import urllib.request
from html import unescape
from pathlib import Path
from typing import Any, Optional

from app.templates.store import TemplateStore

logger = logging.getLogger(__name__)

_MAX_DOWNLOAD_BYTES = 20 * 1024 * 1024
_TIMEOUT_SECONDS = 20

_REPEALED_STATUTE_RULES: tuple[tuple[re.Pattern[str], str], ...] = (
    (
        re.compile(r"Contract\s+Act\s*,?\s*(?:2056|1999)|करार\s*ऐन\s*,?\s*(?:२०५६|2056)", re.I),
        "Repealed Contract Act 2056 detected — update governing law to Muluki Civil Code 2074 (Part 5, Chapter 1).",
    ),
    (
        re.compile(r"Muluki\s+Ain\s*,?\s*(?:2020|1963)|मुलुकी\s*ऐन\s*,?\s*(?:२०२०|2020)", re.I),
        "Legacy Muluki Ain 2020 detected — verify/update citations to Muluki Civil/Criminal Codes 2074.",
    ),
)

_PREETI_HINT_RE = re.compile(
    r"(?:g]kfn|lglit|sf]/|k\|lt|df}/|cf}/|cf]xf|bfdf|lbuf|kftf|gfb|;+ljwfg|h]kfn|lht|k|ltpQ|k|df)",
    re.I,
)


def detect_legacy_preeti(text: str) -> bool:
    """Detect likely Preeti / PCS Nepali legacy font-mapped ASCII text."""
    sample = (text or "")[:4000]
    if len(sample.strip()) < 60:
        return False
    devanagari = len(re.findall(r"[\u0900-\u097F]", sample))
    if devanagari >= 20:
        return False
    hits = len(_PREETI_HINT_RE.findall(sample))
    weird_punct = len(re.findall(r"[a-zA-Z][\|\]\[\\/;][a-zA-Z]", sample))
    return (hits >= 3) or (weird_punct >= 8)


def flag_repealed_statutes(text: str) -> list[str]:
    """Return warnings for repealed pre-2074 statutory citations inside a template."""
    warnings: list[str] = []
    for pattern, msg in _REPEALED_STATUTE_RULES:
        if pattern.search(text or ""):
            warnings.append(msg)
    return warnings
_GOV_DOMAINS = (
    "supremecourt.gov.np",
    "lawcommission.gov.np",
    "moljpa.gov.np",
    "moha.gov.np",
    "mofaga.gov.np",
    "giwmscdnone.gov.np",
    "ocr.gov.np",
    "ird.gov.np",
    "nic.gov.np",
    "nepalembassy.gov.np",
    "dolma.gov.np",
    "nepal.gov.np",
    "lumbini.gov.np",
    "bagmati.gov.np",
)
_CAPTCHA_MARKERS = ("recaptcha", "hcaptcha", "cf-challenge", "turnstile", "verify you are human")

_DOC_TYPE_HINTS: dict[str, tuple[str, str]] = {
    "agreement": ("agreement contract सम्झौता करार", "agreement"),
    "notice": ("notice सूचना म्याद", "notice"),
    "petition": ("firadpatra petition निवेदन फिरादपत्र प्रतिउत्तर", "petition"),
    "letter": ("application letter निवेदन अख्तियारीनामा", "letter"),
    "contract": ("contract employment nda करार सम्झौता", "contract"),
}


def _is_safe_public_url(url: str) -> bool:
    try:
        parsed = urllib.parse.urlparse(url)
    except Exception:
        return False
    if parsed.scheme not in ("http", "https") or not parsed.hostname:
        return False
    host = parsed.hostname.lower()
    if host in ("localhost", "127.0.0.1", "0.0.0.0") or host.endswith(".local"):
        return False
    try:
        ip = ipaddress.ip_address(host)
        if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved:
            return False
    except ValueError:
        try:
            for info in socket.getaddrinfo(host, None):
                ip_str = info[4][0]
                ip_obj = ipaddress.ip_address(ip_str)
                if ip_obj.is_private or ip_obj.is_loopback or ip_obj.is_link_local or ip_obj.is_reserved:
                    return False
        except Exception:
            return False
    return True


def _is_gov_np_url(url: str) -> bool:
    try:
        host = (urllib.parse.urlparse(url).hostname or "").lower()
    except Exception:
        return False
    return host.endswith(".gov.np") or any(host == d or host.endswith(f".{d}") for d in _GOV_DOMAINS)


def _infer_authority(url: str) -> str:
    host = (urllib.parse.urlparse(url).hostname or "").lower()
    if "supremecourt.gov.np" in host:
        return "Supreme Court of Nepal (supremecourt.gov.np)"
    if "lawcommission.gov.np" in host:
        return "Nepal Law Commission (lawcommission.gov.np)"
    if "moha.gov.np" in host:
        return "Ministry of Home Affairs / DAO (moha.gov.np)"
    if "mofaga.gov.np" in host:
        return "MoFAGA Model Law (mofaga.gov.np)"
    if "ird.gov.np" in host:
        return "Inland Revenue Department (ird.gov.np)"
    if "ocr.gov.np" in host:
        return "Office of Company Registrar (ocr.gov.np)"
    if "nic.gov.np" in host:
        return "National Information Commission (nic.gov.np)"
    if "nepalembassy.gov.np" in host:
        return "Embassy of Nepal (nepalembassy.gov.np)"
    return f"Official Portal ({host})" if host else "Official Nepal Portal"


def _infer_doc_type(title: str, url: str, fallback: str = "document") -> str:
    blob = f"{title} {url}".lower()
    if any(k in blob for k in ("notice", "सूचना", "termination", "vacate", "demand")):
        return "notice"
    if any(k in blob for k in ("firad", "petition", "फिराद", "प्रतिउत्तर", "उजुरी", "complaint", "मुद्दा")):
        return "petition"
    if any(k in blob for k in ("agreement", "lease", "rent", "सम्झौता", "बहाल", "तमसुक", "करार")):
        return "agreement"
    if any(k in blob for k in ("contract", "employment", "nda")):
        return "contract"
    if any(k in blob for k in ("letter", "application", "निवेदन", "अख्तियारी")):
        return "letter"
    return fallback if fallback and fallback != "all" else "document"


def _html_to_markdown(html_text: str) -> str:
    text = re.sub(r"<script[\s\S]*?</script>|<style[\s\S]*?</style>|<nav[\s\S]*?</nav>|<footer[\s\S]*?</footer>", " ", html_text, flags=re.I)
    text = re.sub(r"<h1[^>]*>([\s\S]*?)</h1>", r"\n# \1\n", text, flags=re.I)
    text = re.sub(r"<h2[^>]*>([\s\S]*?)</h2>", r"\n## \1\n", text, flags=re.I)
    text = re.sub(r"<h3[^>]*>([\s\S]*?)</h3>", r"\n### \1\n", text, flags=re.I)
    text = re.sub(r"<li[^>]*>", "\n- ", text, flags=re.I)
    text = re.sub(r"<(?:br|/p|/div|/tr|/h[1-6])[^>]*>", "\n", text, flags=re.I)
    text = re.sub(r"<[^>]+>", " ", text)
    text = unescape(text)
    lines = [re.sub(r"[ \t]+", " ", ln).strip() for ln in text.splitlines()]
    cleaned = [ln for ln in lines if ln]
    return "\n\n".join(cleaned)[:28000]


def _extract_pdf_markdown(raw: bytes) -> str:
    try:
        import pypdf

        reader = pypdf.PdfReader(io.BytesIO(raw))
        pages = [(p.extract_text() or "").strip() for p in reader.pages[:20]]
        txt = "\n\n".join(p for p in pages if p)
        if txt.strip():
            return txt[:28000]
    except Exception:
        pass
    try:
        import fitz  # PyMuPDF

        doc = fitz.open(stream=raw, filetype="pdf")
        pages = [doc[i].get_text("text").strip() for i in range(min(len(doc), 20))]
        doc.close()
        return "\n\n".join(p for p in pages if p)[:28000]
    except Exception:
        return ""


def _extract_docx_markdown(raw: bytes) -> str:
    from app.api.routes_canvas import extract_docx_text

    return extract_docx_text(raw, max_chars=28000)


def _normalize_public_url(url: str) -> str:
    """Normalize `..` segments and percent-encode non-ASCII Devanagari URL paths."""
    import posixpath

    parts = urllib.parse.urlsplit((url or "").strip())
    norm_path = posixpath.normpath(parts.path) if parts.path else ""
    if parts.path.endswith("/") and not norm_path.endswith("/"):
        norm_path += "/"
    safe_path = urllib.parse.quote(urllib.parse.unquote(norm_path), safe="/:@!$&'()*+,;=-._~")
    safe_query = urllib.parse.quote(urllib.parse.unquote(parts.query), safe="=&/:@!$'()*+,;?-._~")
    return urllib.parse.urlunsplit((parts.scheme, parts.netloc, safe_path, safe_query, ""))


def download_and_cache_template(
    store: TemplateStore,
    url: str,
    *,
    title: str = "",
    doc_type: str = "document",
    language: str = "auto",
    authority: str = "",
) -> dict[str, Any]:
    """Safely fetch an official `.gov.np` template (PDF/DOCX/HTML), parse, and cache it."""
    clean_url = _normalize_public_url(url)
    if not _is_safe_public_url(clean_url):
        raise ValueError("URL rejected by public-host safety check.")
    ctx = ssl.create_default_context()
    req = urllib.request.Request(
        clean_url,
        headers={"User-Agent": "Mozilla/5.0 WakilAI-TemplateFetcher/1.0"},
    )
    with urllib.request.urlopen(req, timeout=_TIMEOUT_SECONDS, context=ctx) as resp:
        ctype = (resp.headers.get("Content-Type") or "").lower()
        chunks: list[bytes] = []
        total = 0
        while True:
            buf = resp.read(65536)
            if not buf:
                break
            total += len(buf)
            if total > _MAX_DOWNLOAD_BYTES:
                raise ValueError("Official template file exceeds 12 MB limit.")
            chunks.append(buf)
        raw = b"".join(chunks)

    lower_url = clean_url.lower()
    ext = ".bin"
    extracted = ""
    if raw[:4] == b"%PDF":
        ext = ".pdf"
        extracted = _extract_pdf_markdown(raw)
    elif raw[:2] == b"PK" and ("wordprocessingml" in ctype or lower_url.endswith(".docx")):
        ext = ".docx"
        extracted = _extract_docx_markdown(raw)
    elif "html" in ctype or raw[:200].lstrip().lower().startswith((b"<!doctype", b"<html")):
        if lower_url.endswith((".pdf", ".docx", ".doc")):
            raise ValueError("Official URL returned an HTML error page instead of a document file.")
        ext = ".html"
        html_str = raw.decode("utf-8", errors="replace")
        if any(m in html_str.lower() for m in _CAPTCHA_MARKERS):
            raise ValueError("Target official portal returned a bot/CAPTCHA challenge; skipped.")
        extracted = _html_to_markdown(html_str)
    elif lower_url.endswith(".doc"):
        ext = ".doc"
        # Legacy binary .doc: save raw file for user download/reference with honest note.
        extracted = (
            f"# {title or 'Official Nepal Legal Form (.doc)'}\n\n"
            f"Official legacy Word (`.doc`) form downloaded from: {clean_url}\n\n"
            "*(Use the statutory blueprint in Canvas to draft in clean Markdown, or download the original `.doc` directly from the official portal.)*"
        )
    else:
        ext = ".txt"
        extracted = raw.decode("utf-8", errors="replace").strip()[:28000]

    if not extracted or len(extracted.strip()) < 40:
        raise ValueError("Could not extract readable text from official template.")

    warnings: list[str] = []
    if detect_legacy_preeti(extracted):
        warnings.append(
            "LEGACY FONT NOTICE: Original official file uses Preeti/PCS Nepali font encoding. "
            "Draft in clean Unicode Nepali using the governing 2074 Code provisions while keeping "
            "the cached original file for exact court layout reference."
        )
    warnings.extend(flag_repealed_statutes(extracted))
    if warnings:
        extracted = "\n".join(f"> **Note:** {w}" for w in warnings) + "\n\n" + extracted

    sha_short = hashlib.sha256(clean_url.encode("utf-8")).hexdigest()[:12]
    local_file = store.files_dir / f"gov_{sha_short}{ext}"
    local_file.write_bytes(raw)

    resolved_title = (title or Path(urllib.parse.unquote(urllib.parse.urlparse(clean_url).path)).stem or "Official Nepal Template").strip()
    resolved_lang = (
        language.upper()
        if language.upper() in ("EN", "NP")
        else ("NP" if re.search(r"[\u0900-\u097F]", extracted + resolved_title) else "EN")
    )
    resolved_type = _infer_doc_type(resolved_title, clean_url, fallback=doc_type)
    resolved_auth = authority or _infer_authority(clean_url)
    return store.upsert_template(
        slug=f"gov-{sha_short}",
        title=resolved_title[:200],
        doc_type=resolved_type,
        language=resolved_lang,
        authority=resolved_auth,
        source_url=clean_url,
        keywords=f"{resolved_title} {resolved_type} {resolved_auth} official gov.np",
        content_markdown=extracted,
        file_path=str(local_file),
        is_official_download=True,
    )


async def search_official_templates(
    store: TemplateStore,
    query: str,
    *,
    doc_type: Optional[str] = None,
    language: str = "auto",
    web_search: Any = None,
    max_local: int = 6,
    max_web: int = 6,
    auto_download_top: bool = False,
) -> dict[str, Any]:
    """Search local FTS5 template registry + live `.gov.np` official templates via SearXNG."""
    lang_filter = language.upper() if (language or "").upper() in ("EN", "NP") else None
    local_hits = store.search_local(query, doc_type=doc_type, language=lang_filter, limit=max_local)
    web_candidates: list[dict[str, Any]] = []
    downloaded: list[dict[str, Any]] = []

    if web_search is not None and (query or "").strip():
        hint = _DOC_TYPE_HINTS.get((doc_type or "").lower(), ("", ""))[0]
        search_q = f"{query.strip()} {hint} नमुना ढाँचा template format pdf OR docx site:gov.np".strip()
        try:
            resp = await web_search.search(
                query=search_q,
                max_results=max_web,
                nepal_legal_only=False,
                fetch_page_content=False,
            )
            seen: set[str] = {str(h.get("source_url") or "").lower() for h in local_hits}
            for hit in getattr(resp, "results", None) or []:
                url = str(getattr(hit, "url", "") or "").strip()
                title = str(getattr(hit, "title", "") or "").strip()
                snippet = str(getattr(hit, "snippet", "") or "").strip()
                if not url or url.lower() in seen or not _is_gov_np_url(url):
                    continue
                seen.add(url.lower())
                entry = {
                    "title": title[:180],
                    "url": url,
                    "snippet": snippet[:300],
                    "authority": _infer_authority(url),
                    "doc_type": _infer_doc_type(title, url, fallback=doc_type or "document"),
                    "is_downloadable_file": bool(re.search(r"\.(?:pdf|docx?|rtf)(?:\?|$)", url, re.I)),
                }
                web_candidates.append(entry)
        except Exception as exc:
            logger.debug("Live official template search failed: %s", exc)

    if auto_download_top and web_candidates:
        import asyncio

        for cand in web_candidates[:2]:
            if cand["url"].lower().endswith((".pdf", ".docx")):
                try:
                    cached = await asyncio.to_thread(
                        download_and_cache_template,
                        store,
                        cand["url"],
                        title=cand["title"],
                        doc_type=cand["doc_type"],
                        language=language,
                        authority=cand["authority"],
                    )
                    downloaded.append(cached)
                    local_hits.insert(0, cached)
                    break
                except Exception as exc:
                    logger.debug("Auto-download skipped for %s: %s", cand["url"], exc)

    return {
        "local_templates": local_hits[:max_local],
        "official_web_results": web_candidates[:max_web],
        "auto_downloaded": downloaded,
    }


def seed_official_gov_templates(store: TemplateStore, *, max_downloads: int = 12) -> dict[str, Any]:
    """Scrape direct downloadable official forms from `supremecourt.gov.np/web/dcform`."""
    saved: list[dict[str, Any]] = []
    skipped: list[str] = []
    index_url = "https://supremecourt.gov.np/web/dcform"
    try:
        ctx = ssl.create_default_context()
        req = urllib.request.Request(index_url, headers={"User-Agent": "Mozilla/5.0 WakilAI-TemplateFetcher/1.0"})
        with urllib.request.urlopen(req, timeout=_TIMEOUT_SECONDS, context=ctx) as resp:
            html_str = resp.read().decode("utf-8", errors="replace")
    except Exception as exc:
        return {"downloaded": 0, "skipped": [f"{index_url}: {exc}"], "templates": []}

    links = re.findall(r'<a[^>]+href=["\']([^"\']+)["\'][^>]*>([\s\S]*?)</a>', html_str, re.I)
    seen: set[str] = set()
    for href, label in links:
        if len(saved) >= max_downloads:
            break
        clean_lbl = re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", unescape(label))).strip()
        if not clean_lbl or len(clean_lbl) < 4:
            continue
        abs_url = urllib.parse.urljoin(index_url, unescape(href))
        if not re.search(r"\.(?:pdf|docx?)(?:\?|$)", abs_url, re.I):
            continue
        if abs_url in seen or not _is_gov_np_url(abs_url):
            continue
        seen.add(abs_url)
        try:
            tpl = download_and_cache_template(
                store,
                abs_url,
                title=clean_lbl,
                doc_type="petition",
                language="NP",
                authority="Supreme Court / District Court of Nepal (supremecourt.gov.np)",
            )
            saved.append({"id": tpl["id"], "title": tpl["title"], "url": abs_url})
        except Exception as exc:
            skipped.append(f"{clean_lbl[:40]}: {exc}")
    return {"downloaded": len(saved), "skipped": skipped[:10], "templates": saved}
