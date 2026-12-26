# WakilAI — Shareable Docker Stack (CUDA GPU Ready)

Bundles **FastAPI (CUDA 12.8 PyTorch + all non-secret `ENV` defaults baked in) + Qdrant Server + SearXNG + optional Cloudflare Tunnel**. Works on NVIDIA GPU hosts (via `docker-compose.gpu.yml`) and falls back gracefully to CPU on non-GPU machines. **Zero API keys or private DBs are baked into the image.**

## 1. Prepare Config & Data
```bash
cp backend/.env.example backend/.env
# Edit backend/.env and add your GEMINI_API_KEY (or comma-separated GEMINI_API_KEYS)
```
All non-secret runtime settings (`EMBEDDING_PROVIDER=torch_local`, `TORCH_EMBEDDING_MODEL=Qwen/Qwen3-Embedding-0.6B`, `EMBEDDING_DIM=1024`, `QDRANT_PROVIDER_TAG=local_qwen3`, `DEFAULT_GEMINI_MODEL=gemini-4-helium`, `GEMINI_LIVE_MODEL=gemini-4-live`, `FIREBASE_PROJECT_ID=wakil-3a91d`, etc.) are already baked into the image's `ENV`.

To include the pre-built Nepal law vector collection (53,775 chunks, `wakil_nepal_laws_local_qwen3_1024`), extract the shareable data bundle so:
- `docker/qdrant_storage/` holds Qdrant's `collections/`, `aliases/`, and `raft_state.json`
- `backend/data/` holds `bm25_index.json`, `corpus_manifest.json`, `nkp_cache.db`, `templates.db`, and `templates_files/`

> **Memory & GPU requirements:**
> - Allocate at least **6–8 GB RAM** to Docker Desktop (`Settings → Resources → Memory`).
> - For NVIDIA GPU acceleration inside Docker, install **NVIDIA Container Toolkit** (Linux) or enable **WSL2 backend** in Docker Desktop (Windows).

## 2. Run Locally (One Command)
- **Windows (CPU fallback):** double-click `start_backend.bat` (or `.\start_backend.ps1 -Mode docker -Build`)
- **Windows (NVIDIA GPU via WSL2):** `.\start_backend.ps1 -Mode docker -Gpu -Build`
- **Linux / macOS / WSL:**
```bash
chmod +x start_backend.sh
./start_backend.sh --build          # CPU fallback
./start_backend.sh --gpu --build    # NVIDIA CUDA GPU
```
Check health anytime:
```bash
curl http://127.0.0.1:8000/health
```

*(Manual equivalent: `docker compose -f docker-compose.yml -f docker-compose.gpu.yml up -d --build` for GPU, or `docker compose up -d --build` without GPU.)*

## 3. Publish a `docker pull` Link (Docker Hub or GHCR)
Never bake `backend/.env` / API keys into a pushed image — pass keys privately at runtime (`--env-file` or `-e GEMINI_API_KEY=...`).

### Docker Hub
```bash
docker login
docker tag wakil-ai-backend:gpu <dockerhub-user>/wakil-ai-backend:gpu
docker push <dockerhub-user>/wakil-ai-backend:gpu
```
Friend pulls & runs:
```bash
docker pull <dockerhub-user>/wakil-ai-backend:gpu
docker run -d --gpus all -p 127.0.0.1:8000:8000 --env-file backend/.env -v ./backend/data:/app/data <dockerhub-user>/wakil-ai-backend:gpu
```

### GitHub Container Registry (GHCR)
```bash
docker login ghcr.io
docker tag wakil-ai-backend:gpu ghcr.io/laliguras101/wakil-ai-backend:gpu
docker push ghcr.io/laliguras101/wakil-ai-backend:gpu
```

## 4. Expose Over Public HTTPS (Free, Unlimited Bandwidth)

### Option A — Instant URL (No Account Needed)
```bash
./start_backend.sh --quick-tunnel
# or: docker compose --profile quick-tunnel up -d --build
#     docker compose logs -f cloudflared-quick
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

## 5. Build the Android App Pointing at Your Public URL
```bash
flutter build apk --release --dart-define=WAKIL_API_BASE_URL=https://api.yourdomain.com
```

## 6. Build Smaller CPU-Only Image (Optional)
```bash
docker build --build-arg TORCH_INDEX_URL=https://download.pytorch.org/whl/cpu -t wakil-ai-backend:cpu ./backend
```

- **Never commit, push, or bake `backend/.env` or personal SQLite DBs (`user_memory.db`, `user_cases.db`) into a Docker image.**
