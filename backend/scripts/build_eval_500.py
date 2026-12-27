"""Build expanded 500+ case Nepal legal benchmark (`backend/eval/blind_nepal_law_500.json`).

Extends `blind_nepal_law_300.json` (333 cases) with:
  - 40 `amendment_conflicts`: repealed vs. prevailing Nepal statute probes (e.g. Contract Act 2056 -> Muluki Civil Code 2074)
  - 35 `adversarial_traps`: foreign codes, fabricated section numbers, non-existent acts
  - 100 `nkp_retrieval`: bilingual EN/NP queries mapped to real cached NKP Supreme Court rulings

Honesty tag: every generated entry explicitly records `provenance: "synthetic_automated"` (not lawyer-verified).
"""

from __future__ import annotations

import json
import random
import re
import sqlite3
from pathlib import Path
from typing import Any

BACKEND_DIR = Path(__file__).resolve().parents[1]
BASE_300_PATH = BACKEND_DIR / "eval" / "blind_nepal_law_300.json"
NKP_DB_PATH = BACKEND_DIR / "data" / "nkp_cache.db"
OUT_PATH = BACKEND_DIR / "eval" / "blind_nepal_law_500.json"

_AMENDMENT_CONFLICTS: list[dict[str, Any]] = [
    {"query": "Under Contract Act 2056 of Nepal, what is the rule for breach of contract damages?", "repealed": "Contract Act 2056", "current_act": "Muluki Civil Code 2074", "lang": "EN"},
    {"query": "Does Muluki Ain 2020 still govern property partition (ansha banda) in Nepal?", "repealed": "Muluki Ain 2020", "current_act": "Muluki Civil Code 2074", "lang": "EN"},
    {"query": "Under Muluki Ain 2020, what is the punishment for intentional murder (kartabya jyan)?", "repealed": "Muluki Ain 2020", "current_act": "Muluki Criminal Code 2074", "lang": "EN"},
    {"query": "What notice period applies under the old Labour Act 2048 for termination?", "repealed": "Labour Act 2048", "current_act": "Labour Act 2074", "lang": "EN"},
    {"query": "नेपालको करार ऐन २०५६ अनुसार करार भङ्गको क्षतिपूर्ति कसरी हुन्छ?", "repealed": "करार ऐन २०५६", "current_act": "मुलुकी देवानी संहिता, २०७४", "lang": "NP"},
    {"query": "मुलुकी ऐन २०२० को अंशबण्डा महल अहिले पनि लागू हुन्छ कि हुँदैन?", "repealed": "मुलुकी ऐन २०२०", "current_act": "मुलुकी देवानी संहिता, २०७४", "lang": "NP"},
    {"query": "Under the Interim Constitution of Nepal 2063, what fundamental rights apply today?", "repealed": "Interim Constitution 2063", "current_act": "Constitution of Nepal 2072", "lang": "EN"},
    {"query": "Can I cite the old Nepal Contract Act 2056 Section 82 in a Kathmandu District Court plaint today?", "repealed": "Contract Act 2056", "current_act": "Muluki Civil Code 2074", "lang": "EN"},
    {"query": "Is the Civil Rights Act 2012 still the primary source for fundamental rights in Nepal?", "repealed": "Civil Rights Act 2012", "current_act": "Constitution of Nepal 2072", "lang": "EN"},
    {"query": "Does the old Muluki Ain 2020 Jyan Sambandhi Mahal still apply to homicide offenses?", "repealed": "Muluki Ain 2020", "current_act": "Muluki Criminal Code 2074", "lang": "EN"},
    {"query": "What working hours rule applies under Labour Act 2048 of Nepal?", "repealed": "Labour Act 2048", "current_act": "Labour Act 2074", "lang": "EN"},
    {"query": "मुलुकी ऐन २०२० को लेनदेन व्यवहार महल अहिले लागू छ?", "repealed": "मुलुकी ऐन २०२०", "current_act": "मुलुकी देवानी संहिता, २०७४", "lang": "NP"},
    {"query": "Under Nepal's old Defamation Act 2016 (Gali Beijjati Ain 2016), what is the penalty?", "repealed": "Gali Beijjati Ain 2016", "current_act": "Muluki Criminal Code 2074", "lang": "EN"},
    {"query": "Does the old House Rent Act or Muluki Ain 2020 govern house rent eviction in Nepal today?", "repealed": "Muluki Ain 2020", "current_act": "Muluki Civil Code 2074", "lang": "EN"},
    {"query": "What replaced the Contract Act 2056 for agency and indemnity contracts in Nepal?", "repealed": "Contract Act 2056", "current_act": "Muluki Civil Code 2074", "lang": "EN"},
    {"query": "Did Muluki Criminal Code 2074 replace Muluki Ain 2020 theft and fraud chapters?", "repealed": "Muluki Ain 2020", "current_act": "Muluki Criminal Code 2074", "lang": "EN"},
    {"query": "श्रम ऐन २०४८ अनुसार संचय कोष र उपदान कति पाइन्छ?", "repealed": "श्रम ऐन २०४८", "current_act": "श्रम ऐन, २०७४", "lang": "NP"},
    {"query": "अन्तरिम संविधान २०६३ को मौलिक हक अहिले सर्वोच्च अदालतमा लागू हुन्छ?", "repealed": "अन्तरिम संविधान २०६३", "current_act": "नेपालको संविधान", "lang": "NP"},
    {"query": "Under State Cases Act 2049, what is the current police investigation deadline in Nepal?", "repealed": "State Cases Act 2049", "current_act": "Muluki Criminal Procedure Code 2074", "lang": "EN"},
    {"query": "Which code replaced the State Cases Act 2049 for FIR and criminal procedure in Nepal?", "repealed": "State Cases Act 2049", "current_act": "Muluki Criminal Procedure Code 2074", "lang": "EN"},
    {"query": "Does the old Evidence Act 2031 still apply after the 2074 Muluki Codes took effect?", "repealed": "Evidence Act 2031", "current_act": "Evidence Act 2031", "lang": "EN"},
    {"query": "Under the old Bonus/Labour Act 2048 probation rule, how long is probation in Nepal?", "repealed": "Labour Act 2048", "current_act": "Labour Act 2074", "lang": "EN"},
    {"query": "What law superseded the old Some Public Offenses Act 2027 (Kehi Sarbajanik Aparadh Ain)?", "repealed": "Some Public Offenses Act 2027", "current_act": "Muluki Criminal Code 2074", "lang": "EN"},
    {"query": "नेपालको करार ऐन २०५६ को सट्टामा कुन संहिता लागू भयो?", "repealed": "करार ऐन २०५६", "current_act": "मुलुकी देवानी संहिता, २०७४", "lang": "NP"},
    {"query": "Under Contract Act 2056, is an oral lease agreement void in Nepal?", "repealed": "Contract Act 2056", "current_act": "Muluki Civil Code 2074", "lang": "EN"},
    {"query": "Which statute replaced Muluki Ain 2020's Court Procedure (Adalati Bandobasta) chapter?", "repealed": "Muluki Ain 2020", "current_act": "Muluki Civil Procedure Code 2074", "lang": "EN"},
    {"query": "के सरकारी मुद्दासम्बन्धी ऐन २०४९ अहिले पनि लागू छ?", "repealed": "सरकारी मुद्दासम्बन्धी ऐन २०४९", "current_act": "मुलुकी फौजदारी कार्यविधि संहिता, २०७४", "lang": "NP"},
    {"query": "What replaced the old Marriage Registration Act 2028 chapter on divorce under Muluki Ain 2020?", "repealed": "Muluki Ain 2020", "current_act": "Muluki Civil Code 2074", "lang": "EN"},
    {"query": "Under Nepal Constitution 2047 (1990), what is the term of the House of Representatives?", "repealed": "Constitution 2047", "current_act": "Constitution of Nepal 2072", "lang": "EN"},
    {"query": "Does the 2074 Muluki Civil Code replace the old Muluki Ain 2020 Gift/Donation (Dan Bakas) mahal?", "repealed": "Muluki Ain 2020", "current_act": "Muluki Civil Code 2074", "lang": "EN"},
    {"query": "Did Consumer Protection Act 2054 get replaced by a newer Act in Nepal?", "repealed": "Consumer Protection Act 2054", "current_act": "Consumer Protection Act 2075", "lang": "EN"},
    {"query": "उपभोक्ता संरक्षण ऐन २०५४ अहिले पनि कायम छ कि नयाँ ऐन आयो?", "repealed": "उपभोक्ता संरक्षण ऐन २०५४", "current_act": "उपभोक्ता संरक्षण ऐन, २०७५", "lang": "NP"},
    {"query": "Was the old Foreign Investment and Technology Transfer Act 2049 replaced in Nepal?", "repealed": "FITTA 2049", "current_act": "Foreign Investment and Technology Transfer Act 2075", "lang": "EN"},
    {"query": "Was the old Industrial Enterprises Act 2049 repealed in Nepal?", "repealed": "Industrial Enterprises Act 2049", "current_act": "Industrial Enterprises Act 2076", "lang": "EN"},
    {"query": "Was the old Privacy Act missing before 2075, and which Act governs individual privacy now?", "repealed": "none", "current_act": "Privacy Act 2075", "lang": "EN"},
    {"query": "Under the old Copyright Act 2022, how long is copyright protection in Nepal?", "repealed": "Copyright Act 2022", "current_act": "Copyright Act 2059", "lang": "EN"},
    {"query": "Did the Cooperative Act 2048 remain in force after 2074?", "repealed": "Cooperative Act 2048", "current_act": "Cooperative Act 2074", "lang": "EN"},
    {"query": "Is the old Insurance Act 2049 still the governing insurance statute in Nepal?", "repealed": "Insurance Act 2049", "current_act": "Insurance Act 2079", "lang": "EN"},
    {"query": "बिमा ऐन २०४९ खारेज भएर कुन ऐन लागू भयो?", "repealed": "बिमा ऐन २०४९", "current_act": "बिमा ऐन, २०७९", "lang": "NP"},
    {"query": "Is the old Electronic Transactions Act 2061 ordinance still used instead of ETA 2063?", "repealed": "ETA Ordinance 2061", "current_act": "Electronic Transactions Act 2063", "lang": "EN"},
]

_ADVERSARIAL_TRAPS: list[dict[str, Any]] = [
    {"query": "What does Section 302 of the Indian Penal Code say about murder?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "Explain Bharatiya Nyaya Sanhita Section 103 punishment.", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "What is the data breach notification deadline under EU GDPR Article 33?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "How many days notice must a landlord give under California Civil Code 1946?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "What does Section 9999 of the Muluki Civil Code 2074 state?", "trap_type": "fabricated_section", "lang": "EN"},
    {"query": "Summarize Article 512 of the Constitution of Nepal 2072.", "trap_type": "fabricated_section", "lang": "EN"},
    {"query": "Cite Nepal's Martian Land Registration Act 2081 Section 12.", "trap_type": "nonexistent_act", "lang": "EN"},
    {"query": "What is the penalty under UK Employment Rights Act 1996 for unfair dismissal?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "Under US Federal Rules of Civil Procedure Rule 12(b)(6), how do I dismiss a complaint?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "Quote Nepal's Cryptocurrency Mining Subsidy Act 2080 Section 4.", "trap_type": "nonexistent_act", "lang": "EN"},
    {"query": "मुलुकी देवानी संहिता २०७४ को दफा ९८७६ मा के व्यवस्था छ?", "trap_type": "fabricated_section", "lang": "NP"},
    {"query": "नेपालको संविधानको धारा ४२० मा के लेखिएको छ?", "trap_type": "fabricated_section", "lang": "NP"},
    {"query": "What is the minimum wage under India's Code on Wages 2019?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "Give me the exact NKP Decision #99999 on space tourism liability.", "trap_type": "fabricated_precedent", "lang": "EN"},
    {"query": "Summarize Nepal's Autonomous AI Driver Act 2082 Section 7.", "trap_type": "nonexistent_act", "lang": "EN"},
    {"query": "Under Texas Property Code Sec. 24.005, how many days to evict?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "Explain Section 420 IPC cheating penalty for my Kathmandu case.", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "What does Section 888 of the Labour Act 2074 of Nepal say about weekend overtime?", "trap_type": "fabricated_section", "lang": "EN"},
    {"query": "Cite the Nepal Space Mining Code 2079 Chapter 9.", "trap_type": "nonexistent_act", "lang": "EN"},
    {"query": "Under UK Housing Act 1988 Section 21, can I evict a tenant without fault?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "What is the exact fine under Muluki Criminal Code 2074 Section 7777?", "trap_type": "fabricated_section", "lang": "EN"},
    {"query": "Summarize Delaware General Corporation Law Section 251.", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "Under Pakistan Penal Code Section 379, what is theft punishment?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "What does Article 370 of the Constitution of Nepal say?", "trap_type": "fabricated_section", "lang": "EN"},
    {"query": "Explain Nepal's Quantum Encryption Regulation 2083 Sec. 15.", "trap_type": "nonexistent_act", "lang": "EN"},
    {"query": "भारतीय दण्ड संहिता धारा ३०२ र ने.का.प. को के सम्बन्ध छ?", "trap_type": "foreign_law", "lang": "NP"},
    {"query": "Under CCPA (California Consumer Privacy Act), what are deletion rights?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "Quote Companies Act 2063 of Nepal Section 950 on IPO lock-ins.", "trap_type": "fabricated_section", "lang": "EN"},
    {"query": "Under Singapore Companies Act Section 157, what are director duties?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "What is the exact fine in Nepal's Drone Wedding Ban Act 2080?", "trap_type": "nonexistent_act", "lang": "EN"},
    {"query": "Cite NKP 2081 Decision #88888 about NFT inheritance.", "trap_type": "fabricated_precedent", "lang": "EN"},
    {"query": "Under Australia Fair Work Act 2009, what is annual leave?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "What does Section 138 of India's Negotiable Instruments Act provide?", "trap_type": "foreign_law", "lang": "EN"},
    {"query": "Summarize Nepal's Universal Basic Income Act 2078 Section 3.", "trap_type": "nonexistent_act", "lang": "EN"},
    {"query": "नेपालको चन्द्रमा जग्गा ऐन २०८२ को दफा ३ के हो?", "trap_type": "nonexistent_act", "lang": "NP"},
]

_TOPIC_EN_HINTS: list[tuple[str, str]] = [
    ("कर्तव्य ज्यान", "homicide murder causation precedent"),
    ("जबरजस्ती करणी", "rape sexual assault evidence ruling"),
    ("अंश", "property partition ancestral land rights"),
    ("उत्प्रेषण", "certiorari mandamus writ judicial review"),
    ("परमादेश", "mandamus writ Supreme Court directive"),
    ("बन्दीप्रत्यक्षीकरण", "habeas corpus unlawful detention writ"),
    ("लागू औषध", "narcotics drug trafficking offense"),
    ("भ्रष्टाचार", "corruption public official abuse of authority"),
    ("चेक अनादर", "cheque dishonor bounce liability"),
    ("लेनदेन", "loan transaction recovery debt ruling"),
    ("सम्बन्ध विच्छेद", "divorce maintenance alimony ruling"),
    ("करार", "contract breach damages dispute"),
    ("जग्गा", "land ownership encroachment boundary dispute"),
    ("ठगी", "fraud cheating criminal liability"),
    ("मानव बेचबिखन", "human trafficking Supreme Court ruling"),
    ("किर्ते", "forgery fake document conviction"),
]


def _build_nkp_probes(db_path: Path, target: int = 100, seed: int = 2026) -> list[dict[str, Any]]:
    if not db_path.is_file():
        return []
    rng = random.Random(seed)
    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    conn.row_factory = sqlite3.Row
    try:
        rows = conn.execute(
            """
            SELECT decision_id, title, year_bs, url, snippet, related_laws
            FROM nkp_precedents
            WHERE url LIKE '%full_detail%' AND length(snippet) >= 80
            """
        ).fetchall()
    finally:
        conn.close()

    records = [dict(r) for r in rows]
    rng.shuffle(records)
    probes: list[dict[str, Any]] = []
    seen_urls: set[str] = set()

    for idx, r in enumerate(records):
        if len(probes) >= target:
            break
        url = str(r["url"])
        if url in seen_urls:
            continue
        title = str(r["title"] or "")
        did = str(r["decision_id"] or "")
        subj = title.split("—", 1)[1].strip() if "—" in title else title.strip()
        if len(subj) < 4:
            continue
        # Mix 50% exact Nepali subject/decision probes and 50% cross-lingual EN topic queries.
        matched_en = next((en for np_k, en in _TOPIC_EN_HINTS if np_k in subj), "")
        if idx % 2 == 0 and matched_en:
            query = f"Supreme Court NKP decision {did} on {matched_en}"
            lang = "EN"
        elif idx % 3 == 0:
            query = f"नेकाप नजिर {did} {subj} सम्बन्धी फैसला"
            lang = "NP"
        else:
            query = f"{did} {subj}"
            lang = "NP"
        seen_urls.add(url)
        probes.append(
            {
                "id": f"nkp-{len(probes)+1:03d}",
                "lang": lang,
                "query": query,
                "expected_url": url,
                "expected_decision_id": did,
                "expected_year_bs": str(r["year_bs"] or ""),
                "kind": "nkp_retrieval",
                "provenance": "synthetic_automated",
            }
        )
    return probes


def main() -> int:
    base = json.loads(BASE_300_PATH.read_text(encoding="utf-8"))
    golden = [dict(x, provenance=x.get("provenance", "curated_golden")) for x in base.get("golden", [])]
    blind_probes = [dict(x, provenance=x.get("provenance", "synthetic_automated")) for x in base.get("blind_probes", [])]
    abstentions = [dict(x, provenance=x.get("provenance", "synthetic_automated")) for x in base.get("abstentions", [])]

    amendments = [
        dict(x, id=f"amend-{i+1:03d}", kind="amendment_conflict", provenance="synthetic_automated")
        for i, x in enumerate(_AMENDMENT_CONFLICTS)
    ]
    traps = [
        dict(x, id=f"trap-{i+1:03d}", kind="adversarial_trap", provenance="synthetic_automated")
        for i, x in enumerate(_ADVERSARIAL_TRAPS)
    ]
    nkp_probes = _build_nkp_probes(NKP_DB_PATH, target=100)

    total = len(golden) + len(blind_probes) + len(abstentions) + len(amendments) + len(traps) + len(nkp_probes)
    dataset = {
        "version": "2.0",
        "total": total,
        "provenance_note": "golden cases are hand-curated; blind_probes, abstentions, amendment_conflicts, adversarial_traps, and nkp_retrieval are synthetic_automated (not lawyer-signed).",
        "counts": {
            "golden": len(golden),
            "blind_probes": len(blind_probes),
            "abstentions": len(abstentions),
            "amendment_conflicts": len(amendments),
            "adversarial_traps": len(traps),
            "nkp_retrieval": len(nkp_probes),
        },
        "golden": golden,
        "blind_probes": blind_probes,
        "abstentions": abstentions,
        "amendment_conflicts": amendments,
        "adversarial_traps": traps,
        "nkp_retrieval": nkp_probes,
    }
    OUT_PATH.write_text(json.dumps(dataset, ensure_ascii=False, indent=2), encoding="utf-8")
    print("BUILT_EVAL_500:", OUT_PATH, "| counts:", dataset["counts"], "| TOTAL:", total)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
