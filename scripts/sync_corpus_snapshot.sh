#!/usr/bin/env bash
# Pulls a read-only legal corpus snapshot from the primary WakilAI server into local backend/data
# so secondary servers match the exact corpus_version hash reported by GET /health.
#
# Usage:
#   ./scripts/sync_corpus_snapshot.sh laliguras@192.168.2.26 ~/WakilAI
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <user@primary-host> [remote-repo-dir] [local-data-dir]" >&2
  exit 2
fi

PRIMARY_SSH="$1"
REMOTE_REPO="${2:-~/WakilAI}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_DATA_DIR="${3:-$SCRIPT_DIR/../backend/data}"
LOCAL_API_BASE="${LOCAL_API_BASE:-http://127.0.0.1:8000}"

mkdir -p "$LOCAL_DATA_DIR"
echo "Syncing corpus snapshot from ${PRIMARY_SSH}:${REMOTE_REPO}/backend/data -> $LOCAL_DATA_DIR"

for f in corpus_manifest.json bm25_index.json nkp_cache.db templates.db; do
  tmp="$LOCAL_DATA_DIR/${f}.tmp"
  final="$LOCAL_DATA_DIR/${f}"
  echo "  Fetching ${f} ..."
  if scp -C "${PRIMARY_SSH}:${REMOTE_REPO}/backend/data/${f}" "$tmp"; then
    mv -f "$tmp" "$final"
    echo "  Updated ${f}"
  else
    rm -f "$tmp"
    echo "  WARNING: skipped ${f} (missing on remote or scp failed)" >&2
  fi
done

echo ""
echo "To sync Qdrant vectors with zero drift:"
echo "  1. On primary:   curl -X POST http://127.0.0.1:6333/collections/wakil_nepal_laws_local_qwen3_1024/snapshots"
echo "  2. Copy latest snapshot from primary's qdrant/storage/snapshots/ via scp"
echo "  3. On secondary: POST http://127.0.0.1:6333/collections/wakil_nepal_laws_local_qwen3_1024/snapshots/upload?priority=snapshot"
echo ""
echo "Done. Next steps:"
echo "  1. docker compose restart wakil-api"
echo "  2. Call POST ${LOCAL_API_BASE}/api/v1/admin/cache/clear (with Admin Bearer token)"
echo "  3. Verify GET ${LOCAL_API_BASE}/health -> confirm 'corpus_version' matches primary."
