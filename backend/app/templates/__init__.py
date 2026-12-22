"""Official Nepal legal document template catalog, FTS5 cache, and .gov.np downloader."""

from app.templates.fetcher import (
    download_and_cache_template,
    search_official_templates,
    seed_official_gov_templates,
)
from app.templates.store import TemplateStore

__all__ = [
    "TemplateStore",
    "download_and_cache_template",
    "search_official_templates",
    "seed_official_gov_templates",
]
