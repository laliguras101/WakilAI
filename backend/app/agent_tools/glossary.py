"""Curated bilingual Nepali legal glossary (EN / NP / Romanized) for instant lookups & translations."""

from __future__ import annotations

from typing import Any

_GLOSSARY_ENTRIES: tuple[dict[str, str], ...] = (
    {"ne": "फिरादपत्र", "en": "Plaint", "roman": "firadpatra", "def": "Formal initial civil complaint filed in a District Court to institute a lawsuit (Muluki Civil Procedure Code 2074, Sec. 95).", "ref": "CPC 2074, Sec. 95"},
    {"ne": "प्रतिउत्तरपत्र", "en": "Written Statement / Reply", "roman": "pratiuttarpatra", "def": "Defendant's formal written defense responding to allegations in a plaint (CPC 2074, Sec. 119).", "ref": "CPC 2074, Sec. 119"},
    {"ne": "प्रतिदाबी", "en": "Counterclaim", "roman": "pratidabi", "def": "A claim filed by the defendant against the plaintiff within the written statement (CPC 2074, Sec. 121).", "ref": "CPC 2074, Sec. 121"},
    {"ne": "पुनरावेदनपत्र", "en": "Petition of Appeal", "roman": "punaravedanpatra", "def": "Formal appeal challenging a lower court judgment before a higher court (CPC 2074, Sec. 208).", "ref": "CPC 2074, Sec. 208"},
    {"ne": "पुनरावलोकन", "en": "Review Petition", "roman": "punarawalokan", "def": "Request to the same court (commonly Supreme Court) to review its final decision on statutory grounds.", "ref": "CPC 2074 / Administration of Justice Act"},
    {"ne": "रिट निवेदन", "en": "Writ Petition", "roman": "writ nivedan", "def": "Extraordinary constitutional petition to enforce fundamental rights or challenge unlawful state action (Constitution Art. 133 & 144).", "ref": "Constitution 2072, Art. 133/144"},
    {"ne": "बन्दीप्रत्यक्षीकरण", "en": "Habeas Corpus", "roman": "bandipratyakshikaran", "def": "Writ commanding production of an unlawfully detained person before the court to examine legality of detention.", "ref": "Constitution 2072, Art. 133/144"},
    {"ne": "उत्प्रेषण", "en": "Certiorari", "roman": "utpreshan", "def": "Writ quashing an illegal, ultra vires, or procedurally unfair order of a lower court or public body.", "ref": "Constitution 2072, Art. 133/144"},
    {"ne": "परमादेश", "en": "Mandamus", "roman": "paramadesh", "def": "Writ compelling a public authority or official to perform a mandatory legal duty.", "ref": "Constitution 2072, Art. 133/144"},
    {"ne": "प्रतिषेध", "en": "Prohibition", "roman": "pratishedh", "def": "Writ restraining a lower court or tribunal from acting beyond its jurisdiction.", "ref": "Constitution 2072, Art. 133/144"},
    {"ne": "अधिकारपृच्छा", "en": "Quo Warranto", "roman": "adhikarprichha", "def": "Writ challenging a person's legal authority to hold a public office.", "ref": "Constitution 2072, Art. 133/144"},
    {"ne": "अन्तरिम आदेश", "en": "Interim Order", "roman": "antarim adesh", "def": "Temporary court order preserving status quo or preventing irreparable harm pending final judgment.", "ref": "Court Rules / CPC 2074"},
    {"ne": "निषेधाज्ञा", "en": "Injunction", "roman": "nishedhagya", "def": "Court order prohibiting a party from doing a specified act.", "ref": "CPC 2074"},
    {"ne": "वादी", "en": "Plaintiff / Claimant", "roman": "badi", "def": "The party who files a civil lawsuit seeking legal remedy.", "ref": "CPC 2074"},
    {"ne": "प्रतिवादी", "en": "Defendant / Respondent", "roman": "prativadi", "def": "The party against whom a lawsuit or petition is filed.", "ref": "CPC 2074"},
    {"ne": "माग दाबी", "en": "Prayer / Relief Sought", "roman": "mag dabi", "def": "The specific legal remedy, compensation, or order requested from the court.", "ref": "CPC 2074"},
    {"ne": "बिगो", "en": "Claim Valuation / Amount in Dispute", "roman": "bigo", "def": "Monetary value of the disputed property, loss, or debt used to determine court fee and jurisdiction.", "ref": "CPC 2074, Sec. 69"},
    {"ne": "हदम्याद", "en": "Statute of Limitations", "roman": "hadmyad", "def": "Maximum statutory period within which a lawsuit or complaint must be filed after the cause of action arises.", "ref": "Muluki Civil/Criminal Codes"},
    {"ne": "म्याद", "en": "Notice Period / Summons Deadline", "roman": "myad", "def": "Fixed court or statutory deadline given to a party to appear, reply, or perform an act after notice.", "ref": "CPC 2074"},
    {"ne": "पेशी", "en": "Hearing Date / Cause List", "roman": "peshi", "def": "Scheduled court hearing date listed on the daily cause list before a bench.", "ref": "Court Rules"},
    {"ne": "तारेख", "en": "Appearance Date", "roman": "tarekh", "def": "Assigned date requiring a litigant or advocate to appear at the court registry to keep the case active.", "ref": "CPC 2074"},
    {"ne": "इजलास", "en": "Bench", "roman": "ijlas", "def": "Judge or panel of judges presiding over a court hearing.", "ref": "Supreme Court Rules"},
    {"ne": "कैफियत", "en": "Remarks", "roman": "kaifiyat", "def": "Explanatory remark or status annotation on a court cause list or official register.", "ref": "Court Practice"},
    {"ne": "नजिर", "en": "Judicial Precedent", "roman": "najir", "def": "Binding legal principle established by Supreme Court decisions published in NKP (Constitution Art. 128).", "ref": "Constitution 2072, Art. 128"},
    {"ne": "सिद्धान्त सार", "en": "Ratio Decidendi / Legal Principle", "roman": "siddhanta sar", "def": "Core binding legal principle distilled from a Supreme Court judgment.", "ref": "NKP"},
    {"ne": "लालपुर्जा", "en": "Land Ownership Certificate", "roman": "lalpurja", "def": "Official government certificate (जग्गाधनी दर्ता प्रमाणपुर्जा) proving registered land title.", "ref": "Land Revenue Act 2034"},
    {"ne": "कित्ता नं.", "en": "Plot Number", "roman": "kitta number", "def": "Unique cadastral parcel number identifying a piece of land in survey records.", "ref": "Land Survey Act"},
    {"ne": "खिचोला", "en": "Encroachment / Interference in Possession", "roman": "khichola", "def": "Unlawful obstruction, trespass, or interference with another's lawful land possession or enjoyment.", "ref": "Muluki Civil Code 2074"},
    {"ne": "हकभोग", "en": "Title and Possession", "roman": "hakbhog", "def": "Legal right of ownership coupled with peaceful physical possession/use.", "ref": "Muluki Civil Code 2074"},
    {"ne": "तमसुक", "en": "Loan Deed / Promissory Note", "roman": "tamasuk", "def": "Written loan/transaction deed executed between lender and borrower (usually registered/witnessed).", "ref": "Muluki Civil Code 2074"},
    {"ne": "कपाली तमसुक", "en": "Unregistered Loan Deed", "roman": "kapali tamasuk", "def": "Privately executed loan deed not formally registered at a government office.", "ref": "Muluki Civil Code 2074"},
    {"ne": "अंशबण्डा", "en": "Ancestral Property Partition", "roman": "anshabanda", "def": "Equal division of joint family/ancestral property among eligible coparceners (sons, daughters, spouse, parents).", "ref": "Muluki Civil Code 2074"},
    {"ne": "अपुताली", "en": "Inheritance / Succession", "roman": "aputali", "def": "Transfer of a deceased person's estate to lawful heirs.", "ref": "Muluki Civil Code 2074"},
    {"ne": "मोही", "en": "Tenant Farmer", "roman": "mohi", "def": "Registered cultivator holding tenancy rights over agricultural land under the Land Act.", "ref": "Land Act 2021"},
    {"ne": "लिखत", "en": "Legal Deed / Instrument", "roman": "likhat", "def": "Formal executed written document creating, transferring, or extinguishing legal rights.", "ref": "Muluki Civil Code 2074"},
    {"ne": "वारेसनामा", "en": "Power of Attorney", "roman": "waresnama", "def": "Written authorization empowering another person to represent or act legally on the grantor's behalf.", "ref": "CPC 2074"},
    {"ne": "अधिकृत वारेसनामा", "en": "Authorized Power of Attorney", "roman": "adhikrit waresnama", "def": "Court-authenticated power of attorney permitting transfer or formal disposition of property/rights.", "ref": "CPC 2074"},
    {"ne": "प्रबन्धपत्र", "en": "Memorandum of Association (MOA)", "roman": "prabandhapatra", "def": "Founding charter stating a company's name, address, objectives, and capital structure.", "ref": "Companies Act 2063"},
    {"ne": "नियमावली", "en": "Articles of Association (AOA)", "roman": "niyamawali", "def": "Internal governance rules for shareholders, directors, meetings, quorum, and share transfers.", "ref": "Companies Act 2063"},
    {"ne": "घरबहाल", "en": "House Rent / Tenancy", "roman": "gharbahal", "def": "Lease of residential or commercial premises governed by written/oral agreement and Civil Code Chapter 9.", "ref": "Muluki Civil Code 2074"},
    {"ne": "मानाचामल", "en": "Maintenance / Alimony", "roman": "manachamal", "def": "Regular subsistence support payable to a spouse, child, or dependent parent under family law.", "ref": "Muluki Civil Code 2074"},
    {"ne": "सम्बन्धविच्छेद", "en": "Divorce", "roman": "sambandhavicched", "def": "Legal dissolution of marriage by mutual consent or court decree on statutory grounds.", "ref": "Muluki Civil Code 2074"},
    {"ne": "जाहेरी", "en": "First Information Report (FIR)", "roman": "jaheri", "def": "Formal complaint initiating criminal investigation before the police.", "ref": "Muluki Criminal Procedure Code 2074"},
    {"ne": "अभियोगपत्र", "en": "Charge Sheet", "roman": "abhiyogpatra", "def": "Formal indictment filed by the Government Attorney before the court in criminal cases.", "ref": "Muluki Criminal Procedure Code 2074"},
    {"ne": "धरौटी", "en": "Bail / Security Deposit", "roman": "dharauti", "def": "Financial security deposited for release of an accused pending trial or during litigation.", "ref": "Criminal Procedure Code 2074"},
    {"ne": "थुना", "en": "Judicial Custody / Detention", "roman": "thuna", "def": "Lawful remand or detention ordered by court during investigation or trial.", "ref": "Criminal Procedure Code 2074"},
    {"ne": "जालसाजी", "en": "Forgery", "roman": "jalsaji", "def": "Fraudulent creation or alteration of a document with intent to deceive or cause loss.", "ref": "Muluki Criminal Code 2074"},
    {"ne": "कीर्ते", "en": "Counterfeiting / Falsification of Documents", "roman": "kirtte", "def": "Fabricating official or private seals, signatures, or records.", "ref": "Muluki Criminal Code 2074"},
    {"ne": "ठगी", "en": "Cheating / Fraud", "roman": "thagi", "def": "Deceiving someone dishonestly to obtain property, money, or unlawful advantage.", "ref": "Muluki Criminal Code 2074"},
    {"ne": "गाली बेइज्जती", "en": "Defamation (Slander & Libel)", "roman": "gali beijjati", "def": "Verbal abuse (gali / slander) or false published allegation harming reputation (beijjati / libel).", "ref": "Muluki Criminal Code 2074"},
    {"ne": "चेक अनादर", "en": "Cheque Dishonour / Bounce", "roman": "cheque anadar", "def": "Non-payment of a cheque by a bank due to insufficient funds or invalid order.", "ref": "Banking Offence Act / Negotiable Instruments Act"},
    {"ne": "फैसला", "en": "Judgment / Verdict", "roman": "faisala", "def": "Final adjudication issued by a court resolving the dispute.", "ref": "CPC / CrPC 2074"},
    {"ne": "फैसला कार्यान्वयन", "en": "Execution of Judgment", "roman": "faisala karyanwayan", "def": "Court process enforcing a final decree, recovery, or property handover.", "ref": "CPC 2074"},
    {"ne": "मिलापत्र", "en": "Compromise / Settlement Deed", "roman": "milapatra", "def": "Court-endorsed mutual settlement ending a dispute between parties.", "ref": "CPC 2074"},
    {"ne": "मुद्दा नं.", "en": "Case Number", "roman": "mudda number", "def": "Unique registration identifier assigned to a court case (e.g. ०८२-CI-०४२१).", "ref": "Court Registry"},
    {"ne": "कागज जाँच", "en": "Document Inspection", "roman": "kagaj janch", "def": "Procedural examination of originals or disputed deeds by parties/court.", "ref": "CPC 2074"},
    {"ne": "बकपत्र", "en": "Deposition / Testimony", "roman": "bakpatra", "def": "Sworn statement of a witness or party recorded in court.", "ref": "Evidence Act 2031"},
    {"ne": "प्रमाणको भार", "en": "Burden of Proof", "roman": "pramanko bhar", "def": "Legal duty placed on a party to prove an asserted fact.", "ref": "Evidence Act 2031"},
    {"ne": "सर्जमिन", "en": "Field / Local Inquiry Report", "roman": "sarjamin", "def": "On-site inquiry statement collected from local witnesses during investigation or land disputes.", "ref": "CrPC / Land Procedure"},
    {"ne": "राजपत्र", "en": "Nepal Gazette", "roman": "rajpatra", "def": "Official government publication announcing enacted statutes, rules, appointments, and notices.", "ref": "Nepal Law"},
)


def lookup_legal_glossary(query: str, limit: int = 6) -> dict[str, Any]:
    """Search the curated bilingual Nepal legal glossary (EN / NP / Romanized)."""
    q = (query or "").strip().lower()
    if not q:
        return {"query": query, "matches": list(_GLOSSARY_ENTRIES[:limit])}
    tokens = [t for t in q.replace("-", " ").split() if len(t) >= 2]
    scored: list[tuple[int, dict[str, str]]] = []
    for entry in _GLOSSARY_ENTRIES:
        blob = f"{entry['ne']} {entry['en']} {entry['roman']} {entry['def']}".lower()
        score = 0
        if q == entry["ne"].lower() or q == entry["en"].lower() or q == entry["roman"].lower():
            score += 10
        elif q in entry["ne"].lower() or q in entry["en"].lower() or q in entry["roman"].lower():
            score += 6
        elif q in blob:
            score += 3
        for tok in tokens:
            if tok in entry["ne"].lower() or tok in entry["en"].lower() or tok in entry["roman"].lower():
                score += 2
            elif tok in blob:
                score += 1
        if score > 0:
            scored.append((score, entry))
    scored.sort(key=lambda item: item[0], reverse=True)
    matches = [item[1] for item in scored[: max(1, min(12, limit))]]
    return {"query": query, "count": len(matches), "matches": matches}
