# WakilAI — Sprint Backlog (`US-65+`)

Baseline: **`main` (`v1.0.15+16`)** — dual equal-priority GPU servers live (`desktop-3ep8fpk` CUDA and `homelab-1` AMD Radeon Vulkan), Firebase Admin SDK state sync & 25s activeness polling, backend-hosted in-app APK updater, Groq ultra-low-latency smart routing (`openai/gpt-oss-20b` + rolling pool), and FCM background chat-reply push notifications with detached mid-stream persistence.

> Note: Commit `Co-authored-by:` trailers should be used whenever multiple teammates collaborate on a change. Keep `backend/data/bm25_index.json`, `backend/data/releases/`, `backend/secrets/`, and `.qdrant-initialized` out of git commits.

---

## Assignments

### 1. Rishav Bhattarai (`rishavBhattarai`)
- **US-65 — Normalize `corpus_version` across CUDA & GGUF nodes**
  - File: `backend/app/pipeline.py` (`compute_corpus_version`)
  - Task: Canonicalize `embedding_model` family (e.g. `Qwen/Qwen3-Embedding-0.6B` and `Qwen3-Embedding-0.6B-GGUF` → `qwen3-embedding-0.6b`) so identical 748-doc / 53,775-chunk indexes report the same fingerprint and Admin Console clears the false `CORPUS DRIFT` badge.
  - Done when: Unit test confirms CUDA and GGUF model names produce the same `corpus_version` while different doc manifests still produce different hashes.
- **US-66 — Update default failover seed pool to `homelab-1`**
  - File: `lib/services/backend_discovery.dart` (`defaultFailoverPool`)
  - Task: Replace the retired `https://homelab.taild48847.ts.net` seed URL with `https://homelab-1.taild48847.ts.net` (equal priority alongside `https://desktop-3ep8fpk.taila38ac5.ts.net`).
  - Done when: Cold-start offline discovery tests pass with both live equal-priority URLs and `nodeLabel` displays cleanly without Primary/Backup tags.

### 2. Prasiddha Gautam (`Prasiddha`)
- **US-67 — Remove Firebase ID token from `/api/v1/live/ws` access logs**
  - Files: `backend/app/api/routes_live.py`, `lib/services/gemini_live_service.dart`
  - Task: Move WS authentication from the `?token=` query parameter to an `Authorization: Bearer` header or initial authenticated WS message (and add a uvicorn log filter redacting `token=` as defense-in-depth).
  - Done when: Live voice connects cleanly with zero JWTs appearing in `docker logs wakil-api`.
- **US-68 — Isolate legacy backend pytest suites onto `tmp_path`**
  - Files: `backend/tests/test_wakil_agent.py` (and any test constructing `WakilRAGPipeline` without explicit SQLite paths)
  - Task: Pass `tmp_path`-backed `memory_store`, `case_store`, `nkp_store`, and `template_store` so running `pytest` on Windows can never touch live `backend/data/*.db` mounted by Docker.
  - Done when: Running the full backend test suite leaves `backend/data/*.db` timestamps and checksums unchanged.

### 3. Prashna Bharati (`prashna`)
- **US-69 — FCM notification tap deep-link into target `chat_id`**
  - Files: `lib/main.dart`, `lib/view/dashboard/main_workspace_screen.dart`, `lib/services/push_notification_service.dart`
  - Task: Wire `onOpenChatId` callback so tapping a background `Wakil replied` notification opens the exact `chat_id` thread directly (including cold-start via `getInitialMessage()`).
  - Done when: Widget/unit test confirms tapping a notification payload with `chat_id` selects and loads that thread.
- **US-70 — In-app notification preferences toggle**
  - Files: `lib/view/settings/memory_personalization_screen.dart`, `lib/services/push_notification_service.dart`
  - Task: Add a compact toggle in Settings to enable/disable background chat-reply notifications (calls `POST` / `DELETE /api/v1/notifications/token` and persists preference locally).
  - Done when: Toggling off removes the FCM token from the backend and survives app restarts; toggling on re-registers it.

### 4. Bhugol Gautam (`Bhugol`)
- **US-71 — Permanent `/download` redirect for latest Android APK**
  - File: `backend/app/api/routes_app_update.py`
  - Task: Add `GET /download` (and `GET /api/v1/app/latest/download`) returning a `302` redirect to the active release's download URL so one permanent URL can be shared across all future releases.
  - Done when: `curl -I /download` returns `302` pointing to the latest published APK from `latest.json` / Firestore.
- **US-72 — Quiet SearXNG startup/engine warnings**
  - File: `docker/searxng/settings.yml`
  - Task: Disable unused/unconfigured engines (`ahmia`, `torch`, and either configure a valid `general.contact_url` or disable `wikipedia`/`wikidata`/`openstreetmap` if unused) without bypassing upstream rate limits/CAPTCHAs.
  - Done when: `wakil-searxng` logs no engine-registration errors on startup and returns clean web results.
- **US-73 — Scheduled push reminders for *peshi/tarekh* dates**
  - Files: `backend/app/firebase_state_sync.py`, `backend/app/api/main.py`
  - Task: Add an opt-in background check sending FCM reminders for upcoming court/case dates saved in `user_cases.db` / `/server_state/cases`.
  - Done when: Unit tests verify due-date matching, timezone handling (`Asia/Kathmandu`), and duplicate-send suppression.
