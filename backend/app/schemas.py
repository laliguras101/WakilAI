"""Pydantic v2 request, response, and domain schemas for WakilAI backend."""

from __future__ import annotations

from datetime import datetime, timezone
from enum import Enum
from typing import Any, Literal, Optional, Union

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


class CategoryEnum(str, Enum):
    """Statutory and legal knowledge corpus categories."""

    CONSTITUTION = "CONSTITUTION"
    CODES = "CODES"
    NKP = "NKP"
    DIRECTIVES = "DIRECTIVES"
    WEB = "WEB"
    OTHER = "OTHER"


class WebSearchMode(str, Enum):
    """Controls when live web search supplements static legal RAG retrieval."""

    OFF = "off"
    AUTO = "auto"
    ALWAYS = "always"


class LLMOverride(BaseModel):
    """Per-request override for AI provider, model, custom endpoint, or generation params."""

    provider: Optional[str] = Field(
        default=None,
        description="LLM provider: auto, kilo, gemini, or openai_compatible.",
    )
    model: Optional[str] = Field(
        default=None,
        description="Model identifier (e.g., kilo-auto/free, gemini-2.5-flash, llama3.2).",
    )
    base_url: Optional[str] = Field(
        default=None,
        description="Optional OpenAI-compatible base URL override.",
    )
    api_key: Optional[str] = Field(
        default=None,
        description="Optional caller-supplied API key (never logged or returned).",
    )
    temperature: Optional[float] = Field(
        default=None,
        ge=0.0,
        le=2.0,
        description="Sampling temperature override.",
    )
    max_tokens: Optional[int] = Field(
        default=None,
        ge=1,
        le=128000,
        description="Maximum generated tokens override.",
    )


class CorpusDocumentMeta(BaseModel):
    """Metadata record persisted in `corpus_manifest.json` for each ingested document."""

    doc_id: str = Field(..., description="Deterministic or UUID document identifier.")
    title: str = Field(..., description="Display title of the statutory document.")
    act_name: Optional[str] = Field(
        default=None,
        description="Normalized statute or act name used for legal citations.",
    )
    category: CategoryEnum = Field(
        default=CategoryEnum.OTHER,
        description="Legal corpus classification category.",
    )
    language: str = Field(
        default="EN",
        description="Primary document language: EN, NE, or BILINGUAL.",
    )
    file_name: Optional[str] = Field(default=None, description="Original filename.")
    source_path: Optional[str] = Field(default=None, description="Local filesystem source path.")
    source_url: Optional[str] = Field(default=None, description="Remote origin URL if fetched from web.")
    sha256: str = Field(default="", description="SHA-256 content digest for deduplication.")
    file_size_bytes: int = Field(default=0, ge=0, description="Source byte size.")
    page_count: int = Field(default=0, ge=0, description="Extracted page count.")
    chunks_count: int = Field(default=0, ge=0, description="Indexed chunk count.")
    status: str = Field(default="INDEXED", description="Current indexing status.")
    ingested_at: datetime = Field(
        default_factory=lambda: datetime.now(timezone.utc),
        description="UTC timestamp when document was indexed.",
    )
    metadata: dict[str, Any] = Field(
        default_factory=dict,
        description="Additional source-specific metadata.",
    )


class IngestResponse(BaseModel):
    """Unified response returned by file, path, URL, bootstrap, and reindex operations."""

    status: str = Field(default="ok", description="Operation status (`indexed`, `skipped_duplicate`, `ok`, `error`).")
    doc_id: Optional[str] = Field(default=None, description="Primary ingested document ID.")
    title: Optional[str] = Field(default=None, description="Primary ingested document title.")
    chunks_indexed: int = Field(default=0, ge=0, description="Total chunks written to Qdrant and BM25.")
    deduplicated: bool = Field(
        default=False,
        description="True when identical SHA-256 content already existed in the corpus.",
    )
    document: Optional[CorpusDocumentMeta] = Field(
        default=None,
        description="Metadata of the ingested document for single-item requests.",
    )
    documents: list[CorpusDocumentMeta] = Field(
        default_factory=list,
        description="Metadata list when ingesting multiple files or bootstrapping corpus.",
    )
    message: str = Field(default="", description="Human-readable summary of ingestion outcome.")
    errors: list[str] = Field(
        default_factory=list,
        description="Non-fatal warnings or per-file errors encountered during batch ingestion.",
    )


class IngestPathRequest(BaseModel):
    """Request body for ingesting a local file or directory path."""

    path: str = Field(..., min_length=1, description="Local file or directory path to ingest.")
    category: CategoryEnum = Field(
        default=CategoryEnum.OTHER,
        description="Category assigned to ingested documents.",
    )
    act_name: Optional[str] = Field(default=None, description="Optional act/statute name override.")
    language: Optional[str] = Field(default=None, description="Optional language override (`EN`, `NE`, `BILINGUAL`).")
    recursive: bool = Field(default=True, description="Traverse subdirectories when path is a directory.")
    force_reindex: bool = Field(default=False, description="Re-ingest even if SHA-256 hash matches manifest.")


class IngestUrlRequest(BaseModel):
    """Request body for fetching and ingesting a statutory document from a URL."""

    url: str = Field(..., min_length=1, description="HTTP/HTTPS URL pointing to a PDF, HTML, or text statute.")
    title: Optional[str] = Field(default=None, description="Optional document title override.")
    act_name: Optional[str] = Field(default=None, description="Optional act/statute name override.")
    category: CategoryEnum = Field(
        default=CategoryEnum.OTHER,
        description="Category assigned to the fetched document.",
    )
    language: Optional[str] = Field(default=None, description="Optional language override (`EN`, `NE`, `BILINGUAL`).")
    force_reindex: bool = Field(default=False, description="Re-ingest even if SHA-256 hash matches manifest.")


class SearchFilter(BaseModel):
    """Metadata filters applied across both Qdrant vector search and BM25 lexical search."""

    category: Optional[CategoryEnum] = Field(default=None, description="Single category filter.")
    categories: Optional[list[CategoryEnum]] = Field(
        default=None,
        description="Optional list of allowed categories.",
    )
    act_name: Optional[str] = Field(default=None, description="Filter by statute/act name.")
    doc_id: Optional[str] = Field(default=None, description="Restrict search to a specific document ID.")
    language: Optional[str] = Field(default=None, description="Filter by language (`EN`, `NE`, `BILINGUAL`).")
    section_num: Optional[str] = Field(
        default=None,
        description="Normalized ASCII section/article number (e.g., `391`).",
    )


class SupremeCourtPrecedentNote(BaseModel):
    """Supreme Court (NKP) precedent interpreting a statutory section (`US-32`)."""

    decision_number: str = Field(
        ...,
        min_length=1,
        description="NKP decision identifier, e.g. `NKP 2078 Decision #10245`.",
    )
    bench_type: str = Field(
        default="",
        description="Deciding bench (`Full Bench`, `Division Bench`, `Single Bench`, ...).",
    )
    summary_en: str = Field(
        default="",
        description="English summary of how the precedent interprets the linked section.",
    )
    summary_np: str = Field(
        default="",
        description="Nepali summary of the precedent holding, when available.",
    )
    citation_label: str = Field(
        default="",
        description="Citation label of the NKP source chunk, when available.",
    )
    linked_act_name: str = Field(
        default="",
        description="Act name of the statutory section this precedent interprets.",
    )
    linked_section_num: str = Field(
        default="",
        description="Normalized section number (*Dafa*) this precedent interprets.",
    )

    @field_validator(
        "decision_number",
        "bench_type",
        "summary_en",
        "summary_np",
        "citation_label",
        "linked_act_name",
        "linked_section_num",
        mode="before",
    )
    @classmethod
    def _strip_note_text(cls, value: Any) -> Any:
        if isinstance(value, str):
            return value.strip()
        return value


class RetrievedChunk(BaseModel):
    """A statutory chunk returned by hybrid Qdrant + BM25 retrieval."""

    chunk_id: str = Field(..., description="Deterministic chunk UUID string.")
    doc_id: str = Field(..., description="Parent document ID.")
    text: str = Field(..., description="Extracted statutory text chunk.")
    act_name: str = Field(default="", description="Name of the act or legal source.")
    category: CategoryEnum = Field(default=CategoryEnum.OTHER, description="Document category.")
    language: str = Field(default="EN", description="Chunk language (`EN`, `NE`, `BILINGUAL`).")
    section_num: Optional[str] = Field(
        default=None,
        description="Normalized ASCII article/section/rule number if detected.",
    )
    section_title: Optional[str] = Field(
        default=None,
        description="Detected section or article heading.",
    )
    citation_label: str = Field(
        default="",
        description="Formatted legal citation string, e.g., `Muluki Civil Code 2074, Sec. 391`.",
    )
    page_start: Optional[int] = Field(default=None, description="Starting 1-based page number.")
    page_end: Optional[int] = Field(default=None, description="Ending 1-based page number.")
    chunk_index: int = Field(default=0, ge=0, description="Zero-based chunk order within parent document.")
    source_path: Optional[str] = Field(default=None, description="Origin local file path.")
    source_url: Optional[str] = Field(default=None, description="Origin source URL.")
    score: float = Field(default=0.0, description="Final fused relevance score (RRF).")
    dense_score: Optional[float] = Field(default=None, description="Raw Qdrant dense similarity score.")
    bm25_score: Optional[float] = Field(default=None, description="Raw BM25 lexical score.")
    retrieval_sources: list[str] = Field(
        default_factory=list,
        description="Signals contributing to this hit (e.g., `dense`, `bm25`, `section_exact`).",
    )
    metadata: dict[str, Any] = Field(
        default_factory=dict,
        description="Additional payload metadata.",
    )
    precedent_notes: list[SupremeCourtPrecedentNote] = Field(
        default_factory=list,
        description="Linked NKP Supreme Court precedent notes interpreting this "
        "section (`US-32`); empty when no precedent demonstrably links to it.",
    )


class WebSearchResult(BaseModel):
    """A live web search hit returned by Tavily or DuckDuckGo."""

    title: str = Field(..., description="Result page title.")
    url: str = Field(..., description="Result URL.")
    snippet: str = Field(default="", description="Relevant text excerpt from search provider.")
    content: Optional[str] = Field(
        default=None,
        description="Optional full extracted text when page fetching is enabled.",
    )
    source: str = Field(default="web", description="Search provider name (`tavily`, `ddgs`, `direct`).")
    domain: Optional[str] = Field(default=None, description="Hostname of the result URL.")
    published_date: Optional[str] = Field(default=None, description="Published timestamp if provided.")
    score: Optional[float] = Field(default=None, description="Provider relevance score if available.")


class RAGSearchRequest(BaseModel):
    """Request body for standalone hybrid vector + BM25 statutory retrieval."""

    query: str = Field(..., min_length=1, description="English, Nepali, or Nepglish legal query.")
    top_k: int = Field(default=6, ge=1, le=50, description="Maximum number of fused chunks to return.")
    filters: Optional[SearchFilter] = Field(default=None, description="Optional metadata filters.")
    use_dense: bool = Field(default=True, description="Include Qdrant dense vector retrieval.")
    use_bm25: bool = Field(default=True, description="Include BM25 lexical retrieval.")
    min_score: Optional[float] = Field(default=None, description="Optional minimum fused score threshold.")


class RAGSearchResponse(BaseModel):
    """Response from hybrid RAG retrieval."""

    query: str = Field(..., description="Original query string.")
    expanded_tokens: list[str] = Field(
        default_factory=list,
        description="Normalized and Nepglish-expanded query tokens used for lexical search.",
    )
    results: list[RetrievedChunk] = Field(default_factory=list, description="Ranked retrieved statutory chunks.")
    total_results: int = Field(default=0, ge=0, description="Count of returned chunks.")
    embedding_provider: Optional[str] = Field(default=None, description="Active dense embedding backend.")
    latency_ms: Optional[float] = Field(default=None, description="Retrieval execution time in milliseconds.")


class WebSearchRequest(BaseModel):
    """Request body for standalone live Nepal legal web search."""

    query: str = Field(..., min_length=1, description="Web search query.")
    max_results: int = Field(default=5, ge=1, le=20, description="Maximum number of web results.")
    nepal_legal_only: bool = Field(
        default=True,
        description="Prioritize authoritative Nepal legal portals when true.",
    )
    include_domains: Optional[list[str]] = Field(
        default=None,
        description="Explicit domain allowlist override.",
    )
    fetch_page_content: bool = Field(
        default=False,
        description="Fetch and extract clean page text for top results.",
    )


class WebSearchResponse(BaseModel):
    """Response from live web search."""

    query: str = Field(..., description="Executed search query.")
    provider: str = Field(default="none", description="Provider used (`tavily`, `ddgs`, or `none`).")
    results: list[WebSearchResult] = Field(default_factory=list, description="Returned web search hits.")
    total_results: int = Field(default=0, ge=0, description="Count of returned web results.")
    latency_ms: Optional[float] = Field(default=None, description="Search execution time in milliseconds.")
    error: Optional[str] = Field(default=None, description="Non-fatal provider error notice if search degraded.")


class ChatMessageItem(BaseModel):
    """Single conversation turn passed in chat history."""

    role: Literal["system", "user", "assistant"] = Field(..., description="Message speaker role.")
    content: str = Field(..., description="Message text content.")


class ChatRequest(BaseModel):
    """Native WakilAI legal chat request supporting hybrid RAG, web search, and any LLM."""

    query: str = Field(..., min_length=1, description="User legal question in English, Nepali, or Nepglish.")
    history: list[ChatMessageItem] = Field(
        default_factory=list,
        description="Prior conversation turns.",
    )
    language: Literal["auto", "EN", "NP"] = Field(
        default="auto",
        description="Preferred response language (`auto` matches query language).",
    )
    top_k: int = Field(default=6, ge=1, le=30, description="Number of statutory chunks to retrieve.")
    filters: Optional[SearchFilter] = Field(default=None, description="Optional RAG corpus metadata filters.")
    use_rag: bool = Field(default=True, description="Enable hybrid Qdrant + BM25 retrieval.")
    web_search: WebSearchMode = Field(
        default=WebSearchMode.AUTO,
        description="Live web search policy: `off`, `auto`, or `always`.",
    )
    web_max_results: int = Field(default=4, ge=1, le=15, description="Max live web results when web search runs.")
    nepal_legal_web_only: bool = Field(
        default=True,
        description="Bias live web search toward official Nepal legal sources.",
    )
    llm: Optional[LLMOverride] = Field(
        default=None,
        description="Optional per-request LLM provider, model, URL, or API key override.",
    )
    input_modality: Literal["text", "mic_dictation", "live_voice"] = Field(
        default="text",
        description="Client prompt input modality: `text`, `mic_dictation`, or `live_voice`.",
    )
    stream: bool = Field(default=False, description="Whether streaming SSE is requested.")


_DEVANAGARI_DIGITS_MAP = str.maketrans("०१२३४५६७८९", "0123456789")


class StatutoryTakeaway(BaseModel):
    """Numbered statutory takeaway card extracted from a grounded legal answer (`US-25`)."""

    index: int = Field(..., ge=1, description="1-based sequential order of the takeaway.")
    code: str = Field(
        default="",
        description="Zero-padded two-digit takeaway code (`'01'`, `'02'`, ...).",
    )
    title: str = Field(..., min_length=1, description="Short scannable statutory mandate headline.")
    summary: str = Field(..., min_length=1, description="Concise grounded explanation of the rule.")
    citation: Optional[str] = Field(
        default=None,
        description="Grounded statutory or web citation label if verified.",
    )
    highlight_tag: Optional[str] = Field(
        default=None,
        description="Key statutory window, notice period, or monetary threshold (e.g. `'35-day notice'`, `'15-day cure window'`, `'NPR 20,000'`, `'३५ दिन'`).",
    )

    @field_validator("title", "summary", mode="before")
    @classmethod
    def _strip_required_text(cls, value: Any) -> Any:
        if isinstance(value, str):
            return value.strip()
        return value

    @field_validator("citation", "highlight_tag", mode="before")
    @classmethod
    def _normalize_optional_text(cls, value: Any) -> Any:
        if value is None:
            return None
        if isinstance(value, str):
            stripped = value.strip()
            return stripped or None
        return value

    @field_validator("code", mode="before")
    @classmethod
    def _normalize_code_input(cls, value: Any) -> str:
        if value is None:
            return ""
        if isinstance(value, int) and not isinstance(value, bool):
            if value < 1:
                raise ValueError("code must represent a positive takeaway index >= 1")
            return f"{value:02d}"
        if isinstance(value, str):
            stripped = value.strip().translate(_DEVANAGARI_DIGITS_MAP)
            if not stripped:
                return ""
            if not stripped.isdigit() or int(stripped) < 1:
                raise ValueError("code must be a zero-padded numeric string such as '01'")
            return f"{int(stripped):02d}"
        raise ValueError("code must be a zero-padded numeric string such as '01'")

    @model_validator(mode="after")
    def _sync_code_with_index(self) -> StatutoryTakeaway:
        if not self.code:
            self.code = f"{self.index:02d}"
        elif int(self.code) != self.index:
            raise ValueError(
                f"code '{self.code}' must match index {self.index} ('{self.index:02d}')"
            )
        return self


class CitationChipMeta(BaseModel):
    """Structured inline citation badge metadata extracted for tappable grounding chips (`US-29`)."""

    chip_id: str = Field(..., min_length=1, description="Deterministic identifier for the citation chip.")
    label: str = Field(..., min_length=1, description="Canonical citation label.")
    display_badge: str = Field(
        default="",
        description="Compact display badge text rendered inside UI citation pills.",
    )
    source_type: Literal["statute", "nkp_precedent", "regulation", "web"] = Field(
        ...,
        description="Legal source classification (`statute`, `nkp_precedent`, `regulation`, `web`).",
    )
    act_name: str = Field(default="", description="Normalized act, precedent, regulation, or web source title.")
    section_num: Optional[str] = Field(
        default=None,
        description="Normalized ASCII section, article, or rule number if applicable.",
    )
    decision_number: Optional[str] = Field(
        default=None,
        description="Supreme Court NKP decision number (e.g., `10245`) if applicable.",
    )
    chunk_id: Optional[str] = Field(default=None, description="Linked retrieved chunk UUID if grounded in RAG.")
    doc_id: Optional[str] = Field(default=None, description="Linked parent corpus document ID if grounded in RAG.")
    snippet: Optional[str] = Field(
        default=None,
        description="Bounded verbatim excerpt from the matched statutory chunk or web result.",
    )
    retrieval_sources: list[str] = Field(
        default_factory=list,
        description="Retrieval signals or web providers that surfaced this source (e.g., `dense`, `bm25`, `tavily`).",
    )
    score: Optional[float] = Field(default=None, description="Relevance score from retrieval or web search.")
    url: Optional[str] = Field(default=None, description="Authoritative source URL if available.")
    language: str = Field(default="EN", description="Source or response language (`EN`, `NP`, `NE`, `BILINGUAL`).")

    @field_validator("chip_id", "label", mode="before")
    @classmethod
    def _strip_required_chip_text(cls, value: Any) -> Any:
        if isinstance(value, str):
            return value.strip()
        return value

    @field_validator("display_badge", "act_name", mode="before")
    @classmethod
    def _strip_string_default(cls, value: Any) -> str:
        if value is None:
            return ""
        if isinstance(value, str):
            return value.strip()
        return str(value).strip()

    @field_validator("language", mode="before")
    @classmethod
    def _normalize_chip_language(cls, value: Any) -> str:
        if value is None:
            return "EN"
        if isinstance(value, str):
            return value.strip() or "EN"
        return str(value).strip() or "EN"

    @field_validator("chunk_id", "doc_id", "snippet", "url", mode="before")
    @classmethod
    def _normalize_optional_chip_text(cls, value: Any) -> Any:
        if value is None:
            return None
        if isinstance(value, str):
            stripped = value.strip()
            return stripped or None
        return value

    @field_validator("section_num", "decision_number", mode="before")
    @classmethod
    def _normalize_ascii_identifier(cls, value: Any) -> Any:
        if value is None:
            return None
        if isinstance(value, int) and not isinstance(value, bool):
            return str(value)
        if isinstance(value, str):
            stripped = value.strip().translate(_DEVANAGARI_DIGITS_MAP)
            return stripped or None
        return value

    @field_validator("retrieval_sources", mode="before")
    @classmethod
    def _normalize_retrieval_sources(cls, value: Any) -> list[str]:
        if value is None:
            return []
        if isinstance(value, (list, tuple, set)):
            seen: list[str] = []
            for item in value:
                cleaned = str(item).strip()
                if cleaned and cleaned not in seen:
                    seen.append(cleaned)
            return seen
        return value

    @model_validator(mode="after")
    def _sync_display_badge(self) -> CitationChipMeta:
        if not self.display_badge:
            self.display_badge = self.label
        return self


class ChatResponse(BaseModel):
    """Structured WakilAI legal RAG chat response with grounded statutory and web citations."""

    answer: str = Field(..., description="Generated grounded legal assistant response.")
    language: str = Field(default="EN", description="Resolved output language (`EN` or `NP`).")
    provider: str = Field(default="", description="Resolved LLM provider used.")
    model: str = Field(default="", description="Resolved LLM model ID used.")
    used_rag: bool = Field(default=False, description="Whether hybrid RAG retrieval was executed.")
    used_web_search: bool = Field(default=False, description="Whether live web search was executed.")
    citations: list[RetrievedChunk] = Field(
        default_factory=list,
        description="Retrieved statutory chunks provided as grounding context.",
    )
    web_results: list[WebSearchResult] = Field(
        default_factory=list,
        description="Live web search results provided as supplementary context.",
    )
    takeaways: list[StatutoryTakeaway] = Field(
        default_factory=list,
        description="Numbered statutory takeaways extracted from the grounded answer.",
    )
    citation_chips: list[CitationChipMeta] = Field(
        default_factory=list,
        description="Tappable inline citation badge metadata extracted from the answer and retrieved sources (`US-29`).",
    )
    usage: dict[str, Any] = Field(
        default_factory=dict,
        description="Token usage stats if reported by the upstream provider.",
    )
    latency_ms: Optional[float] = Field(default=None, description="End-to-end request duration in milliseconds.")


class ModelInfo(BaseModel):
    """Describes an available AI model across KiloAI, Gemini, or OpenAI-compatible gateways."""

    id: str = Field(..., description="Model identifier.")
    provider: str = Field(..., description="Provider key (`kilo`, `gemini`, `openai_compatible`).")
    name: str = Field(default="", description="Human-friendly display name.")
    is_free: bool = Field(default=False, description="True if model is a zero-cost/free tier model.")
    context_length: Optional[int] = Field(default=None, description="Maximum context window in tokens.")
    description: Optional[str] = Field(default=None, description="Short model capability description.")
    supports_streaming: bool = Field(default=True, description="Whether async token streaming is supported.")
    available: bool = Field(default=True, description="Whether provider credentials/endpoint are ready.")
    base_url: Optional[str] = Field(default=None, description="Gateway base URL if applicable.")


class HealthResponse(BaseModel):
    """Backend health and subsystem readiness status."""

    status: str = Field(default="ok", description="Overall service status (`ok` or `degraded`).")
    app_name: str = Field(default="WakilAI Legal RAG API", description="Service name.")
    version: str = Field(default="0.1.0", description="Backend version.")
    qdrant_connected: bool = Field(default=False, description="True when Qdrant client is initialized.")
    qdrant_mode: str = Field(default="embedded", description="`embedded` local path or `remote` Qdrant URL.")
    qdrant_collection: str = Field(default="", description="Active Qdrant collection name.")
    qdrant_points: int = Field(default=0, ge=0, description="Indexed vector count in Qdrant.")
    bm25_docs: int = Field(default=0, ge=0, description="Indexed chunk count in BM25 store.")
    corpus_documents: int = Field(default=0, ge=0, description="Tracked source documents in manifest.")
    embedding_provider: str = Field(default="", description="Active dense embedding provider.")
    embedding_model: str = Field(default="", description="Active embedding model identifier.")
    embedding_dim: int = Field(default=768, ge=1, description="Active vector dimensionality.")
    llm_default_provider: str = Field(default="", description="Resolved default LLM provider.")
    llm_default_model: str = Field(default="", description="Resolved default LLM model.")
    tavily_configured: bool = Field(default=False, description="True when TAVILY_API_KEY is configured.")
    gemini_configured: bool = Field(default=False, description="True when GEMINI_API_KEY is configured.")
    kilo_configured: bool = Field(default=False, description="True when KILOCODE_API_KEY is configured.")
    openai_configured: bool = Field(default=False, description="True when OPENAI_API_KEY/BASE_URL is configured.")


class OpenAIChatMessage(BaseModel):
    """OpenAI-compatible chat message payload."""

    model_config = ConfigDict(extra="allow")

    role: Literal["system", "user", "assistant", "tool"] = Field(
        ...,
        description="OpenAI message role.",
    )
    content: Union[str, list[dict[str, Any]], None] = Field(
        default="",
        description="Text content or multimodal content array.",
    )
    name: Optional[str] = Field(default=None, description="Optional participant name.")

    def text_content(self) -> str:
        """Extract normalized plain text regardless of string or content-part array input."""
        if self.content is None:
            return ""
        if isinstance(self.content, str):
            return self.content
        parts: list[str] = []
        for item in self.content:
            if isinstance(item, dict) and item.get("type") == "text":
                text = item.get("text")
                if isinstance(text, str):
                    parts.append(text)
        return "\n".join(parts)


class OpenAIChatCompletionRequest(BaseModel):
    """OpenAI `/v1/chat/completions` compatible request with optional Wakil RAG extensions."""

    model_config = ConfigDict(extra="allow")

    model: str = Field(
        default="kilo/kilo-auto/free",
        description="Model string, optionally prefixed with `kilo/`, `gemini/`, or `openai/`.",
    )
    messages: list[OpenAIChatMessage] = Field(
        ...,
        min_length=1,
        description="Ordered conversation messages.",
    )
    temperature: Optional[float] = Field(default=None, ge=0.0, le=2.0)
    max_tokens: Optional[int] = Field(default=None, ge=1)
    stream: bool = Field(default=False, description="Return OpenAI SSE `chat.completion.chunk` events.")
    top_p: Optional[float] = Field(default=None, ge=0.0, le=1.0)
    stop: Optional[Union[str, list[str]]] = None
    user: Optional[str] = None

    # Optional Wakil RAG / provider routing extensions
    use_rag: Optional[bool] = Field(default=None, description="Enable/disable Wakil hybrid RAG injection.")
    web_search: Optional[WebSearchMode] = Field(default=None, description="Web search policy override.")
    top_k: Optional[int] = Field(default=None, ge=1, le=30, description="RAG chunk count override.")
    filters: Optional[SearchFilter] = Field(default=None, description="Optional statutory metadata filters.")
    base_url: Optional[str] = Field(default=None, description="Custom OpenAI-compatible gateway URL.")
    api_key: Optional[str] = Field(default=None, description="Caller-supplied upstream API key.")


class OpenAIUsage(BaseModel):
    """OpenAI-compatible token usage block."""

    prompt_tokens: int = 0
    completion_tokens: int = 0
    total_tokens: int = 0


class OpenAIChatCompletionChoice(BaseModel):
    """Single choice in a non-streaming OpenAI chat completion response."""

    index: int = 0
    message: OpenAIChatMessage
    finish_reason: Optional[str] = "stop"


class OpenAIChatCompletionResponse(BaseModel):
    """OpenAI `/v1/chat/completions` compatible response payload."""

    id: str
    object: Literal["chat.completion"] = "chat.completion"
    created: int
    model: str
    choices: list[OpenAIChatCompletionChoice]
    usage: OpenAIUsage = Field(default_factory=OpenAIUsage)
    wakil_citations: list[RetrievedChunk] = Field(default_factory=list)
    wakil_web_results: list[WebSearchResult] = Field(default_factory=list)


class DictationNormalizeRequest(BaseModel):
    """US-18 speech-to-text transcript normalization request."""

    transcript: str = Field(
        ...,
        min_length=1,
        max_length=10000,
        description="Raw speech-to-text transcript in English, Nepali, or Nepglish.",
    )
    locale: Literal["auto", "en-US", "ne-NP"] = Field(
        default="auto",
        description="Speech recognizer locale hint.",
    )


class DictationNormalizeResponse(BaseModel):
    """Normalized voice transcript and extracted Nepalese legal metadata (`US-18`)."""

    normalized_text: str = Field(..., description="Cleaned prompt text ready for chat submission.")
    detected_language: Literal["EN", "NP"] = Field(
        ...,
        description="Resolved Firestore language tag (`EN` or `NP`).",
    )
    sender: Literal["VOICE"] = Field(
        default="VOICE",
        description="Canonical ChatMessage sender role for dictated queries.",
    )
    section_numbers: list[str] = Field(
        default_factory=list,
        description="Extracted statutory section/article numbers.",
    )
    expanded_tokens: list[str] = Field(
        default_factory=list,
        description="Bilingual Nepglish/Devanagari legal search tokens.",
    )


class StatuteCopyRequest(BaseModel):
    """Request payload for verbatim statutory copy formatting and lookup (`US-33`)."""

    citation_label: str = Field(
        default="",
        description="Canonical legal citation label, e.g. `Muluki Civil Code 2074, Sec. 391`.",
    )
    act_name: str = Field(
        default="",
        description="Normalized statute or act name.",
    )
    section_num: Optional[str] = Field(
        default=None,
        description="Normalized ASCII section/article/dafa number (e.g. `391`).",
    )
    language: Literal["EN", "NP"] = Field(
        default="EN",
        description="Requested copy language tab (`EN` or `NP`).",
    )
    text_np: Optional[str] = Field(
        default=None,
        description="Authentic Nepali Devanagari statutory text, if supplied by caller.",
    )
    text_en: Optional[str] = Field(
        default=None,
        description="Authorized English statutory translation, if supplied by caller.",
    )
    text: Optional[str] = Field(
        default=None,
        description="Single-language raw chunk text fallback.",
    )
    include_attribution: bool = Field(
        default=True,
        description="Whether to append canonical `\\n— <citation_label>` attribution.",
    )

    @field_validator("citation_label", "act_name", mode="before")
    @classmethod
    def _strip_statute_copy_label(cls, value: Any) -> str:
        if value is None:
            return ""
        if isinstance(value, str):
            return value.strip()
        return str(value).strip()

    @field_validator("section_num", mode="before")
    @classmethod
    def _normalize_statute_copy_section(cls, value: Any) -> Any:
        if value is None:
            return None
        if isinstance(value, int) and not isinstance(value, bool):
            return str(value)
        if isinstance(value, str):
            stripped = value.strip().translate(_DEVANAGARI_DIGITS_MAP)
            return stripped or None
        return value

    @field_validator("language", mode="before")
    @classmethod
    def _normalize_statute_copy_language(cls, value: Any) -> Any:
        if value is None:
            return "EN"
        if isinstance(value, str):
            upper = value.strip().upper()
            if upper in {"NE", "NP", "NEPALI"}:
                return "NP"
            if upper in {"EN", "ENGLISH"}:
                return "EN"
            return upper
        return value


class StatuteCopyResponse(BaseModel):
    """Formatted verbatim statutory text and canonical attribution for one-tap copy (`US-33`)."""

    citation_label: str = Field(
        default="",
        description="Resolved statutory citation label.",
    )
    language: Literal["EN", "NP"] = Field(
        ...,
        description="Selected copy language (`EN` or `NP`).",
    )
    verbatim_text: str = Field(
        default="",
        description="Exact verbatim statutory text without fabrication (empty when unavailable).",
    )
    attribution: str = Field(
        default="",
        description="Canonical attribution label appended when `include_attribution` is true and text exists.",
    )
    formatted_copy_text: str = Field(
        default="",
        description="Final clipboard payload (`<verbatim_text>\\n— <attribution>` or `<verbatim_text>`, empty when unavailable).",
    )
    act_name: str = Field(default="", description="Statute or act name.")
    section_num: Optional[str] = Field(
        default=None,
        description="Normalized ASCII section/article number when available.",
    )
    section_title: Optional[str] = Field(
        default=None,
        description="Statutory section heading when available.",
    )
    has_nepali_text: bool = Field(
        default=False,
        description="True when authentic Nepali Devanagari statutory text is available.",
    )
    has_english_text: bool = Field(
        default=False,
        description="True when authorized English statutory text is available.",
    )


# ---------------------------------------------------------------------------
# Canvas Header & Document Controls Schemas (US-37)
# ---------------------------------------------------------------------------


class CanvasSaveRequest(BaseModel):
    """Auto-save payload emitted by the Canvas `<inline-preview>` header (`US-37`)."""

    doc_id: str = Field(..., min_length=1, max_length=128, description="Stable LegalDocument ID.")
    title: str = Field(default="Untitled Draft", max_length=200, description="Document title.")
    nepali_title: str = Field(default="", max_length=200, description="Optional Nepali title.")
    statute_badge: str = Field(
        default="Muluki Civil Code 2074",
        max_length=120,
        description="Statutory compliance badge label.",
    )
    content: str = Field(default="", max_length=200000, description="Current draft text body.")
    version: int = Field(default=1, ge=1, description="Client version counter prior to save.")


class CanvasSaveResponse(BaseModel):
    """Auto-save acknowledgment returned for the `cloud_done` status badge (`US-37`)."""

    doc_id: str
    title: str
    nepali_title: str = ""
    statute_badge: str = ""
    version: int
    save_status: Literal["saved", "saving", "unsaved", "offline"] = "saved"
    updated_at: str
    word_count: int
    char_count: int


class CanvasRevisionStepRequest(BaseModel):
    """Undo/redo navigation request from the Canvas Header (`US-37`)."""

    doc_id: str = Field(..., min_length=1, max_length=128)
    action: Literal["undo", "redo"]
    current_index: int = Field(..., ge=0, description="0-based index of the active revision.")
    total_revisions: int = Field(..., ge=1, description="Total revisions stored on the client.")


class CanvasRevisionStepResponse(BaseModel):
    """Resolved undo/redo cursor and header button enablement flags (`US-37`)."""

    doc_id: str
    action: Literal["undo", "redo"]
    new_index: int
    version: int
    can_undo: bool
    can_redo: bool
    save_status: Literal["saved"] = "saved"


class CanvasExportRequest(BaseModel):
    """Export formatting request triggered from the Canvas Header (`US-37`)."""

    doc_id: str = Field(..., min_length=1, max_length=128)
    title: str = Field(default="Untitled Draft", max_length=200)
    content: str = Field(default="", max_length=200000)
    format: Literal["markdown", "plain_text", "json"] = "markdown"
    version: int = Field(default=1, ge=1)


class CanvasExportResponse(BaseModel):
    """Sanitized export payload returned to the Canvas Header (`US-37`)."""

    doc_id: str
    title: str
    format: Literal["markdown", "plain_text", "json"]
    filename: str
    mime_type: str
    content: str
    version: int
    exported_at: str
