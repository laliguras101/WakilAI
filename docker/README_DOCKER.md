# WakilAI — Shareable Docker Stack

Bundles **FastAPI + Qdrant Server + SearXNG + optional Cloudflare Tunnel** into one portable stack (works identically on Linux `x86_64`, ARM64, macOS, and Windows with Docker Desktop). **Zero secrets or API keys are baked into the image.**

## 1. Prepare Config & Data
```bash
cp backend/.env.example backend/.env
# Edit backend/.env and add your GEMINI_API_KEY (or comma-separated GEMINI_API_KEYS)
```
To include your existing Qdrant vector collection (53,775 chunks), copy your live Qdrant `storage/` contents into `docker/qdrant_storage/` (skip old backups like `backend/data/qdrant_qwen3`).

## 2. Run Locally
```bash
docker compose up -d --build
curl http://127.0.0.1:8000/health
```

## 3. Expose Over Public HTTPS (Free, Unlimited Bandwidth)

### Option A — Instant URL (No Account Needed)
```bash
docker compose --profile quick-tunnel up -d --build
docker compose logs -f cloudflared-quick
```
Copy the printed `https://*.trycloudflare.com` URL. *(Changes when restarted.)*

### Option B — Permanent Fixed URL (Cloudflare Named Tunnel)
1. Create a free Cloudflare account and add a domain (free/cheap `.xyz`/`.com` or existing domain).
2. Open **Zero Trust → Networks → Tunnels → Create a tunnel → Cloudflared**.
3. Route a public hostname (e.g. `api.yourdomain.com`) to service `http://wakil-api:8000`.
4. Copy the tunnel token and run:
```bash
FIREBASE_AUTH_REQUIRED=true CLOUDFLARE_TUNNEL_TOKEN=<TOKEN> docker compose --profile tunnel up -d --build
```

## 4. Build the Android App Pointing at Your Public URL
```bash
flutter build apk --release --dart-define=WAKIL_API_BASE_URL=https://api.yourdomain.com
```

## 5. Share the Image / Package Easily
- **Share source + compose:** Zip/push repo without `backend/.env` — anyone runs steps 1–2.
- **Share prebuilt image:**
  ```bash
  docker compose build wakil-api
  docker save wakil-ai-backend:latest | gzip > wakil-api.tar.gz
  # Recipient loads it with:
  gunzip -c wakil-api.tar.gz | docker load
  ```
- **Never commit or share `backend/.env` or `docker/qdrant_storage` if it contains private user data.**
