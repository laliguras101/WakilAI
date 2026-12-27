"""Bilingual (EN / NP / Nepglish) legal query rewriting and deterministic reranking.

Designed to boost retrieval recall and precision across Nepal statutes WITHOUT
requiring re-indexing of an existing Qdrant + BM25 collection.
"""

from __future__ import annotations

import re
from typing import Any, Sequence

from app.rag.tokenizer import (
    extract_section_numbers,
    normalize_nepali_digits,
    tokenize_legal_text,
)

# Curated bilingual legal concept clusters: (triggers, bilingual expansion terms, act hints).
_CONCEPT_CLUSTERS: tuple[tuple[tuple[str, ...], tuple[str, ...], tuple[str, ...]], ...] = (
    (
        ("rent", "tenancy", "tenant", "landlord", "evict", "eviction", "lease", "bahal", "gharbeti", "gharbheti", "घरबहाल", "भाडा", "बहाल", "घरबेटी"),
        ("house rent", "tenancy", "lease", "notice", "घरबहाल", "बहाल", "म्याद", "सूचना", "मुलुकी देवानी संहिता"),
        ("Muluki Civil Code", "मुलुकी देवानी संहिता"),
    ),
    (
        ("divorce", "bicched", "sambandha", "marriage", "alimony", "maintenance", "custody", "विवाह", "सम्बन्धविच्छेद", "सम्बन्धि", "मानाचामल", "अंश"),
        ("divorce", "marriage", "partition", "alimony", "सम्बन्धविच्छेद", "विवाह", "मानाचामल", "अंशबण्डा"),
        ("Muluki Civil Code", "मुलुकी देवानी संहिता"),
    ),
    (
        ("inheritance", "property", "partition", "ansha", "land", "deed", "jagga", "जग्गा", "अंश", "सम्पत्ति", "दाखिल", "खारेज", "दृष्टिबन्धक"),
        ("property", "partition", "inheritance", "ownership", "अंश", "सम्पत्ति", "जग्गा", "हक"),
        ("Muluki Civil Code", "मुलुकी देवानी संहिता"),
    ),
    (
        ("contract", "breach", "agreement", "damages", "करार", "सम्झौता", "क्षतिपूर्ति"),
        ("contract", "breach", "compensation", "करार", "उल्लंघन", "क्षतिपूर्ति"),
        ("Muluki Civil Code", "मुलुकी देवानी संहिता"),
    ),
    (
        ("defamation", "libel", "slander", "gali", "beijjati", "गाली", "बेइज्जती", "मानहानि"),
        ("defamation", "libel", "penalty", "गाली", "बेइज्जती", "जरिमाना", "कैद"),
        ("Muluki Criminal Code", "मुलुकी अपराध संहिता"),
    ),
    (
        ("fraud", "cheat", "thagi", "forgery", "kirtte", "theft", "chori", "robbery", "ठगी", "कीर्ते", "चोरी", "डकैती"),
        ("cheating", "fraud", "forgery", "imprisonment", "ठगी", "कीर्ते", "चोरी", "कैद", "जरिमाना"),
        ("Muluki Criminal Code", "मुलुकी अपराध संहिता"),
    ),
    (
        ("murder", "homicide", "assault", "rape", "kidnap", "jyan", "kutpit", "हत्या", "ज्यान", "कुटपिट", "बलात्कार", "अपहरण", "जबर्जस्ती"),
        ("offence", "punishment", "imprisonment", "कसुर", "सजाय", "कैद", "मुलुकी अपराध संहिता"),
        ("Muluki Criminal Code", "मुलुकी अपराध संहिता"),
    ),
    (
        ("cheque", "check", "bounce", "dishonour", "banking", "चेक", "अनादर", "बैंकिङ"),
        ("cheque dishonour", "banking offence", "negotiable instrument", "चेक अनादर", "बैंकिङ कसुर तथा सजाय ऐन", "विनिमेय अधिकारपत्र ऐन"),
        ("बैंकिङ कसुर", "विनिमेय अधिकारपत्र", "Banking Offence", "Negotiable Instruments"),
    ),
    (
        ("cyber", "online", "hack", "hacking", "social media", "phishing", "digital", "electronic", "साइबर", "विद्युतीय", "इलेक्ट्रोनिक", "ह्याक"),
        ("electronic transaction", "computer offence", "digital", "विद्युतीय कारोबार", "कम्प्युटर कसुर", "सजाय"),
        ("Electronic Transactions Act 2063", "विद्युतीय (इलेक्ट्रोनिक) कारोबार ऐन"),
    ),
    (
        ("labour", "labor", "salary", "wage", "talab", "jyala", "termination", "dismiss", "firing", "leave", "overtime", "provident", "gratuity", "श्रम", "तलब", "ज्याला", "बर्खास्त", "बिदा", "उपदान"),
        ("employment", "remuneration", "termination", "notice", "श्रम ऐन", "पारिश्रमिक", "बर्खास्त", "सूचना"),
        ("Labour Act 2074", "श्रम ऐन"),
    ),
    (
        ("company", "companies", "private company", "public company", "shareholder", "shareholders", "director", "incorporate", "ocr", "agm", "board", "audit", "कम्पनी", "सेयर", "शेयर", "सेयरधनी", "शेयरधनी", "प्राइभेट", "पब्लिक", "सञ्चालक", "दर्ता", "वार्षिक साधारण सभा"),
        ("company registration", "private company", "shareholders", "board of directors", "कम्पनी ऐन", "प्राइभेट कम्पनी", "शेयरधनी", "सञ्चालक", "दर्ता"),
        ("Companies Act 2063", "कम्पनी ऐन"),
    ),
    (
        ("tax", "vat", "income tax", "pan", "revenue", "ird", "कर", "आयकर", "मूल्य अभिवृद्धि", "भ्याट", "राजस्व"),
        ("income tax", "VAT", "penalty", "आयकर", "मूल्य अभिवृद्धि कर", "जरिमाना"),
        ("Income Tax Act 2058", "Value Added Tax Act"),
    ),
    (
        ("constitution", "constitutional", "fundamental right", "writ", "habeas", "mandamus", "privacy", "speech", "equality", "citizenship", "संविधान", "मौलिक हक", "रिट", "गोपनीयता", "नागरिकता", "समानता"),
        ("Constitution of Nepal 2072", "fundamental rights", "नेपालको संविधान", "मौलिक हक", "धारा"),
        ("Constitution of Nepal 2072", "नेपालको संविधान"),
    ),
    (
        ("consumer", "defective", "expired", "refund", "overcharge", "black market", "उपभोक्ता", "म्याद गुज्रेको", "कालोबजारी", "क्षतिपूर्ति"),
        ("consumer protection", "unfair trade", "compensation", "उपभोक्ता संरक्षण", "क्षतिपूर्ति", "बजार अनुगमन"),
        ("Consumer Protection Act 2075", "उपभोक्ता संरक्षण ऐन"),
    ),
    (
        ("traffic", "license", "licence", "driving", "vehicle", "accident", "drunk", "mapase", "मापसे", "सवारी", "लाइसेन्स", "दुर्घटना"),
        ("motor vehicle", "driving license", "traffic offence", "सवारी तथा यातायात", "चालक अनुमतिपत्र", "जरिमाना"),
        ("Motor Vehicles and Transport Management Act", "सवारी तथा यातायात व्यवस्था ऐन"),
    ),
    (
        ("evidence", "witness", "proof", "burden", "burdens", "confession", "प्रमाण", "साक्षी", "बयान"),
        ("evidence", "burden of proof", "witness", "प्रमाण ऐन", "साक्षी", "भार"),
        ("Evidence Act 2031", "प्रमाण ऐन"),
    ),
    (
        ("bail", "arrest", "fir", "police", "remand", "limitation", "firyad", "phirad", "धरौटी", "पक्राउ", "थुना", "जाहेरी", "हदम्याद", "फिराद"),
        ("arrest", "bail", "investigation", "limitation", "पक्राउ", "धरौटी", "जाहेरी", "हदम्याद"),
        ("Muluki Criminal Procedure Code", "मुलुकी फौजदारी कार्यविधि संहिता"),
    ),
    (
        ("maximum", "minimum", "how many", "number of", "at most", "at least", "कति", "अधिकतम", "न्यूनतम", "सङ्ख्या", "संख्या"),
        ("number", "limit", "maximum", "minimum", "सङ्ख्या", "संख्या", "बढी हुनु हुँदैन", "कम्तीमा"),
        (),
    ),
)

_ACT_NUMBER_RE = re.compile(r"\b(?:19|20|21)\d{2}\b")

# Repealed/superseded Nepal statutes mapped to their prevailing replacements.
# Checked before generic concepts so amendment-transition queries reliably retrieve
# the currently governing statute in both English and Nepali.
# Each entry: (normalized triggers, bilingual expansion terms, prevailing act hints).
_REPEALED_STATUTE_MAP: tuple[tuple[tuple[str, ...], tuple[str, ...], tuple[str, ...]], ...] = (
    (
        ("contract act 2056", "nepal contract act 2056", "करार ऐन 2056"),
        ("Muluki Civil Code 2074", "मुलुकी देवानी संहिता 2074", "contract", "करार", "क्षतिपूर्ति"),
        ("Muluki Civil Code 2074", "मुलुकी देवानी संहिता"),
    ),
    (
        ("court procedure", "adalati bandobasta", "अदालती बन्दोबस्त", "अदालती बन्दोवस्त"),
        ("Muluki Civil Procedure Code 2074", "मुलुकी देवानी कार्यविधि संहिता", "फिराद", "कार्यविधि"),
        ("Muluki Civil Procedure Code 2074", "मुलुकी देवानी कार्यविधि संहिता"),
    ),
    (
        ("jyan sambandhi", "kartabya jyan", "ज्यान सम्बन्धी"),
        ("Muluki Criminal Code 2074", "मुलुकी अपराध संहिता", "ज्यान", "कसुर", "सजाय"),
        ("Muluki Criminal Code 2074", "मुलुकी अपराध संहिता"),
    ),
    (
        ("muluki ain 2020", "muluki ain", "मुलुकी ऐन 2020", "मुलुकी ऐन"),
        ("Muluki Civil Code 2074", "Muluki Criminal Code 2074", "मुलुकी देवानी संहिता", "मुलुकी अपराध संहिता"),
        ("Muluki Civil Code 2074", "मुलुकी देवानी संहिता", "Muluki Criminal Code 2074", "मुलुकी अपराध संहिता"),
    ),
    (
        ("labour act 2048", "labor act 2048", "श्रम ऐन 2048"),
        ("Labour Act 2074", "Labor Act 2074", "श्रम ऐन 2074", "पारिश्रमिक", "उपदान"),
        ("Labour Act 2074", "Labor Act 2074", "श्रम ऐन"),
    ),
    (
        ("state cases act 2049", "सरकारी मुद्दासम्बन्धी ऐन 2049", "सरकारी मुद्दा सम्बन्धी ऐन 2049"),
        ("Muluki Criminal Procedure Code 2074", "मुलुकी फौजदारी कार्यविधि संहिता", "जाहेरी", "अनुसन्धान"),
        ("Muluki Criminal Procedure Code 2074", "मुलुकी फौजदारी कार्यविधि संहिता"),
    ),
    (
        ("interim constitution 2063", "interim constitution of nepal 2063", "अन्तरिम संविधान 2063", "constitution 2047", "nepal constitution 2047", "संविधान 2047"),
        ("Constitution of Nepal 2072", "नेपालको संविधान", "मौलिक हक", "fundamental rights"),
        ("Constitution of Nepal 2072", "नेपालको संविधान"),
    ),
    (
        ("civil rights act 2012", "नागरिक अधिकार ऐन 2012"),
        ("Constitution of Nepal 2072", "नेपालको संविधान", "मौलिक हक", "fundamental rights"),
        ("Constitution of Nepal 2072", "नेपालको संविधान"),
    ),
    (
        ("gali beijjati ain 2016", "defamation act 2016", "गाली बेइज्जती ऐन 2016"),
        ("Muluki Criminal Code 2074", "मुलुकी अपराध संहिता", "गाली", "बेइज्जती"),
        ("Muluki Criminal Code 2074", "मुलुकी अपराध संहिता"),
    ),
    (
        ("some public offenses act 2027", "some public offences act 2027", "kehi sarbajanik aparadh", "केही सार्वजनिक अपराध"),
        ("Muluki Criminal Code 2074", "मुलुकी अपराध संहिता", "सार्वजनिक हित", "शान्ति"),
        ("Muluki Criminal Code 2074", "मुलुकी अपराध संहिता"),
    ),
    (
        ("consumer protection act 2054", "उपभोक्ता संरक्षण ऐन 2054"),
        ("Consumer Protection Act 2075", "उपभोक्ता संरक्षण ऐन 2075", "उपभोक्ता"),
        ("Consumer Protection Act 2075", "उपभोक्ता संरक्षण ऐन"),
    ),
    (
        ("foreign investment and technology transfer act 2049", "fitta 2049", "विदेशी लगानी तथा प्रविधि हस्तान्तरण ऐन 2049"),
        ("Foreign Investment and Technology Transfer Act 2075", "विदेशी लगानी तथा प्रविधि हस्तान्तरण ऐन"),
        ("Foreign Investment and Technology Transfer Act 2075", "विदेशी लगानी तथा प्रविधि हस्तान्तरण ऐन"),
    ),
    (
        ("industrial enterprises act 2049", "औद्योगिक व्यवसाय ऐन 2049"),
        ("Industrial Enterprises Act 2076", "औद्योगिक व्यवसाय ऐन"),
        ("Industrial Enterprises Act 2076", "औद्योगिक व्यवसाय ऐन"),
    ),
    (
        ("copyright act 2022", "प्रतिलिपि अधिकार ऐन 2022"),
        ("Copyright Act 2059", "प्रतिलिपि अधिकार ऐन"),
        ("Copyright Act 2059", "प्रतिलिपि अधिकार ऐन"),
    ),
    (
        ("cooperative act 2048", "cooperatives act 2048", "सहकारी ऐन 2048"),
        ("Cooperatives Act 2074", "Cooperative Act 2074", "सहकारी ऐन"),
        ("Cooperatives Act 2074", "Cooperative Act 2074", "सहकारी ऐन"),
    ),
    (
        ("insurance act 2049", "बिमा ऐन 2049", "बीमा ऐन 2049"),
        ("Insurance Act 2079", "बीमा ऐन 2079", "बिमा"),
        ("Insurance Act 2079", "बीमा ऐन"),
    ),
    (
        ("electronic transactions act 2061", "eta 2061", "विद्युतीय कारोबार ऐन 2061"),
        ("Electronic Transactions Act 2063", "विद्युतीय (इलेक्ट्रोनिक) कारोबार ऐन"),
        ("Electronic Transactions Act 2063", "विद्युतीय (इलेक्ट्रोनिक) कारोबार ऐन"),
    ),
    (
        ("privacy act", "individual privacy", "गोपनीयता ऐन"),
        ("Individual Privacy Act 2075", "वैयक्तिक गोपनीयता सम्बन्धी ऐन", "privacy"),
        ("Individual Privacy Act 2075", "वैयक्तिक गोपनीयता सम्बन्धी ऐन"),
    ),
    (
        ("marriage registration act 2028", "विवाह दर्ता ऐन 2028"),
        ("Muluki Civil Code 2074", "मुलुकी देवानी संहिता", "विवाह", "सम्बन्धविच्छेद"),
        ("Muluki Civil Code 2074", "मुलुकी देवानी संहिता"),
    ),
)

_STOPWORDS = frozenset(
    {
        "the", "and", "for", "with", "what", "how", "when", "where", "which",
        "who", "under", "does", "can", "are", "from", "about", "into", "this",
        "that", "have", "has", "give", "tell", "much", "many", "nepal", "law",
        "laws", "legal", "act", "code", "rule", "rules", "according", "के",
        "कति", "कसरी", "कुन", "हो", "छ", "नेपाल", "कानुन", "ऐन", "र", "मा", "को",
    }
)


_DEVANAGARI_RE = re.compile(r"[\u0900-\u097F]")


def _norm(text: str) -> str:
    return re.sub(r"\s+", " ", normalize_nepali_digits((text or "").strip().lower()))


def _trigger_matches(trigger: str, low_query: str) -> bool:
    t = _norm(trigger)
    if not t:
        return False
    # Use word boundaries for ASCII triggers so e.g. "vat" doesn't match "private"
    # and "pan" doesn't match "company".
    if _DEVANAGARI_RE.search(t):
        return t in low_query
    suffix = "(?:s|es)?" if len(t) >= 4 else ""
    return re.search(rf"(?<![a-z0-9]){re.escape(t)}{suffix}(?![a-z0-9])", low_query) is not None


def detect_query_concepts(query: str) -> tuple[list[str], list[str]]:
    """Return `(expansion_terms, act_hints)` triggered by `query`."""
    low = _norm(query)
    if not low:
        return [], []
    expansions: list[str] = []
    act_hints: list[str] = []
    seen_exp: set[str] = set()
    seen_act: set[str] = set()
    for triggers, terms, acts in _REPEALED_STATUTE_MAP:
        if any(_trigger_matches(t, low) for t in triggers):
            for term in terms:
                key = term.lower()
                if key not in seen_exp:
                    seen_exp.add(key)
                    expansions.append(term)
            for act in acts:
                key = act.lower()
                if key not in seen_act:
                    seen_act.add(key)
                    act_hints.append(act)
    for triggers, terms, acts in _CONCEPT_CLUSTERS:
        if any(_trigger_matches(t, low) for t in triggers):
            for term in terms:
                key = term.lower()
                if key not in seen_exp:
                    seen_exp.add(key)
                    expansions.append(term)
            for act in acts:
                key = act.lower()
                if key not in seen_act:
                    seen_act.add(key)
                    act_hints.append(act)
    return expansions[:12], act_hints[:4]


def build_search_variants(query: str, *, max_variants: int = 2) -> list[str]:
    """Build original + concise cross-lingual expanded query variants for multi-query RRF."""
    clean = (query or "").strip()
    if not clean:
        return []
    variants = [clean]
    if max_variants <= 1:
        return variants
    expansions, act_hints = detect_query_concepts(clean)
    low = _norm(clean)
    is_nepali_query = bool(_DEVANAGARI_RE.search(clean))
    # Prioritize cross-script terms so English queries hit Nepali-only statutes (and vice versa).
    dedup_candidates: list[str] = []
    seen_c: set[str] = set()
    for item in act_hints + expansions:
        key = _norm(item)
        if not key or key in seen_c or key in low:
            continue
        seen_c.add(key)
        dedup_candidates.append(item)
    cross_script = [
        t for t in dedup_candidates if bool(_DEVANAGARI_RE.search(t)) != is_nepali_query
    ]
    same_script = [
        t for t in dedup_candidates if bool(_DEVANAGARI_RE.search(t)) == is_nepali_query
    ]
    novel_terms = (cross_script + same_script)[:8]
    if novel_terms:
        joined = " ".join(novel_terms)
        variants.append(f"{clean} {joined}")
    return variants[:max_variants]


def rerank_score(
    query: str,
    payload: dict[str, Any],
    *,
    base_rrf: float,
    query_sections: set[str],
    act_hints: Sequence[str] = (),
    expanded_terms: Sequence[str] = (),
) -> float:
    """Fast deterministic cross-feature reranker score on top of fused RRF."""
    score = float(base_rrf)
    text = str(payload.get("text") or "")
    text_low = _norm(text)
    act_name = str(payload.get("act_name") or "")
    act_low = _norm(act_name)
    sec_title_low = _norm(str(payload.get("section_title") or ""))
    sec = normalize_nepali_digits(str(payload.get("section_num") or "")).strip()

    # 1. Exact section/article number match (strongest precision signal).
    if sec and sec in query_sections:
        score += 0.032

    # 2. Act/statute hint match in metadata (separates e.g. Civil Code vs Criminal Code).
    for hint in act_hints:
        h_low = _norm(hint)
        if h_low and (h_low in act_low or h_low in text_low[:200]):
            score += 0.012
            break

    # 3. Query year alignment (e.g. "2074", "2072", "2063").
    for year in _ACT_NUMBER_RE.findall(normalize_nepali_digits(query)):
        if year in act_low or year in text_low[:160]:
            score += 0.006
            break

    # 4. Content token coverage across query + bilingual concepts (excluding stopwords).
    raw_tokens = [
        t for t in tokenize_legal_text(_norm(query))
        if len(t) >= 2 and t not in _STOPWORDS
    ]
    if raw_tokens:
        hits = sum(1 for t in set(raw_tokens) if t in text_low or t in act_low or t in sec_title_low)
        coverage = hits / len(set(raw_tokens))
        score += 0.018 * coverage

    if expanded_terms:
        exp_hits = sum(1 for term in expanded_terms[:8] if _norm(term) in text_low or _norm(term) in act_low)
        score += min(0.012, 0.003 * exp_hits)

    # 5. Section-title precision bonus (exact tokens + expanded concepts divided by title length).
    if sec_title_low:
        title_tokens = {
            t for t in tokenize_legal_text(sec_title_low)
            if len(t) >= 2 and t not in _STOPWORDS and t != "of"
        }
        q_and_exp_tokens = set(raw_tokens)
        if expanded_terms:
            for term in expanded_terms[:10]:
                for tok in tokenize_legal_text(_norm(term)):
                    if len(tok) >= 2 and tok not in _STOPWORDS:
                        q_and_exp_tokens.add(tok)
        # Match singular/plural stems lightly (e.g. "shareholders" <-> "shareholder").
        matched = 0
        for tt in title_tokens:
            stem = tt[:-1] if len(tt) > 4 and tt.endswith("s") else tt
            if any(
                qt == tt or (len(stem) >= 4 and qt.startswith(stem)) or (len(qt) >= 4 and tt.startswith(qt))
                for qt in q_and_exp_tokens
            ):
                matched += 1
        if matched and title_tokens:
            title_prec = matched / len(title_tokens)
            score += min(0.018, 0.005 * matched + 0.014 * title_prec)

    # 6. Light penalty for tiny header/TOC fragments that carry almost no statutory rule.
    compact_len = len(text.strip())
    if compact_len < 90:
        score -= 0.010
    elif compact_len < 160:
        score -= 0.004

    return score
