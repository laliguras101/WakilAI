FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    HF_HUB_DISABLE_SYMLINKS_WARNING=1

WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    build-essential \
    && rm -rf /var/lib/apt/lists/*

COPY requirements.txt ./
# Skip Windows-only packages (e.g. win32-setctime) and install CPU PyTorch cleanly
# so the same Dockerfile builds on both x86_64 and ARM64 Linux hosts.
RUN grep -viE '^(win32-|pywin32|colorama==)' requirements.txt > /tmp/reqs-linux.txt \
    && pip install --no-cache-dir -r /tmp/reqs-linux.txt \
    && pip install --no-cache-dir torch --index-url https://download.pytorch.org/whl/cpu \
    && pip install --no-cache-dir sentence-transformers nepali-datetime colorama \
    && rm -f /tmp/reqs-linux.txt

COPY pyproject.toml ./
COPY app ./app
COPY scripts ./scripts

RUN mkdir -p /app/data/raw /app/data/templates_files

EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=8s --start-period=60s --retries=3 \
    CMD curl -fsS http://127.0.0.1:8000/health || exit 1

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1"]
