"""Ingest all FREE direct official `.gov.np` templates from the Master Directory Sheet.

Strictly skips login-gated, subscription, or paid sources (Scribd, Kanooni Sewa,
Lekhapadhi Hub, printed books). Preserves original `.docx`/`.pdf` bytes locally,
detects legacy Preeti fonts, and flags repealed pre-2074 citations (e.g.
Contract Act 2056).
"""

from __future__ import annotations

import re
import ssl
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from app.templates.fetcher import (
    _CAPTCHA_MARKERS,
    _infer_authority,
    _infer_doc_type,
    _normalize_public_url,
    download_and_cache_template,
)
from app.templates.store import TemplateStore

# Direct free official .gov.np files from the user's Master Directory Google Sheet.
DIRECT_OFFICIAL_FILES: tuple[tuple[str, str, str, str], ...] = (
    (
        "Form 16: Free Legal Aid (फाराम न १६ निःशुल्क कानूनी सहायता)",
        "https://supremecourt.gov.np/a2jc/public/assests/template/revised_templete/%E0%A4%9C%E0%A4%BF%E0%A4%B2%E0%A5%8D%E0%A4%B2%E0%A4%BE%20%E0%A4%85%E0%A4%A6%E0%A4%BE%E0%A4%B2%E0%A4%A4-new%20Final/%E0%A4%AB%E0%A4%BE%E0%A4%B0%E0%A4%BE%E0%A4%AE%20%E0%A4%A8%20%E0%A5%A7%E0%A5%AC%20%E0%A4%A8%E0%A4%BF%E0%A4%83%E0%A4%B6%E0%A5%81%E0%A4%B2%E0%A5%8D%E0%A4%95%20%E0%A4%95%E0%A4%BE%E0%A4%A8%E0%A5%82%E0%A4%A8%E0%A5%80%20%E0%A4%B8%E0%A4%B9%E0%A4%BE%E0%A4%AF%E0%A4%A4%E0%A4%BE%20%E0%A4%89%E0%A4%AA%E0%A4%B2%E0%A4%AC%E0%A5%8D%E0%A4%A7%20%E0%A4%97%E0%A4%B0%E0%A4%BE%E0%A4%88%20%E0%A4%AA%E0%A4%BE%E0%A4%8A%E0%A4%81.docx",
        "petition",
        "Supreme Court of Nepal (A2JC)",
    ),
    (
        "Form 39: Appointment of Guardian (फाराम न ३९ संरक्षक नियुक्ति)",
        "https://supremecourt.gov.np/a2jc/public/assests/template/revised_templete/%E0%A4%9C%E0%A4%BF%E0%A4%B2%E0%A5%8D%E0%A4%B2%E0%A4%BE%20%E0%A4%85%E0%A4%A6%E0%A4%BE%E0%A4%B2%E0%A4%A4-new%20Final/%E0%A4%AB%E0%A4%BE%E0%A4%B0%E0%A4%BE%E0%A4%AE%20%E0%A4%A8%20%E0%A5%A9%E0%A5%AF%20%E0%A4%B8%E0%A4%82%E0%A4%B0%E0%A4%95%E0%A5%8D%E0%A4%B7%E0%A4%95%20%E0%A4%A8%E0%A4%BF%E0%A4%AF%E0%A4%95%E0%A5%8D%E0%A4%A4%E0%A4%BF%20%E0%A4%97%E0%A4%B0%E0%A4%BF%E0%A4%AA%E0%A4%BE%E0%A4%89%E0%A4%81.docx",
        "petition",
        "Supreme Court of Nepal (A2JC)",
    ),
    (
        "Schedule 5 Police Complaint Form (अनुसूची–५ जाहेरी दरखास्त)",
        "https://daorasuwa.moha.gov.np/assets/120/M_%E0%A4%9C%E0%A4%BE%E0%A4%B9%E0%A5%87%E0%A4%B0%E0%A5%80_%E0%A4%A6%E0%A4%B0%E0%A4%96%E0%A4%BE%E0%A4%B8%E0%A5%8D%E0%A4%A4_%E0%A4%AE%E0%A5%81%E0%A4%A6%E0%A5%8D%E0%A4%A6%E0%A4%BE.pdf/file",
        "petition",
        "DAO Rasuwa (MoHA) — Schedule 5 FIR",
    ),
    (
        "Company Directives, 2072 with 2nd Amendment (कम्पनी निर्देशिका, २०७२)",
        "https://giwmscdnone.gov.np/media/pdf_upload/%E0%A4%95%E0%A4%AE%E0%A5%8D%E0%A4%AA%E0%A4%A8%E0%A5%80%20%E0%A4%A8%E0%A4%BF%E0%A4%B0%E0%A5%8D%E0%A4%A6%E0%A5%87%E0%A4%B6%E0%A4%BF%E0%A4%95%E0%A4%BE%20%E0%A5%A8%E0%A5%A6%E0%A5%AD%E0%A5%A8%20%E0%A4%A6%E0%A5%8B%E0%A4%B8%E0%A5%8D%E0%A4%B0%E0%A5%8B%20%E0%A4%B8%E0%A4%82%E0%A4%B8%E0%A5%8B%E0%A4%A7%E0%A4%A8%20%E0%A4%B8%E0%A4%AE%E0%A5%87%E0%A4%A4_9tspn6a.pdf",
        "document",
        "Office of the Company Registrar (ocr.gov.np)",
    ),
    (
        "House/Land Rental Tax Management Procedure, 2080 (Lalitpur MC)",
        "https://lmc.gov.np/wp-content/uploads/2025/06/%E0%A4%98%E0%A4%B0-%E0%A4%9C%E0%A4%97%E0%A5%8D%E0%A4%97%E0%A4%BE-%E0%A4%AC%E0%A4%B9%E0%A4%BE%E0%A4%B2-%E0%A4%95%E0%A4%B0-%E0%A4%B5%E0%A5%8D%E0%A4%AF%E0%A4%AC%E0%A4%B8%E0%A5%8D%E0%A4%A5%E0%A4%BE%E0%A4%AA%E0%A4%A8-%E0%A4%95%E0%A4%BE%E0%A4%B0%E0%A5%8D%E0%A4%AF%E0%A4%B5%E0%A4%BF%E0%A4%A7%E0%A4%BF-%E0%A5%A8%E0%A5%A6%E0%A5%AE%E0%A5%A6.pdf",
        "agreement",
        "Lalitpur Metropolitan City (lmc.gov.np)",
    ),
    (
        "NGO Registration Process & Statute Sample (संस्था दर्ता र विधान नमुना)",
        "https://daosiraha.moha.gov.np/assets/51/%E0%A4%B8%E0%A4%82%E0%A4%B8%E0%A5%8D%E0%A4%A5%E0%A4%BE%E0%A4%A6%E0%A4%B0%E0%A5%8D%E0%A4%A4%E0%A4%BE%E0%A4%95%E0%A5%8B_%E0%A4%AA%E0%A5%8D%E0%A4%B0%E0%A4%95%E0%A5%83%E0%A4%AF%E0%A4%BE_%E0%A4%B0_%E0%A4%B5%E0%A4%BF%E0%A4%A7%E0%A4%BE%E0%A4%A8%E0%A4%95%E0%A5%8B_%E0%A4%A8%E0%A4%AE%E0%A5%81%E0%A4%A8%E0%A4%BE.pdf/file",
        "document",
        "DAO Siraha (MoHA)",
    ),
    (
        "Land Survey Rules, 2058 (जग्गा नाप जाँच नियमावली, २०५८)",
        "https://giwmscdnone.gov.np/media/files/%E0%A4%9C%E0%A4%97%E0%A5%8D%E0%A4%97%E0%A4%BE%20(%E0%A4%A8%E0%A4%BE%E0%A4%AA%20%E0%A4%9C%E0%A4%BE%E0%A4%81%E0%A4%9A)%20%E0%A4%A8%E0%A4%BF%E0%A4%AF%E0%A4%AE%E0%A4%BE%E0%A4%B5%E0%A4%B2%E0%A5%80%2C%20%E0%A5%A8%E0%A5%A6%E0%A5%AB%E0%A5%AE_rzlz4ig.pdf",
        "document",
        "Government of Nepal (Land Survey Rules)",
    ),
    (
        "Legal Drafting Curriculum LED 210 (Grade 11-12)",
        "https://giwmscdnone.gov.np/media/pdf_upload/Secondary%20Education%20Curriculum%2C2076%20Grade%2011-12%20Part%203%20(Optional%20Subject)_va9njcf.pdf",
        "document",
        "CDC Nepal",
    ),
)

OFFICIAL_PORTALS: tuple[tuple[str, str, int], ...] = (
    ("https://supremecourt.gov.np/a2jc/page/dcform", "Supreme Court of Nepal (A2JC)", 75),
    ("https://ocr.gov.np/pages/annex/", "Office of the Company Registrar (ocr.gov.np)", 35),
    ("https://dofe.gov.np/content/182/complaint-application/", "Dept. of Foreign Employment (dofe.gov.np)", 6),
    ("https://dofe.gov.np/content/132/complaint-petition/", "Dept. of Foreign Employment (dofe.gov.np)", 6),
    ("https://kathmandu.gov.np/contents/downloads/downloads-application", "Kathmandu Metropolitan City (kathmandu.gov.np)", 15),
    ("https://kathmandu.gov.np/np/notices/houseland-restitution-agreement-form", "Kathmandu Metropolitan City (kathmandu.gov.np)", 6),
    ("https://daokathmandu.moha.gov.np/post/bidhan-format-reg-renew-etc-checklist-sanstha-section", "DAO Kathmandu (MoHA)", 6),
    ("https://daobhaktapur.moha.gov.np/post/minor-identity-form", "DAO Bhaktapur (MoHA)", 6),
)


def _fetch_html(url: str, ctx: ssl.SSLContext) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 WakilAI-MasterTemplateSeeder/1.0"})
    with urllib.request.urlopen(req, timeout=18, context=ctx) as resp:
        return resp.read().decode("utf-8", errors="replace")


def _extract_file_links(html_text: str, base_url: str) -> list[tuple[str, str]]:
    links: list[tuple[str, str]] = []
    seen: set[str] = set()
    for href, raw_label in re.findall(r'<a[^>]+href=["\']([^"\']+)["\'][^>]*>([\s\S]*?)</a>', html_text, flags=re.I):
        full = urllib.parse.urljoin(base_url, href.strip())
        low = full.lower()
        if not any(ext in low for ext in (".pdf", ".docx", ".doc")):
            continue
        if ".doc" not in low and ".pdf" not in low:
            continue
        host = (urllib.parse.urlparse(full).hostname or "").lower()
        if not host.endswith(".gov.np"):
            continue
        norm = _normalize_public_url(full)
        if norm.lower() in seen:
            continue
        seen.add(norm.lower())
        label = re.sub(r"<[^>]+>", " ", raw_label)
        label = re.sub(r"\s+", " ", label).strip()
        if not label or len(label) < 3 or label.lower() in ("download", "डाउनलोड", "click here"):
            label = Path(urllib.parse.unquote(urllib.parse.urlparse(norm).path)).stem.replace("_", " ").replace("-", " ")
        links.append((label[:180], norm))
    return links


def main() -> int:
    store = TemplateStore(
        db_path=BACKEND_DIR / "data" / "templates.db",
        files_dir=BACKEND_DIR / "data" / "templates_files",
    )
    existing_urls = {
        str(t.get("source_url") or "").strip().lower()
        for t in store.list_templates(limit=500)
        if t.get("source_url")
    }
    print(f"Starting count={store.count()} (cached urls={len(existing_urls)})", flush=True)
    ctx = ssl.create_default_context()

    saved = 0
    skipped = 0
    errors = 0

    # 1. Direct official files from Master Directory Sheet.
    for title, url, dtype, auth in DIRECT_OFFICIAL_FILES:
        norm = _normalize_public_url(url)
        if norm.lower() in existing_urls:
            skipped += 1
            continue
        try:
            rec = download_and_cache_template(store, norm, title=title, doc_type=dtype, authority=auth)
            existing_urls.add(norm.lower())
            saved += 1
            print(f"  [DIRECT {saved:2d}] {rec['title'][:72]}", flush=True)
        except Exception as exc:
            errors += 1
            print(f"  [WARN direct] {title[:45]} -> {type(exc).__name__}: {str(exc)[:80]}", flush=True)
        time.sleep(0.2)

    # 2. Discover & download all free official .docx/.pdf links from each .gov.np portal.
    for portal_url, auth, max_links in OFFICIAL_PORTALS:
        try:
            html_str = _fetch_html(portal_url, ctx)
            if any(m in html_str.lower() for m in _CAPTCHA_MARKERS):
                print(f"  [CAPTCHA] skipped {portal_url}", flush=True)
                continue
            links = _extract_file_links(html_str, portal_url)
            print(f"Portal {portal_url}: found {len(links)} .gov.np file link(s) (cap={max_links})", flush=True)
        except Exception as exc:
            errors += 1
            print(f"  [WARN portal] {portal_url} -> {type(exc).__name__}: {str(exc)[:80]}", flush=True)
            continue

        portal_saved = 0
        for label, link_url in links[:max_links]:
            if link_url.lower() in existing_urls:
                skipped += 1
                continue
            try:
                dtype = _infer_doc_type(label, link_url)
                download_and_cache_template(
                    store,
                    link_url,
                    title=label,
                    doc_type=dtype,
                    authority=auth or _infer_authority(link_url),
                )
                existing_urls.add(link_url.lower())
                saved += 1
                portal_saved += 1
                if portal_saved <= 3 or portal_saved % 10 == 0:
                    print(f"    [+{saved:3d}] {label[:70]}", flush=True)
            except Exception:
                errors += 1
            time.sleep(0.15)

    total = store.count()
    store.close()
    print(f"DONE: saved={saved} skipped={skipped} errors={errors} total_templates={total}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
