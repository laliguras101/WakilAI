# Wakil AI — Proceeding Sprint 5 Plan (`US-29` – `US-35`)

> **Sprint Focus:** Inline Citation Chips & Verbatim Statute Bottom Sheet
> **Scrum Master:** Rishav Bhattarai (`250362`, `@laliguras101`)
> **Sprint Target:** 7 User Stories | **12 Story Points** | **62 Estimated Hours**
> **Source Artifacts:** `WakilAI Project Backlogs (f).xlsx` (`Agile Sprint 5 Backlog`, `Agile User Story`), Figma (`29:238` `Wakil - Gemini Active Chat`, `29:938` `Wakil - Statute Citation Sheet`)

---

## 1. Sprint 5 Backlog & Team Allocation

| ID | User Story Title | SP | Owner | QA / Testing | Est. Hours (FE / BE / DB / QA) | Status |
|---|---|---|---|---|---|---|
| **US-29** | Grounding Chips – Tappable Inline Citation Badges | 2 | Prasiddha Gautam | Rishav Bhattarai | 10h (`3 / 3 / 3 / 1`) | To Do |
| **US-30** | Statute Sheet – Verbatim Statute Bottom Sheet | 2 | Rishav Bhattarai | Prashna Bharati | 10h (`3 / 3 / 3 / 1`) | To Do |
| **US-31** | Bilingual Law – Authentic Text & Translation Tabs | 2 | Prashna Bharati | Bhugol Gautam | 10h (`3 / 3 / 3 / 1`) | To Do |
| **US-32** | Precedent Note – Supreme Court Precedent Callout | 2 | Bhugol Gautam | Prasiddha Gautam | 10h (`3 / 3 / 3 / 1`) | To Do |
| **US-33** | Statute Sheet – One-Tap Statute Copy Button | 1 | Prasiddha Gautam | Rishav Bhattarai | 6h (`2 / 2 / 1 / 1`) | To Do |
| **US-34** | Canvas Bridge – Insert Citation to Drafting Canvas | 2 | Rishav Bhattarai | Prashna Bharati | 10h (`3 / 3 / 3 / 1`) | To Do |
| **US-35** | Statute Sheet – Scrim, Close Button & Drag Dismissal | 1 | Prashna Bharati | Bhugol Gautam | 6h (`2 / 2 / 1 / 1`) | To Do |

**Total:** `12` Story Points | `62` Hours (`5` Days @ `12.4h/day` ideal burn)

---

## 2. User Story Acceptance Criteria

1. **US-29 (`Grounding Chips`)**: Every law or NKP ruling cited in an assistant answer renders interactive monospace/capsule citation badges (e.g., `[Muluki Dewani 2074, Sec. 391]`, `[NKP 2078 Decision #10245]`) beneath the legal summary and inside numbered takeaway sub-cards (`US-25`).
2. **US-30 (`Statute Sheet`)**: Tapping any inline citation chip opens a contextual ~70% screen bottom sheet displaying Act No., Chapter, and Section (*Dafa*) provenance from the Nepal Law Commission corpus.
3. **US-31 (`Bilingual Law`)**: A segmented tab control (`नेपाली प्रमाणीकरण मूल पाठ` vs. `Authorized Translation`) switches immediately between the verbatim Nepali Devanagari statutory text and its English translation.
4. **US-32 (`Precedent Note`)**: When a Supreme Court (NKP) precedent links to the inspected statutory section, a dedicated *Supreme Court Precedent Note* callout renders the decision number, summary, and Bench type.
5. **US-33 (`One-Tap Copy`)**: Tapping **Copy Text** copies the active language view (Nepali *Dafa* or English translation) with canonical citation attribution to the clipboard and triggers a localized confirmation snackbar/toast.
6. **US-34 (`Canvas Bridge`)**: Tapping **Insert Quote into Drafting Canvas** appends the verified verbatim statutory citation/excerpt into the active `LegalDocument` draft (`/users/{userId}/legal_documents/{docId}`) or launches a draft pre-seeded with the quote.
7. **US-35 (`Sheet Dismissal`)**: The bottom sheet dismisses smoothly via dimmed backdrop scrim tap, header Close (`X`) button tap, or downward drag gesture back to the active chat thread.

---

## 3. Technical Execution Plan by Layer

### A. Frontend & Figma Alignment (`lib/view/`)
- **Figma Nodes:**
  - Active chat interactive citation cluster: Frame `29:238` (`29:267` `#E8E8E9` / `#EEEEEF` capsule pills with gavel/verified icon and trailing arrow).
  - Contextual Verbatim Statute Bottom Sheet: Frame `29:938` (`29:965` bottom sheet container, `29:967` drag handle, `29:969` header + `29:976` close icon, `29:979` provenance subheader + `29:986` segmented toggle, `29:991` scrollable body, `29:992` Nepali text block, `29:1016` English translation block, Copy & Canvas Bridge CTAs, `29:964` dimmed scrim).
- **Widget Updates:**
  - Upgrade static citation badges in `lib/view/dashboard/main_workspace_screen.dart` (`us17_citation_<messageId>_<i>`) and `lib/view/chat/widgets/statutory_takeaways_card.dart` (`statutory_takeaway_citation_<messageId>_<index>`) into accessible tappable buttons with `EN / ने` localized semantics.
  - Create a modular `StatuteCitationBottomSheet` widget under `lib/view/chat/widgets/` matching Swiss / Gemini Light Monochrome tokens (`AppColors`).

### B. Python FastAPI RAG & Corpus Backend (`backend/app/`)
- Extend citation provenance metadata surfaced via `RetrievedChunk` (`chunk_id`, `doc_id`, `act_name`, `category`, `language`, `section_num`, `section_title`, `citation_label`, `page_start`/`page_end`, `text`) in `backend/app/schemas.py`.
- Add section/citation detail lookup support so tapping a chip resolves full verbatim Nepali (*Devanagari*) and English section pairs plus linked NKP Supreme Court precedent summaries without hallucinating missing text.

### C. Dart Domain Models, Serialization & Firestore Rules (`lib/models/`, `lib/services/`, `firestore.rules`)
- Preserve the strict 9-field `ChatMessage` Firestore allowlist enforced by `firestore.rules` (`isValidChatMessage`: `userId`, `chatId`, `sender`, `content`, `citations`, `hasCanvasDoc`, `canvasDocId`, `flagged`, `createdAt`).
- Resolve verbatim statute lookup payloads via backend API + local cache, and route **Insert Quote into Drafting Canvas** updates cleanly into `/users/{userId}/legal_documents/{docId}` conforming to `LegalDocument` in `firebase-blueprint.json`.

### D. Verification & Responsive Gates
- Responsive Flutter widget tests at both `390x844` (mobile) and `800x600` (tablet) covering chip taps, bottom-sheet bilingual tab toggling, NKP precedent card visibility, clipboard copy feedback, canvas quote bridge, and all three dismissal paths (`scrim`, `X`, drag).
- Backend `pytest` coverage for section/citation lookup and bilingual statutory provenance, plus Sprint 5 peer-QA sign-offs per the backlog matrix above.
