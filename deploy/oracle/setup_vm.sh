#!/usr/bin/env bash
set -euo pipefail

# One-shot bootstrap for WakilAI on Oracle Cloud Always Free Ampere A1 (Ubuntu ARM64).
# Usage: bash setup_vm.sh <PUBLIC_IP> [DOMAIN]
#   Example (no domain needed): bash setup_vm.sh 129.154.xx.xx
#   Example (custom domain):    bash setup_vm.sh 129.154.xx.xx api.yourdomain.com

PUBLIC_IP="${1:?Pass your Oracle VM public IPv4 as arg 1}"
DOMAIN="${2:-${PUBLIC_IP}.nip.io}"
APP_ROOT="${HOME}/wakil"
QDRANT_ROOT="${HOME}/qdrant"
SEARXNG_ROOT="${HOME}/searxng"
QDRANT_VERSION="v1.21.0"

echo "==> Configuring WakilAI on ${DOMAIN} (ARM64, no Docker)"

# 0. Add a 4 GB swap file on smaller VMs (e.g. 6 GB RAM) to prevent OOM during pip/torch/model load.
TOTAL_RAM_MB="$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)"
if [[ "${TOTAL_RAM_MB}" -lt 10000 ]] && ! swapon --show | grep -q '/swapfile'; then
  echo "==> Detected ${TOTAL_RAM_MB} MB RAM — creating 4 GB swapfile"
  sudo fallocate -l 4G /swapfile || sudo dd if=/dev/zero of=/swapfile bs=1M count=4096 status=none
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile >/dev/null
  sudo swapon /swapfile
  grep -q '/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi

# 1. System packages + Caddy (auto HTTPS via Let's Encrypt)
sudo apt-get update -y
sudo apt-get install -y --no-install-recommends \
  python3 python3-venv python3-dev build-essential git curl ca-certificates \
  tar libffi-dev libssl-dev libxml2-dev libxslt1-dev zlib1g-dev ufw \
  debian-keyring debian-archive-keyring apt-transport-https gnupg

if ! command -v caddy >/dev/null 2>&1; then
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' \
    | sudo gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' \
    | sudo tee /etc/apt/sources.list.d/caddy-stable.list >/dev/null
  sudo apt-get update -y
  sudo apt-get install -y caddy
fi

# 2. Firewall: allow ONLY SSH, HTTP (ACME), and HTTPS
sudo ufw allow 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw --force enable

# 3. Standalone Qdrant Server (linux/arm64, localhost-only)
mkdir -p "${QDRANT_ROOT}/storage" "${QDRANT_ROOT}/snapshots"
if [[ ! -x "${QDRANT_ROOT}/qdrant" ]]; then
  echo "==> Downloading Qdrant ${QDRANT_VERSION} (aarch64)"
  curl -fsSL "https://github.com/qdrant/qdrant/releases/download/${QDRANT_VERSION}/qdrant-aarch64-unknown-linux-musl.tar.gz" \
    | tar -xz -C "${QDRANT_ROOT}"
  chmod +x "${QDRANT_ROOT}/qdrant"
fi

cat > "${QDRANT_ROOT}/config.yaml" <<EOF
storage:
  storage_path: ${QDRANT_ROOT}/storage
  snapshots_path: ${QDRANT_ROOT}/snapshots
service:
  host: 127.0.0.1
  http_port: 6333
  grpc_port: 6334
  enable_cors: false
telemetry_disabled: true
log_level: WARN
EOF

# 4. Native SearXNG (no Docker, localhost-only)
if [[ ! -d "${SEARXNG_ROOT}/searx" ]]; then
  echo "==> Installing native SearXNG"
  git clone --depth=1 https://github.com/searxng/searxng.git "${SEARXNG_ROOT}"
fi
if [[ ! -d "${SEARXNG_ROOT}/.venv" ]]; then
  python3 -m venv "${SEARXNG_ROOT}/.venv"
fi
"${SEARXNG_ROOT}/.venv/bin/pip" install --upgrade pip wheel
"${SEARXNG_ROOT}/.venv/bin/pip" install -r "${SEARXNG_ROOT}/requirements.txt" waitress

if [[ ! -f "${SEARXNG_ROOT}/local_settings.yml" ]]; then
  cat > "${SEARXNG_ROOT}/local_settings.yml" <<'EOF'
use_default_settings: true
search:
  formats:
    - html
    - json
server:
  bind_address: "127.0.0.1"
  port: 8888
  limiter: false
  image_proxy: false
EOF
fi

cat > "${SEARXNG_ROOT}/run_waitress.py" <<'EOF'
import os, secrets, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))
os.environ.setdefault("SEARXNG_SETTINGS_PATH", str(ROOT / "local_settings.yml"))
secret_file = ROOT / ".secret_key"
if not os.environ.get("SEARXNG_SECRET"):
    if secret_file.exists():
        secret = secret_file.read_text(encoding="utf-8").strip()
    else:
        secret = secrets.token_hex(32)
        secret_file.write_text(secret, encoding="utf-8")
    os.environ["SEARXNG_SECRET"] = secret

from waitress import serve
from searx.webapp import app

if __name__ == "__main__":
    serve(app, host="127.0.0.1", port=8888, threads=6)
EOF

# 5. FastAPI Backend venv (skip Windows-only wheels; CPU PyTorch for ARM64)
mkdir -p "${APP_ROOT}/backend"
if [[ ! -d "${APP_ROOT}/backend/.venv" ]]; then
  python3 -m venv "${APP_ROOT}/backend/.venv"
fi
grep -viE '^(win32-|pywin32|colorama==)' "${APP_ROOT}/backend/requirements.txt" > /tmp/wakil-reqs-linux.txt
"${APP_ROOT}/backend/.venv/bin/pip" install --upgrade pip wheel
"${APP_ROOT}/backend/.venv/bin/pip" install -r /tmp/wakil-reqs-linux.txt
"${APP_ROOT}/backend/.venv/bin/pip" install torch --index-url https://download.pytorch.org/whl/cpu
"${APP_ROOT}/backend/.venv/bin/pip" install sentence-transformers nepali-datetime colorama
rm -f /tmp/wakil-reqs-linux.txt

# Enforce public-server safety settings inside server .env copy (never echoed)
ENV_FILE="${APP_ROOT}/backend/.env"
if [[ -f "${ENV_FILE}" ]]; then
  python3 - "${ENV_FILE}" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
lines = p.read_text(encoding="utf-8").splitlines()
overrides = {
    "FIREBASE_AUTH_REQUIRED": "true",
    "FIREBASE_PROJECT_ID": "wakil-3a91d",
    "QDRANT_URL": "http://127.0.0.1:6333",
    "SEARXNG_BASE_URL": "http://127.0.0.1:8888",
}
seen = set()
out = []
for line in lines:
    stripped = line.strip()
    if "=" in stripped and not stripped.startswith("#"):
        k = stripped.split("=", 1)[0].strip()
        if k in overrides:
            out.append(f"{k}={overrides[k]}")
            seen.add(k)
            continue
    out.append(line)
for k, v in overrides.items():
    if k not in seen:
        out.append(f"{k}={v}")
p.write_text("\n".join(out) + "\n", encoding="utf-8")
PY
  chmod 600 "${ENV_FILE}"
fi

# 6. systemd units (auto-start on boot + restart on crash)
USER_NAME="$(id -un)"

sudo tee /etc/systemd/system/wakil-qdrant.service >/dev/null <<EOF
[Unit]
Description=WakilAI Qdrant Vector DB
After=network.target

[Service]
User=${USER_NAME}
WorkingDirectory=${QDRANT_ROOT}
ExecStart=${QDRANT_ROOT}/qdrant --config-path ${QDRANT_ROOT}/config.yaml
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

sudo tee /etc/systemd/system/wakil-searxng.service >/dev/null <<EOF
[Unit]
Description=WakilAI Native SearXNG Search
After=network.target

[Service]
User=${USER_NAME}
WorkingDirectory=${SEARXNG_ROOT}
ExecStart=${SEARXNG_ROOT}/.venv/bin/python ${SEARXNG_ROOT}/run_waitress.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

sudo tee /etc/systemd/system/wakil-api.service >/dev/null <<EOF
[Unit]
Description=WakilAI FastAPI Legal Backend
After=network.target wakil-qdrant.service wakil-searxng.service
Wants=wakil-qdrant.service wakil-searxng.service

[Service]
User=${USER_NAME}
WorkingDirectory=${APP_ROOT}/backend
Environment=HF_HUB_DISABLE_SYMLINKS_WARNING=1
Environment=PYTHONUNBUFFERED=1
ExecStart=${APP_ROOT}/backend/.venv/bin/uvicorn app.main:app --host 127.0.0.1 --port 8000 --workers 1
Restart=always
RestartSec=4

[Install]
WantedBy=multi-user.target
EOF

# 7. Caddyfile (automatic TLS + unbuffered SSE streaming + WebSockets)
sudo tee /etc/caddy/Caddyfile >/dev/null <<EOF
${DOMAIN} {
    encode gzip zstd
    reverse_proxy 127.0.0.1:8000 {
        flush_interval -1
    }
}
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now wakil-qdrant wakil-searxng wakil-api
sudo systemctl restart caddy

echo "==> Waiting for FastAPI health check..."
sleep 6
curl -sf http://127.0.0.1:8000/health | head -c 400 || true
echo ""
echo "==> DONE! Public endpoint: https://${DOMAIN}"
echo "    Remember to open Ingress TCP 80 and 443 in Oracle VCN Security List."
