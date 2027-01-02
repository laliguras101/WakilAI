# Wakil AI (वकिल AI)

**Legal Intelligence for Nepal** — Flutter 3 / Dart 3 mobile app paired with a FastAPI agentic Nepal-law backend combining Hybrid RAG (`53,775` indexed statutory chunks on standalone Qdrant Server), `1,074` structured Supreme Court NKP rulings, `138` official `.gov.np` legal document templates, live SearXNG web verification, **Gemini 4 / Gemini 3 + Gemma 4** adaptive difficulty routing, **Gemini 4 Live** continuous multimodal voice/video, Hermes-style personal memory, and deterministic Nepal legal calculators/case tracking.

---

## Complete Feature Inventory

### 1. Grounded Nepal Law Chat & Hybrid RAG
- **53,775 consolidated statutory chunks** across Nepalese Constitution, Muluki Civil/Criminal/Procedure Codes 2074, and Acts/Rules (English, Nepali Devanagari, and Romanized Nepglish).
- **Local GPU Hybrid Retrieval:** `Qwen/Qwen3-Embedding-0.6B` (`1024`-dim) dense vectors served from standalone Windows **Qdrant Server** (`http://127.0.0.1:6333`, no Docker) fused with BM25 via RRF (`k=60`), bilingual query expansion, and deterministic cross-feature reranking.
- **Verified Benchmarks:**
  - Curated 95-case suite: **`95/95 (100.00%)`** Act Recall@6, **`95/95 (100.00%)`** strict exact section Recall@6, **`MRR 0.9811`**, `0` misses.
  - Expanded 333-case blind benchmark (`205` distinct statutes + `108` golden + `20` adversarial abstentions): **`205/205 (100.00%)`** exact Act + Section Recall@6 (**`98.05%` Top-1**, **`MRR 0.9902`**, `EN 178/178`, `NE 27/27`, `1.53s` avg).
- **Empty-filter recovery & RAG safety nets:** mismatched LLM sub-filters (e.g. English `act_name` against Nepali-titled Acts) auto-retry unfiltered, and web-first statutory queries automatically attach consolidated local statutes.
- **Multi-layer grounding verifier (`grounding_verifier.py`):** verifies cited section/article numbers, durations, NPR amounts (including English/Nepali number words), deterministic `tool_evidence` outputs, sentence-level semantic claim support, and flags foreign-law leaks.
- **Strict abstention & current-facts verification:** native Windows **SearXNG** (`http://127.0.0.1:8888`, no Docker) verifies current officeholders/news/amendments and user corrections; foreign-law and imaginary-statute prompts refuse cleanly without citing foreign codes from memory.
- **Inline thinking trace & numbered takeaways:** collapsible Gemini-style thinking block with live tool steps, inline clickable citation badges (`StatuteCitationBottomSheet`), and scannable `01`–`03` statutory takeaway cards.

### 2. Adaptive Multi-Model Routing & Quota Failover
- **Gemini 4 / Gemini 3 primary + Gemma 4 massive-RPD fallback** (`backend/app/llm/providers.py`), matching `ThinkingLevel` (`MINIMAL` / `LOW` / `MEDIUM` / `HIGH`) to query difficulty:
  - **`high`** (Canvas drafts, petitions, PDFs/images, complex multi-statute): `gemini-4-helium` → `gemini-4-hydrogen` → `gemini-3.8-flash` → `gemini-3.6-flash` → `gemini-3.5-flash-lite` → `gemini-3.1-flash-lite` → `gemma-4-31b-it` → `gemma-4-26b-a4b-it` → `gemini-2.5-flash-lite`
  - **`medium`** (standard Nepal law Q&A): `gemini-4-helium` → `gemini-4-hydrogen` → `gemini-3.8-flash` → `gemini-3.6-flash` → `gemini-3.5-flash-lite` → `gemini-3.1-flash-lite` → `gemma-4-31b-it` → `gemma-4-26b-a4b-it` → `gemini-2.5-flash-lite`
  - **`low`** (general lookups): `gemini-3.5-flash-lite` → `gemini-3.1-flash-lite` → `gemini-4-helium` → `gemini-4-hydrogen` → `gemini-3.8-flash` → `gemini-3.6-flash` → `gemma-4-31b-it` → `gemma-4-26b-a4b-it` → `gemini-2.5-flash-lite`
  - **`minimal`** (greetings/casual chat): `gemini-3.5-flash-lite` → `gemini-3.1-flash-lite` → `gemma-4-31b-it` → `gemma-4-26b-a4b-it` → `gemini-4-helium` → `gemini-4-hydrogen` → `gemini-2.5-flash-lite`
- **Zero-quota models excluded** (`gemini-4-neon`, `gemini-4-carbon`, `gemini-3.1-pro`).
- **Gemma 4 `16K` TPM protection:** disables `thinking_config` and automatically compacts verbose tool payloads and older history so `gemma-4-31b-it` and `gemma-4-26b-a4b-it` (`14.4K` RPD) stay within budget.
- **Round-robin key pool & cooldowns:** supports `GEMINI_API_KEYS` + `GEMINI_API_KEY` in gitignored `backend/.env` with automatic `429`/quota/`403` cooldowns and all-key secret scrubbing in error messages.

### 3. Wakil Live (`gemini-4-live` Continuous Multimodal Voice & Video)
- **Inline Gemini-style Live prompt bar** (no separate blocking modal) with fullscreen camera preview toggle, screen-awake handling, speaker routing, minimal haptics/SFX, portrait lock, and live scrollable captions.
- **On-demand video (proactive video disabled):** streams camera frames when video is turned on so Wakil sees documents/contracts/notices when asked, without unsolicited proactive interruptions.
- **Continuous talking (cloud only, no local AI):** `sessionResumption` + `contextWindowCompression` sliding window (`25,600` → `12,800` tokens), transparent server-side `goAway`/drop auto-reconnect (`MAX_SEAMLESS_RECONNECTS = 6`), `NON_BLOCKING` async tool calls with automatic fallback, and key-pool failover.
- **Per-chat conversation memory across close & reopen:** caches `resumeHandle` per `chatId` (including newly created threads) and seeds the last 40 voice + typed chat messages via a `history` frame (`hasHistory=1`) plus SQLite `get_recent_turns()` fallback if new messages were typed, a handle expired, or the app restarted.
- **Wakil STT biasing & clean output:** biases transcription toward `"Wakil"` / `"वकिल"` (normalizing `"वाकिल"`/`"वकील"`/`"Vakil"`/`"Bakil"` to `"वकिल"`), strips `<canvas-doc>` / `<canvas>` / XML tags on both backend (chunk-boundary safe) and client, and never reads raw markup aloud.
- **Full chat sync:** every completed Live turn persists straight into the normal chat thread and Recent Chats.

### 4. Canvas Legal Document Drafting & `138` Official `.gov.np` Templates
- **Gemini-style Canvas documents (`<canvas-doc>`):** single-turn research-first drafting shows **Facts identified / Not known** + cited **कानुन & नजिर**, followed by a complete ready-to-use Markdown document with `[PLACEHOLDER]` blanks (zero invented facts), follow-up clause editing, versioning, and Unicode DOCX/PDF export.
- **Multimodal Document Extraction:** upload images, PDFs, DOCX, or text files from the `+` menu; supports multimodal OCR on scanned PDFs/images and opens extracted content directly in Canvas.
- **`138` cached official Nepal templates (`backend/data/templates.db` + `templates_files/`):**
  - `16` authoritative bilingual Nepal statutory blueprints.
  - `122` downloaded official `.gov.np` forms (Supreme Court A2JC `~74` District Court `.docx` formats, Form 16 Free Legal Aid, Form 39 Guardian, Schedule 5 FIR PDF, `25` OCR Schedules `अनुसूची १–२८क` for MOA/AOA, OCR Company Directives 2072 2nd Amend, Lalitpur MC Rental Tax 2080, DAO Kathmandu/Siraha NGO Statutes, DAO Bhaktapur Minor ID DOCX/PDF, Land Survey Rules 2058, Legal Drafting LED 210).
  - Live `.gov.np` discovery & auto-download via SearXNG (no approval needed), SSRF/size/CAPTCHA guards, Devanagari URL handling, **Preeti legacy-font detection**, and **repealed-statute warnings** (`Contract Act 2056` / `Muluki Ain 2020` → `Muluki Civil Code 2074`).
  - Integrated `"Browse official templates"` picker inside the Canvas dialog.

### 5. Structured Supreme Court NKP Precedents (`1,074` Rulings)
- SQLite + FTS5 store (`backend/data/nkp_cache.db`) holding **`1,074` real structured Supreme Court decisions** spanning **BS 2028–2082** parsed from `nkp.gov.np/full_detail/{id}` (Decision No., BS year, volume/issue, case number, bench/judges, parties, cited precedents, related laws, holding excerpt) with zero generic stubs.
- Runs in the background alongside statutory RAG searches, supports bilingual EN→NP FTS5 expansion, and grows automatically on live queries.

### 6. Agentic Legal OS Tools (Chat & Live Voice — Zero Extra UI Clutter)
All Hello Wokil-style workflows work purely by asking Wakil in English, Nepali, or Nepglish:
- **`nepal_legal_calculator`**: progressive CPC 2074 court-fee slabs (`Sec. 69/70/73/74/76`), Hill/Terai/sq ft/sq m land converter, bilingual EN/NP lakh-crore amount-in-words, exact **BS ↔ AD** date conversion (`nepali-datetime`), `myad_deadline` (with Saturday/holiday note), and `days_between` (`हदम्याद` check).
- **`search_nkp_precedents`**: keyword or `नि.नं.` lookup plus side-by-side comparison of two NKP decisions.
- **`lookup_legal_glossary`**: 60+ curated EN/NP/Romanized Nepal legal terms for definitions and legal translation (`Legal terms matched`).
- **`validate_company_registration`**: Companies Act 2063 Private Ltd validation (1–101 shareholders, 1–11 directors, capital hierarchy, share math, Sec. 12 restrictions, OCR fee estimate) prior to MOA/AOA drafting.
- **`manage_cases`**: per-user SQLite tracker (`मुद्दा`, `पेशी`, `तारेख`, `म्याद`, reschedule history, `today`, outcome logging) + `check_peshi` live public cause-list search on `supremecourt.gov.np` (confirmation required before updating dates).
- **Structured formats & study mode:** IRAC legal analysis, FIRAC case briefs, judgment summaries (`Case / Parties / Main issue / Finding / Basis / Next step`), study guides, FAQs, flashcards, and MCQ practice.
- **Gemini-style clarifying questions:** asks 1–2 short questions with **`A / B / C` quick-pick options** (or concise spoken choices in Live voice) whenever key facts are missing.

### 7. Hermes-Style Personal Memory & Gemini-Style UX
- Per-user bounded SQLite + FTS5 memory (`user` profile + `memory` facts, sensitive-data guard, pinned entries, one-tap Undo, pause/clear controls, episodic `session_search`).
- Clean, minimal Gemini-style light monochrome chat UI: removable personalized suggested topics, sleek new-chat greeting, smooth swipe-to-open Recent Chats drawer with detailed previews, sign-out confirmation, `+` upload menu (images, PDFs, DOCX, files, Canvas), and bilingual **`EN | ने`** toggle.

---

## Tech Stack & Dependencies

- **Framework:** Flutter (`>=3.47.0`, verified on Flutter `3.47.5`) / Dart (`^3.13.4`)
- **Application Package:** `wakil_ai` (`version: 1.0.0+1`)
- **Android Application ID:** `np.gov.wakil.wakil_ai` (`android/app/build.gradle.kts`)
- **Core Packages (`pubspec.yaml`):**
  - `firebase_core: ^5.2.0` (`5.2.0` locked)
  - `firebase_auth: ^7.1.0` (`7.1.0` locked)
  - `cloud_firestore: ^7.2.0` (`7.2.0` locked)
  - `google_sign_in: ^7.2.0` (`7.2.0` locked)
  - `flutter_secure_storage: ^11.2.0` (`11.2.0` locked)
  - `cupertino_icons: ^1.0.8`
- **Dev Dependencies:**
  - `flutter_test` (SDK)
  - `flutter_lints: ^6.0.0`

---

## Phase 0 Architecture

```text
WakilAI/
├── .env.example                            # Optional local Firebase/emulator overrides (never commit .env)
├── .gitignore                              # Ignores .env, keystores, service-account JSONs, .firebase/, node_modules/
├── firebase.json                           # Named Firestore DB binding + local emulator config (127.0.0.1:8085)
├── firestore.rules                         # Default-deny owner-scoped security rules & schema validators
├── firebase-blueprint.json                 # Entity schemas for all 7 user-scoped Firestore collections
├── firestore.test.js                       # Node.js (@firebase/rules-unit-testing) Firestore security rules suite
├── pubspec.yaml / pubspec.lock             # Flutter & Firebase dependencies
├── android/app/build.gradle.kts            # Android namespace & applicationId: np.gov.wakil.wakil_ai
├── lib/
│   ├── main.dart                           # main() -> FirebaseBootstrap.initializeSafely(), WakilApp, Light Monochrome ThemeData, service-wired routing
│   ├── constants/
│   │   └── app_colors.dart                 # AppColors Swiss / Gemini Light Monochrome tokens & semantic aliases
│   ├── services/
│   │   ├── services.dart                   # Barrel export for Wakil backend/session services
│   │   ├── dictation_service.dart          # US-18 Speech-to-Text dictation, EN/NP locale & VOICE persistence
│   │   ├── firebase_bootstrap.dart         # FirebaseBootstrap (live init + deterministic localFallback)
│   │   ├── auth_service.dart               # WakilAuthRepository & AuthService (Auth, Google, OTP, Recovery, Test Mode)
│   │   ├── session_service.dart            # SessionService, ResilientSecureStorage, Remember Device & Revocation
│   │   └── role_routing_service.dart       # RoleRoutingService (US-14 Admin vs Citizen resolution)
│   └── view/
│       ├── onboarding/
│       │   ├── splash_screen.dart          # US-01 Splash screen & emblem branding
│       │   └── legal_disclaimer_sheet.dart # US-02 & US-03 Mandatory legal disclaimer & consent checkbox
│       ├── authentication/
│       │   ├── login_screen.dart           # US-04..US-07 Sign In, Remember Device, Skip Auth (Test Mode)
│       │   ├── registration_screen.dart    # US-08 Sign Up form with +977 Nepali phone validation
│       │   ├── otp_verification_screen.dart# US-09..US-11 6-digit OTP card, 120s timer, resend & Clear Code
│       │   ├── password_recovery_screen.dart# US-12 & US-13 Identity verification, 4-bar gauge & revocation
│       │   └── widgets/
│       │       └── social_media_card.dart  # US-06 Google Sign-In pill card
│       └── dashboard/
│           ├── main_workspace_screen.dart  # US-14 Citizen / Legal Advocate workspace
│           └── admin_workspace_screen.dart # US-14 System Administrator workspace
└── test/
    ├── widget_test.dart                    # Sprint 1–2 user story widget test suite (US-01–US-14)
    ├── dynamic_user_flow_test.dart         # End-to-end CUJ widget verification journeys
    └── phase0_alignment_test.dart          # Phase 0 design-token, service, and responsive flow alignment tests
```

---

## Swiss / Gemini Light Monochrome Design Tokens

`lib/constants/app_colors.dart` (`AppColors`) defines the **Swiss / Gemini Light Monochrome** token palette, mapped in `lib/main.dart` (`_buildLightMonochromeTheme()` -> `ThemeData` with `useMaterial3: true`, `Brightness.light`, `ColorScheme.light(...)`, pill-shaped button themes, `#F3F3F4` inputs, and `#000000` checkboxes/switches):

### Surface Hierarchy

| Hex | `AppColors` Constant | Role / Usage |
|---|---|---|
| `#FFFFFF` | `surfacePure` (alias `surfaceCard`) | Primary scaffold canvas, elevated modal/sheet cards, header fill |
| `#F9F9FA` | `surfaceCanvas` (alias `surfaceBackground`) | Subtle off-white canvas and backdrop surface |
| `#F3F3F4` | `surfaceLow` | Form inputs, starter prompt chips, Google pill, OTP digit pills, KPI/service cards, accordion, security card, emblem squircle |
| `#EEEEEF` | `surfaceContainer` | Trust/status/role/peak pills (`CONSTITUTION • MULUKI CODES`, `All Systems Operational`, `ADMIN`, `Peak: Friday`) |
| `#E8E8E9` | `surfaceHigh` | Active/focused OTP digit box, `+977` phone prefix chip, password reset icon circle |
| `#E2E2E3` | `surfaceHighest` (alias `borderSubtle`) | 1px dividers, secondary outline/fill pills (`View Ingestion & Error Logs`), unfilled strength bars, progress tracks, non-peak chart bars |

### Inks, Outlines & Semantic Tokens

| Hex | `AppColors` Constant | Role / Usage |
|---|---|---|
| `#000000` | `primaryBlack` | Primary pill CTAs, brand emblem circles, active status dots, waveform button, filled strength bars, active checkbox/switch, peak chart bar |
| `#1A1C1D` | `textPrimary` | Display/section headings, body input text, KPI values, active navigation labels |
| `#47464B` | `textOnVariant` | Registration field labels, KPI titles/sublabels, inactive navigation labels, jurisprudence pill text |
| `#5D5E66` | `textSecondary` | Subtitles, helper copy, `Ask Wakil...` placeholder, secondary links |
| `#77767B` | `textMuted` | Input placeholders, `SUGGESTED TOPICS`, footer disclaimer, unfilled OTP `·` indicator |
| `#C8C5CB` | `outlineVariant` | Bottom-sheet drag handle (rendered at `0.60` opacity) |
| `#BA1A1A` | `crimsonError` (alias `crimsonRed`) | Validation error messages, alert icons, error status dots |
| `#93000A` | `onErrorContainer` | Text inside error/alert banners |
| `#FFDAD6` | `errorContainer` | Background fill for error/alert banners |

### Google 4-Color Brand Mark (`SocialMediaCard`)

| Hex | `AppColors` Constant | Role / Usage |
|---|---|---|
| `#4285F4` | `googleBlue` | Google "G" mark — blue segment |
| `#34A853` | `googleGreen` | Google "G" mark — green segment |
| `#FBBC05` | `googleYellow` | Google "G" mark — yellow segment |
| `#EA4335` | `googleRed` | Google "G" mark — red segment |

---

## Firebase Setup & Android Guardrail

### 1. Android `applicationId` Guardrail (`np.gov.wakil.wakil_ai`)

`android/app/build.gradle.kts` sets:

```kotlin
namespace = "np.gov.wakil.wakil_ai"
defaultConfig {
    applicationId = "np.gov.wakil.wakil_ai"
}
```

> **WARNING:** **Never** copy the legacy Android/Kotlin `google-services.json` (`package_name: "com.aistudio.wakillegal.nplk7q"`) into `android/app/`. A mismatched `google-services.json` package name breaks Android Gradle builds. Always generate Firebase config specifically for `np.gov.wakil.wakil_ai`.

### 2. Configuring Live Firebase with `flutterfire configure`

To attach your Firebase project for live Authentication and Firestore:

1. Install and authenticate the Firebase CLI and FlutterFire CLI:
   ```bash
   dart pub global activate flutterfire_cli
   firebase login
   ```
2. Run FlutterFire configuration targeting `np.gov.wakil.wakil_ai`:
   ```bash
   flutterfire configure --project=wakil-3a91d --android-package-name=np.gov.wakil.wakil_ai
   ```
   This binds `wakil-3a91d` and generates `lib/firebase_options.dart` plus `android/app/google-services.json` for `np.gov.wakil.wakil_ai`.

### 3. Cloud Firestore Database, Rules & Blueprint

- **Cloud Firestore (`firebase.json` & `FirebaseBootstrap`):**
  - Project: `wakil-3a91d` · Database ID: `(default)` (`asia-south1` Mumbai)
  - Configured in `firebase.json` under `firestore[0].database` and referenced by `FirebaseBootstrap.defaultFirestoreDatabaseId` (`lib/services/firebase_bootstrap.dart`).
  - `FirebaseBootstrap.firestoreOrNull()` retrieves `FirebaseFirestore.instanceFor(app: targetApp, databaseId: databaseId ?? _state.firestoreDatabaseId)`.
- **Security Rules (`firestore.rules`):**
  - Enforces a global default-deny (`match /{document=**} { allow read, write: if false; }`) and owner-only (`isOwner(userId)` + `isValidId(...)`) access under `/users/{userId}` with strict field whitelists (`hasAll` / `hasOnly`), type/bound validation, timestamp guards (`<= request.time`), and a parent-existence gate on chat messages (`exists(/databases/$(database)/documents/users/$(userId)/chats/$(chatId))`).
- **Schema Blueprint (`firebase-blueprint.json`):**
  - Defines the 7 user-scoped entities and Firestore paths:
    - `/users/{userId}/chats/{chatId}` (`ChatSession`)
    - `/users/{userId}/chats/{chatId}/messages/{messageId}` (`ChatMessage`)
    - `/users/{userId}/documents/{docId}` (`LegalDocument`)
    - `/users/{userId}/corpus/{corpusId}` (`CorpusDocument`)
    - `/users/{userId}/managed_users/{managedUserId}` (`ManagedUser`)
    - `/users/{userId}/flagged_audits/{auditId}` (`FlaggedAudit`)
    - `/users/{userId}/settings/{settingId}` (`SystemConfig`)

### 4. Local Environment Overrides (`.env.example`)

- Firebase AI Logic (`Firebase.ai`) uses App Check, so no client-side `GEMINI_API_KEY` is required.
- For optional local overrides, copy `.env.example` to `.env` (never commit `.env` — `.gitignore` ignores `.env` and `.env.*` while preserving `!.env.example`):
  - `GCP_PROJECT`
  - `FIRESTORE_EMULATOR_HOST=127.0.0.1:8085`
  - `FIREBASE_PROJECT_ID`
  - `FIREBASE_API_KEY`
  - `FIREBASE_APP_ID`
  - `FIREBASE_MESSAGING_SENDER_ID`

### 5. Offline & `Skip Auth (Test Mode)` Local Fallback

Wakil is designed to run cleanly without crashing when `google-services.json` or `firebase_options.dart` is absent, when offline, in `Skip Auth (Test Mode)`, or in headless `flutter test`:

- **`FirebaseBootstrap.initializeSafely(...)`** catches configuration, plugin, and platform-channel errors and transitions to `FirebaseBackendMode.localFallback`.
- **`AuthService` (`WakilAuthRepository`)** uses live `FirebaseAuth` and `GoogleSignIn` when `FirebaseBootstrap.authOrNull` is available, and automatically switches to deterministic local/offline behavior otherwise (or via `AuthService.localFallback(...)`).
- **`SessionService` (`ResilientSecureStorage`)** wraps `FlutterSecureStorage` (`AndroidOptions(storageNamespace: 'wakil_ai_session')`) and transparently switches to `InMemoryKeyValueStore` / in-memory fallback when native platform channels are unavailable.
- **`Skip Auth (Test Mode)`** (`Explore in Test Mode` on `SplashScreen`, `Skip Auth (Test Mode)` on `LegalDisclaimerSheet` and `LoginScreen`) enters the workspace immediately via `AuthService.enterTestMode(...)` with `isTestMode: true` and `rememberDevice: false`.

---

## Implemented User Stories (`US-01`–`US-14`)

| Story | Area | Summary of Implementation |
|---|---|---|
| **US-01** | Onboarding Splash | `SplashScreen` displays the Scales of Justice emblem (`Key('splash_emblem')`), `'Wakil'` title (`Key('app_title')`), `'Legal Intelligence for Nepal'` tagline (`Key('app_tagline')`), statutory scope pill (`CONSTITUTION • MULUKI CODES`), `'Get Started'` CTA (`Key('get_started_button')`), and `'Explore in Test Mode'` (`Key('skip_to_test_mode')`). |
| **US-02** | Legal Disclaimer Sheet | `LegalDisclaimerSheet` presents the informational-only AI legal notice (`Key('disclaimer_title')`) and an expandable statutory scope accordion (`Key('scope_accordion_toggle')`) referencing the Constitution of Nepal and Muluki Codes. |
| **US-03** | Consent Validation | Mandatory `Checkbox` (`Key('consent_checkbox')`, defaulting to `false`) blocks `'Accept & Continue'` (`Key('accept_continue_button')`) with `'You must agree to the Terms & Legal Disclaimer to continue.'` until checked; consent persistence is supported in `SessionService` (`hasAcceptedDisclaimer` / `setDisclaimerAccepted`). |
| **US-04** | Sign-In Form | `LoginScreen` validates non-empty email/phone (`Key('email_phone_input')`) and password (`Key('password_input')`, minimum 6 characters); `AuthService.signInWithIdentifierAndPassword` enforces email/`+977` phone format and credential authentication. |
| **US-05** | Password Visibility Toggle | Interactive eye-icon toggle (`Key('password_visibility_toggle')` on `LoginScreen`, `Key('registration_password_toggle')` on `RegistrationScreen`, `Key('recovery_password_toggle')` on `PasswordRecoveryScreen`). |
| **US-06** | Google One-Tap / OAuth | `SocialMediaCard` (`Key('google_signin_button')`) triggers `AuthService.signInWithGoogle` (live credential flow when Firebase is configured, deterministic fallback otherwise). |
| **US-07** | **Remember Device & Test Mode** | `LoginScreen` provides the `'Remember Device'` checkbox (`Key('remember_device_checkbox')`) alongside `'Skip Auth (Test Mode)'` (`Key('skip_auth_test_mode_button')`). `SessionService` (`saveSession`, `restoreRememberedSession`, `getRememberDevicePreference`) and `AuthService` (`restoreSession`, `enterTestMode`) back encrypted device persistence and immediate non-remembered test-mode entry, while `WakilApp` persists session state via `SessionService` and routes directly to the workspace. |
| **US-08** | User Registration | `RegistrationScreen` validates Full Name, email format, and 10-digit Nepali mobile numbers starting with `98` or `97` (normalized to `+977XXXXXXXXXX` via `AuthService.normalizeNepaliPhone`), plus password length, before advancing to OTP verification. |
| **US-09** | 6-Digit SMS OTP Card | `OtpVerificationScreen` renders an elevated OTP card (`Key('otp_card')`) with 6 auto-advancing single-digit fields (`Key('otp_box_0')`–`Key('otp_box_5')`) and `Verify & Proceed` (`Key('otp_verify_button')`). |
| **US-10** | Countdown Timer & Resend | Live 120-second countdown (`Key('otp_timer_text')`) disables `'Resend via SMS'` (`Key('otp_resend_button')`) until reaching `00:00`, then resets the timer and shows `'A new 6-digit security OTP was sent to ...'`. |
| **US-11** | **Clear Code Action** | `'Clear Code'` (`Key('otp_clear_button')`) clears all 6 OTP digit controllers, clears error state, and returns keyboard focus to the first box (`otp_box_0`). |
| **US-12** | **Dual Identity Verification & 4-Bar Strength Gauge** | `PasswordRecoveryScreen` enforces Step 1 email/`+977` identity verification (`Key('recovery_identity_input')`, `Key('recovery_verify_identity_button')`, rendering `'Identity verified for <identity>...'`) before unlocking Step 2 with a live 4-bar strength gauge (`Key('password_strength_gauge')`, `Key('password_strength_label')`: `None`, `Weak`, `Fair`, `Strong`, `Very Strong`). |
| **US-13** | **Global Session Revocation** | `PasswordRecoveryScreen` provides `'Global Session Revocation'` (`Key('global_session_revocation_switch')`, default `true`). On reset, `SessionService.revokeAllSessions` increments `revocationEpoch`, clears persisted session records and remembered identifiers, rotates `deviceId`, signs out Firebase Auth, and triggers any configured `RemoteSessionRevocationHook`. |
| **US-14** | **Role-Based Workspace Routing** | `RoleRoutingService` and `WakilApp` deterministically route identifiers containing `'admin'` or ending with `'@wakil.gov.np'` (or Firestore `managed_users` records with `accountStatus == 'ADMIN'`) to `AdminWorkspaceScreen` (`Key('admin_workspace_screen')`, `'Admin Console Workspace'`), and all other users to `MainWorkspaceScreen` (`Key('citizen_workspace_screen')`, `'Main Legal Workspace'`). |
| **US-18** | **Speech-to-Text Voice Dictation** | `DictationService` (`MethodChannelSpeechEngine` + `FallbackSpeechEngine`), `FloatingPromptBar`, and `MainWorkspaceScreen` support Nepali (`ne-NP`) and English (`en-US`) dictation from the prompt bar Mic button (`Key('us17_mic_button')`), persist `preferredLanguage` (`EN`/`NP`) in `SystemConfig`, log `VOICE` messages to Firestore `ChatSession`/`ChatMessage`, and expose `/api/v1/dictation/normalize` in FastAPI. |
| **US-21** | **Bilingual Localization (`EN / ने`)** | Drawer footer pill toggle (`EN \| ने`) switches UI labels across `MainWorkspaceScreen` and `FloatingPromptBar` immediately, syncs `preferredLanguage` across Firestore `/users/{uid}/settings/preferences` and local secure storage, resets cleanly on sign-out, and propagates language selection to FastAPI RAG requests. |
| **US-25** | **Numbered Statutory Takeaways (`01`–`03`)** | `StatutoryTakeaway`, `StatutoryTakeawayParser`, Python RAG `extract_statutory_takeaways`, and Figma `29:238` `StatutoryTakeawaysSection` render scannable `01`, `02`, `03` statutory mandate sub-cards with highlight tags and citations while preserving strict 9-field Firestore `ChatMessage` rules. |

---

## Proceeding Sprint Plan — Sprint 5 (`US-29` – `US-35`)

> **Sprint Goal:** Inline Citation Chips & Verbatim Statute Bottom Sheet (`12` SP, `62h`, Scrum Master: Rishav Bhattarai / `@laliguras101`)
> Full technical plan & layer breakdown: [docs/sprint5_plan.md](docs/sprint5_plan.md)

| Story | Summary | SP | Owner | Testing |
|---|---|---|---|---|
| **US-29** | Grounding Chips – Tappable Inline Citation Badges | 2 | Prasiddha Gautam | Rishav Bhattarai |
| **US-30** | Statute Sheet – Verbatim Statute Bottom Sheet | 2 | Rishav Bhattarai | Prashna Bharati |
| **US-31** | Bilingual Law – Authentic Text & Translation Tabs | 2 | Prashna Bharati | Bhugol Gautam |
| **US-32** | Precedent Note – Supreme Court Precedent Callout | 2 | Bhugol Gautam | Prasiddha Gautam |
| **US-33** | Statute Sheet – One-Tap Statute Copy Button | 1 | Prasiddha Gautam | Rishav Bhattarai |
| **US-34** | Canvas Bridge – Insert Citation to Drafting Canvas | 2 | Rishav Bhattarai | Prashna Bharati |
| **US-35** | Statute Sheet – Scrim, Close Button & Drag Dismissal | 1 | Prashna Bharati | Bhugol Gautam |

---

## Development & QA Verification Commands

Run these commands from the repository root (`WakilAI/`):

### 1. Install Flutter Dependencies

```bash
flutter pub get
```

### 2. Static Analysis

```bash
flutter analyze
```

Verified clean (`No issues found!`) across the workspace.

### 3. Automated Widget, Service & Alignment Tests

```bash
flutter test
```

Executes the full automated suite across all three test files:

- `test/widget_test.dart` — Sprint 1–2 user story widget tests (`US-01`–`US-14`)
- `test/dynamic_user_flow_test.dart` — End-to-end Critical User Journey (CUJ) flows
- `test/phase0_alignment_test.dart` — Phase 0 design-token assertions, service unit tests (`FirebaseBootstrap`, `SessionService`, `RoleRoutingService`, `AuthService.localFallback`), and responsive (`390x844` & `800x600`) widget alignment tests
- `test/rishav_bhattarai_sprint3_qa_test.dart` — Sprint 3 QA verification suite (`US-15`, `US-17`, `US-18`)

### 4. Firestore Security Rules Emulator Tests (`firestore.test.js`, port `8085`)

`firebase.json` binds the Firestore emulator to `127.0.0.1:8085`. Install `@firebase/rules-unit-testing` locally (ignored via `node_modules/` in `.gitignore`) and run `firestore.test.js` with the Firebase emulator:

```bash
npm install --no-save @firebase/rules-unit-testing
firebase emulators:exec --only firestore "node --test firestore.test.js"
```

If the Firestore emulator is already running on `127.0.0.1:8085`:

```bash
node --test firestore.test.js
```
