# WakilAI — Oracle Cloud Always Free (ARM64) Deployment Guide

Runs **FastAPI + Qdrant Server (53,775 pts) + native SearXNG + Caddy auto-HTTPS** 24/7 with **no Docker**, secured by **Firebase Auth ID tokens**.

## 1. Create the Oracle VM (5 min)
1. In Oracle Cloud Console → **Compute → Instances → Create Instance**:
   - **Image:** Ubuntu 24.04 (or 22.04) Minimal **aarch64**
   - **Shape:** `VM.Standard.A1.Flex` — **2 OCPUs, 12 GB RAM** (fits pure Always Free; if you hit *Out of host capacity*, retry later or switch account to PAYG while staying inside Always Free limits + set a **\$1 budget alert**)
   - **Boot volume:** 50–100 GB (200 GB total is Always Free)
   - **SSH key:** Upload your key (e.g. `%USERPROFILE%\.ssh\oracle_wakil.pub`)
2. Open ingress ports in **VCN → Subnet → Security List → Ingress Rules**:
   - `0.0.0.0/0` TCP **`80`** (Let's Encrypt HTTP challenge)
   - `0.0.0.0/0` TCP **`443`** (HTTPS + WebSocket `/api/v1/live/ws`)
   - *Never* open `6333` (Qdrant), `8000` (FastAPI), or `8888` (SearXNG).

## 2. Upload Your Live Stack from Windows
From PowerShell inside the repo root:
```powershell
.\deploy\oracle\upload_from_windows.ps1 -VmIp "<PUBLIC_IP>" -KeyPath "$env:USERPROFILE\.ssh\oracle_wakil"
```
This uploads only the live runtime (~`880 MB` uncompressed: app code, `bm25_index.json`, SQLite DBs, templates, live Qdrant `storage/`, and private `backend/.env` with `chmod 600`). It skips `.venv` and the `1.08 GB` old backup folders.

## 3. Bootstrap the VM (No Domain Needed)
```powershell
ssh -i "$env:USERPROFILE\.ssh\oracle_wakil" ubuntu@<PUBLIC_IP> "bash ~/setup_vm.sh <PUBLIC_IP>"
```
This automatically:
- Installs Qdrant ARM64, native SearXNG, Python venv (CPU PyTorch), and Caddy
- Enables `FIREBASE_AUTH_REQUIRED=true` and `FIREBASE_PROJECT_ID=wakil-3a91d` on the server `.env` copy
- Creates `systemd` services (`wakil-qdrant`, `wakil-searxng`, `wakil-api`) that auto-restart on crash/reboot
- Provisions free Let's Encrypt TLS on **`https://<PUBLIC_IP>.nip.io`** with `flush_interval -1` (instant unbuffered SSE streaming + WebSockets)

## 4. Verify Auth & Health
```powershell
# Public health check (should return HTTP 200):
curl https://<PUBLIC_IP>.nip.io/health

# Protected route without token (should return HTTP 401!):
curl -X POST https://<PUBLIC_IP>.nip.io/api/v1/chat -H "Content-Type: application/json" -d '{"query":"hi"}'
```

## 5. Build the Android APK Pointing at the Public URL
```powershell
& "C:\Users\bhugo\flutter\bin\flutter.bat" build apk --release --dart-define=WAKIL_API_BASE_URL=https://<PUBLIC_IP>.nip.io
```
Every HTTP, SSE, Canvas, Memory, and Live WebSocket call now automatically attaches your signed-in user's **Firebase Auth ID token** (`Authorization: Bearer ...` / `?token=...`).

## Quick Maintenance Commands (on VM)
```bash
sudo systemctl status wakil-qdrant wakil-searxng wakil-api caddy
sudo journalctl -u wakil-api -f
sudo systemctl restart wakil-api
```
