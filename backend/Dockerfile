FROM python:3.13-slim

# Default to CUDA 12.8 GPU PyTorch (still runs cleanly on CPU when no GPU is attached).
# Override with `--build-arg TORCH_INDEX_URL=https://download.pytorch.org/whl/cpu` for a smaller CPU-only image.
ARG TORCH_INDEX_URL=https://download.pytorch.org/whl/cu128

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    HF_HUB_DISABLE_SYMLINKS_WARNING=1 \
    HF_HUB_DISABLE_XET=1 \
    NVIDIA_VISIBLE_DEVICES=all \
    NVIDIA_DRIVER_CAPABILITIES=compute,utility \
    # --- Non-secret WakilAI runtime defaults (pass API keys via --env-file / -e, NEVER bake secrets!) ---
    KILO_BASE_URL=https://api.kilo.ai/api/gateway \
    DEFAULT_KILO_MODEL=kilo-auto/free \
    DEFAULT_GEMINI_MODEL=gemini-4-helium \
    GEMINI_LIVE_MODEL=gemini-4-live \
    DEFAULT_OPENAI_MODEL=gpt-4o-mini \
    DEFAULT_LLM_PROVIDER=auto \
    DEFAULT_TEMPERATURE=0.2 \
    EMBEDDING_PROVIDER=torch_local \
    TORCH_EMBEDDING_MODEL=Qwen/Qwen3-Embedding-0.6B \
    EMBEDDING_MODEL=gemini-embedding-001 \
    EMBEDDING_DIM=1024 \
    FASTEMBED_MODEL=sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2 \
    RERANKER_ENABLED=false \
    RERANKER_MODEL=BAAI/bge-reranker-v2-m3 \
    RERANKER_TOP_N=24 \
    QDRANT_COLLECTION_PREFIX=wakil_nepal_laws \
    QDRANT_PROVIDER_TAG=local_qwen3 \
    QDRANT_PATH=./data/qdrant_qwen3 \
    BM25_PATH=./data/bm25_index.json \
    MANIFEST_PATH=./data/corpus_manifest.json \
    RAW_DATA_DIR=./data/raw \
    FIREBASE_PROJECT_ID=wakil-3a91d \
    FIREBASE_AUTH_REQUIRED=false \
    ADMIN_EMAILS=bhugol.gautam1@gmail.com \
    HOST=0.0.0.0 \
    PORT=8000 \
    LOG_LEVEL=info \
    CORS_ORIGINS='["*"]'

WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    build-essential \
    && rm -rf /var/lib/apt/lists/*

COPY requirements.txt ./
# Skip Windows-only packages (e.g. win32-setctime) and install CUDA GPU PyTorch cleanly
# so the image uses NVIDIA GPUs automatically while still falling back to CPU when needed.
RUN grep -viE '^(win32-|pywin32|colorama==)' requirements.txt > /tmp/reqs-linux.txt \
    && pip install --no-cache-dir torch --index-url "${TORCH_INDEX_URL}" \
    && pip install --no-cache-dir -r /tmp/reqs-linux.txt \
    && pip install --no-cache-dir --upgrade-strategy only-if-needed sentence-transformers nepali-datetime colorama \
    && rm -f /tmp/reqs-linux.txt

COPY pyproject.toml ./
RUN pip install --no-cache-dir "firebase-admin>=6.6.0"
COPY app ./app
COPY scripts ./scripts

RUN mkdir -p /app/data/raw /app/data/templates_files /app/data/releases

EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=8s --start-period=60s --retries=3 \
    CMD curl -fsS http://127.0.0.1:8000/health || exit 1

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1"]
