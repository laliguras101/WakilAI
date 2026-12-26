#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$REPO_ROOT/docker-compose.yml"
ENV_FILE="$REPO_ROOT/backend/.env"
ENV_EXAMPLE="$REPO_ROOT/backend/.env.example"

BUILD=0
STOP=0
STATUS=0
LOGS=0
QUICK_TUNNEL=0
GPU=0

for arg in "$@"; do
  case "$arg" in
    --build) BUILD=1 ;;
    --gpu) GPU=1 ;;
    --stop|down) STOP=1 ;;
    --status) STATUS=1 ;;
    --logs) LOGS=1 ;;
    --quick-tunnel) QUICK_TUNNEL=1 ;;
    -h|--help)
      echo "Usage: ./start_backend.sh [--gpu] [--build] [--quick-tunnel] [--status] [--logs] [--stop]"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

if ! command -v docker >/dev/null 2>&1; then
  echo "Error: docker is not installed. Install Docker Desktop / Docker Engine first." >&2
  exit 1
fi

if [ "$STOP" -eq 1 ]; then
  docker compose -f "$COMPOSE_FILE" --profile tunnel --profile quick-tunnel down
  exit 0
fi

if [ "$LOGS" -eq 1 ]; then
  docker compose -f "$COMPOSE_FILE" logs -f wakil-api
  exit 0
fi

if [ "$STATUS" -eq 1 ]; then
  docker compose -f "$COMPOSE_FILE" ps
  curl -fsS http://127.0.0.1:8000/health && echo || echo "FastAPI is not responding on 127.0.0.1:8000"
  exit 0
fi

if [ ! -f "$ENV_FILE" ]; then
  cp "$ENV_EXAMPLE" "$ENV_FILE"
  echo "Created backend/.env from backend/.env.example."
  echo "Edit backend/.env and add your GEMINI_API_KEY (or GEMINI_API_KEYS), then run ./start_backend.sh again."
  exit 1
fi

mkdir -p "$REPO_ROOT/docker/qdrant_storage"

CMD=(docker compose -f "$COMPOSE_FILE")
if [ "$GPU" -eq 1 ] && [ -f "$REPO_ROOT/docker-compose.gpu.yml" ]; then
  CMD+=(-f "$REPO_ROOT/docker-compose.gpu.yml")
fi
if [ "$QUICK_TUNNEL" -eq 1 ]; then
  CMD+=(--profile quick-tunnel)
fi
CMD+=(up -d)
if [ "$BUILD" -eq 1 ]; then
  CMD+=(--build)
fi

"${CMD[@]}"

printf "Waiting for WakilAI FastAPI (http://127.0.0.1:8000/health)"
for _ in $(seq 1 120); do
  if curl -fsS http://127.0.0.1:8000/health >/dev/null 2>&1; then
    echo " OK"
    break
  fi
  printf "."
  sleep 1
done

echo ""
curl -fsS http://127.0.0.1:8000/health && echo || true
if [ "$QUICK_TUNNEL" -eq 1 ]; then
  echo ""
  echo "Cloudflare Quick Tunnel logs:"
  docker compose -f "$COMPOSE_FILE" logs --tail 25 cloudflared-quick || true
fi
echo "Logs: ./start_backend.sh --logs"
echo "Stop: ./start_backend.sh --stop"
