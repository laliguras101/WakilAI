"""Curated authoritative Nepal legal document template skeletons (EN & NP).

Grounded in Nepal's core consolidated statutes (Muluki Civil Code 2074, Companies
Act 2063, Labour Act 2074, RTI Act 2064, Consumer Protection Act 2075, Banking
Offence & Punishment Act 2064, Constitution of Nepal 2072). Used immediately
offline and complemented by live downloaded `.gov.np` official forms.
"""

from __future__ import annotations

from typing import Any

OFFICIAL_SEED_TEMPLATES: list[dict[str, Any]] = [
    {
        "slug": "house-rent-agreement-en",
        "title": "Residential House Rent Agreement (Muluki Civil Code 2074)",
        "doc_type": "agreement",
        "language": "EN",
        "authority": "Wakil Statutory Blueprint (Muluki Civil Code 2074, Ch. 9)",
        "source_url": "https://lawcommission.gov.np/",
        "keywords": "house rent lease tenancy landlord tenant gharbahal agreement room flat residential",
        "content_markdown": """# RESIDENTIAL HOUSE RENT AGREEMENT

**Date of Execution:** [DATE (BS / AD)]  
**Place of Execution:** [WARD NO., MUNICIPALITY/METROPOLITAN CITY, DISTRICT], Nepal

This Residential House Rent Agreement ("Agreement") is entered into under Chapter 9 (Provisions Relating to House Rent) of the **Muluki Civil Code, 2074** between:

- **Landlord (First Party):** [LANDLORD FULL NAME], son/daughter of [PARENT NAME], holder of Citizenship Certificate No. [CITIZENSHIP NO.] issued by [DISTRICT], residing at [PERMANENT ADDRESS], Contact: [PHONE].
- **Tenant (Second Party):** [TENANT FULL NAME], son/daughter of [PARENT NAME], holder of Citizenship Certificate No. [CITIZENSHIP NO.] issued by [DISTRICT], residing at [PERMANENT ADDRESS], Contact: [PHONE].

## 1. Premises & Purpose
The Landlord agrees to let [FLOOR / ROOM COUNT / HOUSE NO.] located at [FULL PROPERTY ADDRESS, PLOT/KITTA NO.] solely for lawful residential use by the Tenant and immediate family.

## 2. Term & Renewal
- Initial Term: [DURATION, e.g., 12 months / up to 5 years] commencing [START DATE] and ending [END DATE].
- Renewal: By mutual written consent [30/35] days prior to expiry.

## 3. Monthly Rent, Payment Mode & Security Deposit
- **Monthly Rent:** NPR [AMOUNT] ([AMOUNT IN WORDS]), payable on or before the [DAY, e.g., 5th] of each Nepali month via [BANK TRANSFER / CASH WITH RECEIPT].
- **Security Deposit:** NPR [DEPOSIT AMOUNT], refundable without interest within [15/30] days of peaceful handover after deducting verified unpaid utilities or documented damages beyond normal wear and tear.
- **Rent Escalation:** [E.G., 5%–10% every 2 years, or as mutually agreed in writing].

## 4. Utilities, Taxes & Maintenance
- Electricity, water, waste, and internet charges shall be borne by [TENANT / METER READING].
- House rent tax payable to the concerned local government shall be borne by [LANDLORD / AS AGREED] in compliance with local rules.
- Ordinary minor upkeep is the Tenant's responsibility; major structural repairs are the Landlord's responsibility upon written notice.

## 5. Sub-letting & Alterations
The Tenant shall not sub-let, assign, or make structural alterations without the Landlord's prior written consent.

## 6. Termination & Notice
Either party may terminate prior to expiry by giving **written notice** as required under the Muluki Civil Code, 2074 ([35] days prior written notice where applicable, or agreed statutory period), except in statutory breach/eviction grounds.

## 7. Governing Law & Dispute Resolution
Governed by the laws of Nepal, including the Muluki Civil Code, 2074. Disputes shall first be settled amicably or through local ward/judicial committee mediation, failing which the concerned District Court shall have jurisdiction.

## Execution & Witnesses

| First Party (Landlord) | Second Party (Tenant) |
| --- | --- |
| Signature: __________________ | Signature: __________________ |
| Name: [LANDLORD FULL NAME] | Name: [TENANT FULL NAME] |
| Thumbprint (R/L): [____ / ____] | Thumbprint (R/L): [____ / ____] |

**Witnesses:**
1. Signature: __________________ Name: [WITNESS 1 NAME] Address: [ADDRESS] Citizenship No.: [NO.]
2. Signature: __________________ Name: [WITNESS 2 NAME] Address: [ADDRESS] Citizenship No.: [NO.]
""",
    },
    {
        "slug": "house-rent-agreement-np",
        "title": "घरबहाल सम्झौता पत्र (मुलुकी देवानी संहिता, २०७४)",
        "doc_type": "agreement",
        "language": "NP",
        "authority": "मुलुकी देवानी संहिता, २०७४ — घरबहाल सम्बन्धी व्यवस्था ढाँचा",
        "source_url": "https://lawcommission.gov.np/",
        "keywords": "घरबहाल भाडा सम्झौता घरबेटी बहालवाला कोठा फ्ल्याट मुलूकी देवानी",
        "content_markdown": """# घरबहाल सम्झौता पत्र

**मिति:** [२०८X/XX/XX]  
**स्थान:** [वडा नं., गाउँपालिका/नगरपालिका/महानगरपालिका, जिल्ला]

**मुलुकी देवानी संहिता, २०७४** को घरबहाल सम्बन्धी व्यवस्था बमोजिम देहायका पक्षहरू बीच यो घरबहाल सम्झौता पत्र सम्पन्न गरियो:

- **प्रथम पक्ष (घरधनी):** [जिल्ला], [नगरपालिका/गाउँपालिका] वडा नं. [X] बस्ने श्री [घरधनीको पूरा नाम], नागरिकता नं. [नागरिकता नं.], फोन नं. [फोन नं.]।
- **दोस्रो पक्ष (बहालवाला):** [जिल्ला], [नगरपालिका/गाउँपालिका] वडा नं. [X] बस्ने श्री [बहालवालाको पूरा नाम], नागरिकता नं. [नागरिकता नं.], फोन नं. [फोन नं.]।

## १. बहालमा दिइएको घर/कोठा र प्रयोजन
[ठेगाना / कित्ता नं. / तला / कोठा संख्या] भएको घर/फ्ल्याट/कोठा **[आवासीय / व्यावसायिक]** प्रयोजनका लागि मात्र बहालमा दिइएको छ।

## २. बहाल अवधि
यो सम्झौता मिति [सुरु मिति] देखि [समाप्ति मिति] सम्म **[अवधि]** का लागि कायम रहनेछ।

## ३. मासिक भाडा, भुक्तानी र धरौटी
- **मासिक भाडा:** रु. [रकम] (अक्षरेपी [शब्दमा]), प्रत्येक महिनाको [दिन, जस्तै ५] गतेभित्र [बैंक खाता / नगद भर्पाइ सहित] भुक्तानी गरिनेछ।
- **धरौटी रकम:** रु. [रकम], घर खाली गरी बुझाउँदा बाँकी बक्यौता कट्टा गरी [१५/३०] दिनभित्र फिर्ता गरिनेछ।
- **भाडा वृद्धि:** [प्रत्येक २ वर्षमा X% / आपसी सहमतिमा]।

## ४. बिजुली, पानी, कर र मर्मत
- बिजुली, खानेपानी, फोहोर र इन्टरनेट महसुल [दोस्रो पक्षले / मिटर अनुसार] भुक्तानी गर्नेछ।
- घरबहाल कर सम्बन्धित स्थानीय तहको नियम अनुसार [प्रथम पक्ष / सम्झौता अनुसार] बुझाइनेछ।
- सामान्य मर्मत बहालवालाले र ठुलो संरचनात्मक मर्मत घरधनीले गर्नेछ।

## ५. सव-लेटिङ र संरचनात्मक परिवर्तन
घरधनीको पूर्व लिखित स्वीकृति बिना तेस्रो पक्षलाई बहालमा दिन वा घरको संरचना हेरफेर गर्न पाइने छैन।

## ६. सम्झौता अन्त्य र सूचना
प्रचलित कानून बमोजिम **[३५ दिन]** को लिखित पूर्व सूचना दिई सम्झौता अन्त्य गर्न सकिनेछ।

## ७. विवाद समाधान र लागू कानून
यो सम्झौतामा नेपालको प्रचलित कानून र मुलुकी देवानी संहिता, २०७४ लागू हुनेछ। विवाद आपसी सहमति वा स्थानीय तहको न्यायिक समितिबाट समाधान नभएमा सम्बन्धित जिल्ला अदालतको क्षेत्राधिकार लागू हुनेछ।

**प्रथम पक्ष (घरधनी)** | **दोस्रो पक्ष (बहालवाला)**
---|---
दस्तखत: ____________ | दस्तखत: ____________
नाम: [नाम] | नाम: [नाम]
ल्याप्चे (दा/बा): [__/__] | ल्याप्चे (दा/बा): [__/__]

**साक्षीहरू:**
१. नाम: [साक्षी १ को नाम], ठेगाना: [ठेगाना], दस्तखत: ____________
२. नाम: [साक्षी २ को नाम], ठेगाना: [ठेगाना], दस्तखत: ____________
""",
    },
    {
        "slug": "lease-termination-notice-en",
        "title": "House Rent Lease Termination & Vacate Notice",
        "doc_type": "notice",
        "language": "EN",
        "authority": "Wakil Statutory Blueprint (Muluki Civil Code 2074)",
        "source_url": "https://lawcommission.gov.np/",
        "keywords": "eviction vacate notice termination lease rent landlord tenant 35 days घर खाली सूचना",
        "content_markdown": """# NOTICE OF LEASE TERMINATION / VACATE PREMISES

**Date:** [DATE (BS / AD)]  
**Ref. No.:** [REFERENCE NO.]  
**Delivery Mode:** [Registered Post / Hand Delivery with Acknowledgment / Through Local Ward]

**To:**  
[TENANT / LANDLORD FULL NAME]  
[RENTED PROPERTY ADDRESS, WARD NO., MUNICIPALITY, DISTRICT]  
Phone: [PHONE]

**From:**  
[LANDLORD / TENANT FULL NAME]  
[ADDRESS, WARD NO., MUNICIPALITY, DISTRICT]  
Citizenship No.: [NO.] | Phone: [PHONE]

**Subject:** Formal Written Notice for Termination of House Rent Agreement and Vacation of Premises

Dear [RECIPIENT NAME],

1. Pursuant to the House Rent Agreement executed on [AGREEMENT DATE] and applicable provisions of the **Muluki Civil Code, 2074**, I hereby give you formal written notice of termination of the tenancy for [PREMISES DESCRIPTION & ADDRESS].
2. **Reason for Termination:** [E.G., personal residential necessity / non-payment of rent for X months / expiry of term / mutual relocation].
3. **Notice Period & Vacate Date:** You are hereby requested to vacate and peacefully hand over the premises (including all keys and fixtures) on or before **[VACATE DATE]** (giving at least **[35] days** prior written notice as applicable under Nepalese law).
4. **Arrears & Security Deposit Settlement:**
   - Unpaid rent (if any): NPR [AMOUNT] for [MONTH(S)].
   - Unpaid utilities (if any): NPR [AMOUNT].
   - Refundable security deposit: NPR [DEPOSIT], to be settled upon joint inspection and key handover.
5. Failure to comply by the stated date may compel the undersigned to pursue lawful remedies before the competent Ward Judicial Committee / District Court of Nepal without further notice.

Sincerely,

__________________________  
**[SENDER FULL NAME]**  
Date: [DATE]  

**Acknowledgment of Receipt (if hand-delivered):**  
Received by: [NAME] | Signature: _______________ | Date: [DATE]
""",
    },
    {
        "slug": "cheque-bounce-legal-notice-en",
        "title": "Cheque Dishonour (Bounce) Legal Demand Notice",
        "doc_type": "notice",
        "language": "EN",
        "authority": "Wakil Statutory Blueprint (Banking Offence & Punishment Act / Negotiable Instruments Act)",
        "source_url": "https://lawcommission.gov.np/",
        "keywords": "cheque bounce dishonour notice demand payment banking offence negotiable instruments चेक अनादर",
        "content_markdown": """# LEGAL DEMAND NOTICE — DISHONOUR OF CHEQUE

**Date:** [DATE (BS / AD)]  
**Mode of Dispatch:** [Registered Post / Courier / Legal Counsel]

**To:**  
[DRAWER FULL NAME / COMPANY NAME]  
[ADDRESS, WARD NO., MUNICIPALITY, DISTRICT]  
Citizenship / PAN No.: [NO.] | Contact: [PHONE]

**From:**  
[PAYEE / HOLDER FULL NAME]  
[ADDRESS]  
Contact: [PHONE]

**Subject:** Statutory Demand Notice for Payment of Dishonoured Cheque No. [CHEQUE NO.] of NPR [AMOUNT]

Sir/Madam,

1. In discharge of a legally enforceable debt/liability of **[REASON, e.g., loan/invoice/goods]**, you issued the following cheque drawn on **[BANK NAME & BRANCH]**:
   - **Cheque Number:** [CHEQUE NO.]
   - **Cheque Date:** [DATE]
   - **Amount:** NPR [AMOUNT] ([AMOUNT IN WORDS])
2. When presented for encashment on [PRESENTMENT DATE], the cheque was **dishonoured and returned unpaid** on [RETURN DATE] with bank remark: *"[E.G., INSUFFICIENT FUNDS]"* (Bank Return Memo attached).
3. You are hereby formally called upon to pay the full cheque amount of **NPR [AMOUNT]** via bank transfer/cash against receipt within **[15 / 35 / 45 DAYS AS APPLICABLE]** from receipt of this notice.
4. Please take notice that failing timely payment, the undersigned shall initiate appropriate criminal and/or civil proceedings before the competent authority/court under Nepal's prevailing banking offence and negotiable instruments laws, including recovery of principal, interest, and legal costs.

Sincerely,

__________________________  
**[PAYEE FULL NAME]**  
(Or through Authorized Legal Counsel: [ADVOCATE NAME, BAR NO.])
""",
    },
    {
        "slug": "employment-agreement-en",
        "title": "Employment Agreement (Nepal Labour Act 2074)",
        "doc_type": "contract",
        "language": "EN",
        "authority": "Wakil Statutory Blueprint (Labour Act 2074)",
        "source_url": "https://lawcommission.gov.np/",
        "keywords": "employment job contract offer letter salary labour act probation leave termination रोजगारी करार",
        "content_markdown": """# EMPLOYMENT AGREEMENT

**Date:** [DATE]  
This Employment Agreement is executed pursuant to the **Labour Act, 2074** of Nepal between:

- **Employer:** [COMPANY / ORGANIZATION NAME], registered at OCR/local authority under Reg. No. [NO.], PAN/VAT No. [NO.], office at [ADDRESS].
- **Employee:** [EMPLOYEE FULL NAME], Citizenship No. [NO.], PAN No. [NO.], residing at [ADDRESS].

## 1. Position, Type & Workplace
- **Designation:** [JOB TITLE] | **Department:** [DEPT]
- **Employment Type:** [Regular / Work-based / Time-bound / Casual]
- **Primary Workplace:** [CITY, NEPAL] | **Joining Date:** [DATE]

## 2. Probation Period
The Employee shall remain on probation for up to **[MAX 6 MONTHS]** pursuant to the Labour Act, 2074, subject to satisfactory performance review.

## 3. Remuneration & Statutory Benefits
- **Monthly Basic Salary:** NPR [AMOUNT] | **Allowances:** NPR [AMOUNT] | **Gross:** NPR [AMOUNT]
- **Festival Allowance:** One month's basic salary annually (pro-rated where applicable).
- **Social Security / Provident Fund / Gratuity:** Contributed per prevailing Nepal Labour Act, 2074 and Social Security Fund (SSF) rules.
- **Overtime:** Compensated at statutory rate for authorized work exceeding normal working hours (**8 hours/day, 48 hours/week**).

## 4. Leave & Holidays
Entitled to weekly holiday, public holidays, annual home leave, sick leave, mourning leave, and maternity/paternity leave in accordance with the Labour Act, 2074.

## 5. Confidentiality & Intellectual Property
The Employee shall maintain strict confidentiality of Employer's proprietary information during and after employment. Work created in the scope of employment vests in the Employer.

## 6. Termination & Notice
Termination shall comply with statutory grounds, misconduct inquiry procedures, and prior written notice / pay-in-lieu rules of the Labour Act, 2074.

## 7. Governing Law
Governed by the Labour Act, 2074 and Labour Rules, 2075 of Nepal.

| For the Employer | Employee |
| --- | --- |
| Signature: __________________ | Signature: __________________ |
| Name & Title: [NAME, TITLE] | Name: [EMPLOYEE NAME] |
| Company Stamp: [STAMP] | Date: [DATE] |
""",
    },
    {
        "slug": "nda-agreement-en",
        "title": "Mutual Non-Disclosure Agreement (NDA)",
        "doc_type": "contract",
        "language": "EN",
        "authority": "Wakil Statutory Blueprint (Muluki Civil Code 2074 — Contracts)",
        "source_url": "https://lawcommission.gov.np/",
        "keywords": "nda non-disclosure confidentiality agreement trade secret startup contract गोपनीयता करार",
        "content_markdown": """# MUTUAL NON-DISCLOSURE AGREEMENT (NDA)

**Date:** [DATE]  
This Agreement is entered into under the contract provisions of the **Muluki Civil Code, 2074** of Nepal between:

- **Party A:** [PARTY A FULL NAME / COMPANY], Reg./PAN No. [NO.], Address: [ADDRESS].
- **Party B:** [PARTY B FULL NAME / COMPANY], Reg./PAN No. [NO.], Address: [ADDRESS].

## 1. Purpose
The parties wish to exchange Confidential Information solely to evaluate and/or pursue **[BUSINESS PURPOSE / PROJECT NAME]**.

## 2. Confidential Information
Includes non-public business, financial, legal, technical, customer, pricing, source code, and strategic information disclosed orally, electronically, or in writing.

## 3. Exclusions
Does not include information that is (a) publicly available without breach, (b) lawfully known prior to disclosure, (c) independently developed, or (d) rightfully received from a third party without restriction.

## 4. Obligations & Standard of Care
Each party shall use Confidential Information strictly for the Purpose, restrict access to need-to-know personnel bound by confidentiality, and protect it with reasonable care.

## 5. Compelled Disclosure
If legally compelled by a Nepalese court or statutory authority, the receiving party shall give prompt prior written notice (where legally permitted) before disclosing only the required portion.

## 6. Return / Destruction & Term
- Term of confidentiality: **[3 / 5] years** from the date of disclosure (trade secrets remain protected as long as confidential).
- Upon written request, all Confidential Information shall be returned or securely destroyed within **15 days**.

## 7. Remedies & Governing Law
Governed by the laws of Nepal (Muluki Civil Code, 2074). Any breach entitles the injured party to seek injunctive relief and damages before the competent District Court of Nepal.

| Party A | Party B |
| --- | --- |
| Signature: __________________ | Signature: __________________ |
| Name/Title: [NAME, TITLE] | Name/Title: [NAME, TITLE] |
""",
    },
    {
        "slug": "power-of-attorney-np",
        "title": "अधिकृत वारेसनामा (Power of Attorney — Nepal Format)",
        "doc_type": "document",
        "language": "NP",
        "authority": "सर्वोच्च अदालत / जिल्ला अदालत नमुना ढाँचा (मुलुकी देवानी कार्यविधि संहिता)",
        "source_url": "https://supremecourt.gov.np/web/dcform",
        "keywords": "power of attorney अधिकृत वारेसनामा वारेस प्रतिनिधि अदालत जग्गा",
        "content_markdown": """# अधिकृत वारेसनामा

**लिखितम्:** [जिल्ला], [नगरपालिका/गाउँपालिका] वडा नं. [X] बस्ने [उमेर] वर्षको श्री [वारेस दिनेको पूरा नाम], नागरिकता नं. [ना.प्र.प. नं.] (जारी जिल्ला: [जिल्ला]) आगे।

मैले आफ्नो [कामको विवरण — जस्तै मुद्दा मामिला / जग्गा खरिद-बिक्री / कम्पनी दर्ता] कार्य स्वयं उपस्थित भई गर्न असमर्थ/व्यस्त रहेकोले [जिल्ला], [नगरपालिका/गाउँपालिका] वडा नं. [X] बस्ने [उमेर] वर्षको श्री [वारेस लिनेको पूरा नाम], नागरिकता नं. [ना.प्र.प. नं.] लाई देहाय बमोजिमको काम गर्नको लागि मेरो तर्फबाट आधिकारिक वारेस मुकरर गरी यो अधिकृत वारेसनामा लेखी दिएको छु:

## प्रदान गरिएका अख्तियारीहरू
1. [कार्य १ — जस्तै: सम्बन्धित कार्यालय/अदालतमा निवेदन, कागजात पेश गर्ने र दस्तखत गर्ने।]
2. [कार्य २ — जस्तै: आवश्यक राजस्व/दस्तुर बुझाउने र प्रमाणपत्र बुझिलिने।]
3. [सीमा/बन्देज — जस्तै: जग्गा बेचबिखन वा मिलापत्र गर्न पाउने/नपाउने स्पष्ट उल्लेख गर्नुहोस्।]

## अवधि र दायित्व
यो वारेसनामा मिति [मिति] देखि [अवधि / काम सम्पन्न नभएसम्म] लागू हुनेछ। यस वारेसनामा बमोजिम कानूनको परिधिभित्र रही वारेसले गरेको कामको जवाफदेही स्वयं म हुनेछु।

**वारेस दिनेको:**  
दस्तखत: _______________ | ल्याप्चे (दा/बा): [__/__] | नाम: [नाम] | मिति: [मिति]

**वारेस स्वीकार गर्नेको:**  
दस्तखत: _______________ | ल्याप्चे (दा/बा): [__/__] | नाम: [नाम] | मिति: [मिति]

**साक्षीहरू:**
1. नाम: [साक्षी १], ठेगाना: [ठेगाना], दस्तखत: _______________
2. नाम: [साक्षी २], ठेगाना: [ठेगाना], दस्तखत: _______________

*(नोट: अचल सम्पत्ति वा अदालती कार्यको अधिकृत वारेसनामा कानून बमोजिम जिल्ला अदालत वा नेपाली नियोगबाट प्रमाणित गराउन आवश्यक हुन्छ।)*
""",
    },
    {
        "slug": "firadpatra-np",
        "title": "फिरादपत्र (District Court Plaint Format)",
        "doc_type": "petition",
        "language": "NP",
        "authority": "जिल्ला अदालत नमुना ढाँचा (मुलुकी देवानी कार्यविधि संहिता, २०७४)",
        "source_url": "https://supremecourt.gov.np/web/dcform",
        "keywords": "firadpatra plaint lawsuit फिरादपत्र मुद्दा जिल्ला अदालत दावी",
        "content_markdown": """# श्रीमान् [जिल्ला] जिल्ला अदालत समक्ष पेश गरेको फिरादपत्र

**विषय:** [मुद्दाको नाम — जस्तै: लेनदेन / अंशबण्डा / घरबहाल असुली / करार उल्लंघन]

- **वादी:** [जिल्ला], [नगरपालिका/गाउँपालिका] वडा नं. [X] बस्ने श्री [वादीको पूरा नाम], नागरिकता नं. [नं.], फोन नं. [नं.]।
- **प्रतिवादी:** [जिल्ला], [नगरपालिका/गाउँपालिका] वडा नं. [X] बस्ने श्री [प्रतिवादीको पूरा नाम], ठेगाना: [ठेगाना]।

## १. मुद्दाको तथ्य र पृष्ठभूमि
- (क) [घटना / लेनदेन / सम्झौताको मिति, रकम र विवरण स्पष्ट लेख्नुहोस्।]
- (ख) [प्रतिवादीले गरेको उल्लंघन वा विवाद उत्पन्न भएको मिति र कारण उल्लेख गर्नुहोस्।]

## २. कानूनी आधार र हदम्याद
यो फिरादपत्र [सम्बद्ध ऐन/संहिता, जस्तै: मुलुकी देवानी संहिता, २०७४] बमोजिम हदम्यादभित्रै पेश गरिएको छ।

## ३. वादीको मुख्य दावी / माग
तसर्थ, श्रीमान् अदालत समक्ष निम्नानुसार आदेश/फैसला गरी पाऊँ भनी सादर अनुरोध गर्दछु:
1. [माग १ — जस्तै: सावाँ रकम रु. X र कानून बमोजिमको ब्याज भराइपाऊँ।]
2. [माग २ — जस्तै: कोर्ट फी र मुद्दा खर्च प्रतिवादीबाट भराइपाऊँ।]

## ४. संलग्न प्रमाणहरू
1. [करार / तमसुक / भर्पाइ / चेक र बाउन्स मेमो]
2. [वादीको नागरिकता प्रमाणपत्रको प्रतिलिपि]
3. [अन्य पत्रचार वा सूचना प्रमाण]

**इति सम्बत् [२०८X] साल [महिना] महिना [गते] गते रोज [बार] शुभम्।**

**वादीको दस्तखत:** _______________ | नाम: [वादीको नाम] | ल्याप्चे (दा/बा): [__/__]
""",
    },
    {
        "slug": "rti-application-np",
        "title": "सूचनाको हक सम्बन्धी निवेदन (RTI Application — RTI Act 2064)",
        "doc_type": "letter",
        "language": "NP",
        "authority": "राष्ट्रिय सूचना आयोग ढाँचा (सूचनाको हक सम्बन्धी ऐन, २०६४)",
        "source_url": "https://nic.gov.np/",
        "keywords": "rti right to information सूचनाको हक निवेदन सूचना अधिकारी nic",
        "content_markdown": """# सूचना मागको निवेदन

**मिति:** [२०८X/XX/XX]

**श्री सूचना अधिकारीज्यू,**  
[सार्वजनिक निकाय / कार्यालयको नाम]  
[कार्यालयको ठेगाना]

**विषय:** सूचना उपलब्ध गराई पाऊँ।

महोदय,

**नेपालको संविधानको धारा २७** तथा **सूचनाको हक सम्बन्धी ऐन, २०६४** को दफा ७ बमोजिम मलाई देहायको सूचना आवश्यक परेकोले कानून बमोजिमको समयावधिभित्र प्रमाणित प्रतिलिपि उपलब्ध गराई पाउन सादर अनुरोध गर्दछु।

## माग गरिएका सूचनाको विवरण
1. [सूचना १ — जस्तै: आर्थिक वर्ष २०८X/XX को योजना/खरिद विवरण र लागत इस्टिमेट।]
2. [सूचना २ — स्पष्ट मिति, शाखा र कागजातको नाम लेख्नुहोस्।]

## सूचना प्राप्त गर्ने माध्यम
[कागजी प्रमाणित प्रतिलिपि / इमेलमार्फत PDF प्रति] (इमेल: [EMAIL])। कानून बमोजिम लाग्ने दस्तुर बुझाउन म तयार छु।

भवदीय,

दस्तखत: _______________  
**नाम:** [निवेदकको पूरा नाम]  
**ठेगाना:** [ठेगाना] | **नागरिकता नं.:** [नं.] | **फोन नं.:** [फोन नं.]
""",
    },
    {
        "slug": "loan-tamasuk-np",
        "title": "कपाली तमसुक (Loan / Promissory Deed Format)",
        "doc_type": "agreement",
        "language": "NP",
        "authority": "मुलुकी देवानी संहिता, २०७४ — लेनदेन व्यवहार ढाँचा",
        "source_url": "https://lawcommission.gov.np/",
        "keywords": "loan tamasuk promissory note लेनदेन तमसुक कर्जा सापटी ब्याज",
        "content_markdown": """# कपाली तमसुक कागज

**लिखितम्:** [जिल्ला], [नगरपालिका/गाउँपालिका] वडा नं. [X] बस्ने श्री [ऋणीको पूरा नाम], नागरिकता नं. [नं.] आगे।

मैले आफ्नो [कर्जा लिनुको प्रयोजन] कामको लागि [जिल्ला], [नगरपालिका/गाउँपालिका] वडा नं. [X] बस्ने श्री [साहुको पूरा नाम], नागरिकता नं. [नं.] बाट आजका मितिमा **रु. [रकम]** (अक्षरेपी [शब्दमा]) [बैंक ट्रान्सफर / नगद] बुझिली ऋण लिएको छु।

## शर्तहरू
1. **ब्याजदर:** वार्षिक [दर]% (अधिकतम १०% सम्म प्रचलित कानून बमोजिम)।
2. **भुक्तानी म्याद:** मिति [भाखा मिति] भित्र सावाँ र पाकेको ब्याज एकमुष्ठ वा किस्तामा चुक्ता गर्नेछु।
3. **प्रमाण र स्थान:** सो बमोजिम भुक्तानी नगरेमा प्रचलित **मुलुकी देवानी संहिता, २०७४** बमोजिम मेरो जायजेथाबाट असुल उपर गरी लिनुभएमा मेरो मञ्जुरी छ। *(नोट: रु. ५०,००० वा सोभन्दा बढीको तमसुक स्थानीय तह/वडामा प्रमाणित गराउने व्यवस्था पालना गर्नुहोस्।)*

**इति सम्बत् [२०८X] साल [महिना] महिना [गते] गते रोज [बार]।**

**ऋणीको दस्तखत:** _______________ | ल्याप्चे (दा/बा): [__/__] | नाम: [नाम]

**साक्षीहरू:**
1. नाम: [साक्षी १], ठेगाना: [ठेगाना], दस्तखत: _______________
2. नाम: [साक्षी २], ठेगाना: [ठेगाना], दस्तखत: _______________
""",
    },
    {
        "slug": "company-board-resolution-en",
        "title": "Board of Directors Resolution (Companies Act 2063)",
        "doc_type": "document",
        "language": "EN",
        "authority": "Wakil Statutory Blueprint (Companies Act 2063)",
        "source_url": "https://lawcommission.gov.np/",
        "keywords": "board resolution minutes company ocr directors bank account हस्ताक्षर निर्णय",
        "content_markdown": """# CERTIFIED COPY OF BOARD OF DIRECTORS RESOLUTION

**Company Name:** [COMPANY NAME] Pvt. Ltd.  
**OCR Registration No.:** [REG. NO.] | **PAN/VAT No.:** [PAN NO.]  
**Registered Office:** [ADDRESS, NEPAL]  
**Date & Time of Meeting:** [DATE & TIME]  
**Meeting No.:** [NO.]

## Directors Present
1. [NAME] — Chairperson / Director
2. [NAME] — Director / Managing Director
3. [NAME] — Director

## Resolution Passed
After due deliberation, the Board of Directors unanimously **RESOLVED** pursuant to the **Companies Act, 2063** and the Company's Memorandum & Articles of Association that:

1. **[SUBJECT — e.g., Opening of Bank Account / Authorization to Sign Agreement / Share Allotment]:** [CLEAR OPERATIVE RESOLUTION TEXT].
2. Mr./Ms. **[AUTHORIZED PERSON NAME]**, [TITLE], Citizenship No. [NO.], is hereby authorized to execute, submit, and receive all requisite documents before [BANK / OCR / TAX OFFICE / COUNTERPARTY] on behalf of the Company.
3. All acts lawfully carried out pursuant to this resolution shall bind the Company.

| Chairperson | Director | Company Secretary / Authorized Signatory |
| --- | --- | --- |
| Signature: __________ | Signature: __________ | Signature: __________ |
| Name: [NAME] | Name: [NAME] | Company Seal: [SEAL] |
""",
    },
    {
        "slug": "consumer-complaint-en",
        "title": "Consumer Complaint (Consumer Protection Act 2075)",
        "doc_type": "petition",
        "language": "EN",
        "authority": "Wakil Statutory Blueprint (Consumer Protection Act 2075)",
        "source_url": "https://lawcommission.gov.np/",
        "keywords": "consumer complaint refund defective expired overcharge उपभोक्ता उजुरी क्षतिपूर्ति",
        "content_markdown": """# CONSUMER COMPLAINT APPLICATION

**Date:** [DATE]  
**To:** Department of Commerce, Supplies and Consumer Protection / Concerned Inspection Officer / Consumer Court, [LOCATION], Nepal

**Complainant:** [FULL NAME], Address: [ADDRESS], Citizenship No.: [NO.], Contact: [PHONE / EMAIL]  
**Opposite Party (Seller/Provider):** [BUSINESS NAME], Address: [ADDRESS], PAN/VAT No. (if known): [NO.]

## 1. Details of Purchase / Service
- **Product / Service:** [ITEM DESCRIPTION] | **Date of Purchase:** [DATE]
- **Amount Paid:** NPR [AMOUNT] | **Invoice / Receipt No.:** [NO.] (copy attached)

## 2. Violation / Grievance
Under the **Consumer Protection Act, 2075**, the Opposite Party committed the following unfair trade practice / defect: [E.G., sold expired/defective item, refused receipt, overcharged above MRP, misled about quality].

## 3. Relief Requested
1. Full refund / replacement amounting to **NPR [AMOUNT]**.
2. Compensation for financial loss, harm, or inconvenience incurred.
3. Market inspection and statutory action against the Opposite Party under the Consumer Protection Act, 2075.

**Attachments:** Copy of bill/receipt, photos of product/expiry label, written communication with seller.

Signature: _______________  
**[COMPLAINANT NAME]** | Date: [DATE]
""",
    },
    {
        "slug": "affidavit-en",
        "title": "Sworn Affidavit / Self-Declaration (Shapathpatra)",
        "doc_type": "document",
        "language": "EN",
        "authority": "Wakil Statutory Blueprint (Nepal Notary / Court Standard)",
        "source_url": "https://supremecourt.gov.np/web/dcform",
        "keywords": "affidavit sworn declaration shapathpatra शपथपत्र स्वघोषणा notary",
        "content_markdown": """# AFFIDAVIT / SWORN DECLARATION

I, **[FULL NAME]**, son/daughter of **[PARENT NAME]**, aged [AGE] years, citizen of Nepal, holder of Citizenship Certificate No. **[NO.]** issued from **[DISTRICT]**, residing at **[ADDRESS]**, do hereby solemnly affirm and declare on oath as follows:

1. That the facts stated herein are within my personal knowledge and are true and correct to the best of my belief.
2. That [STATEMENT OF FACT #1 — e.g., name spelling variation, residence, marital status, loss of document, income/relationship declaration].
3. That [STATEMENT OF FACT #2].
4. That I make this affidavit voluntarily for the purpose of **[PURPOSE / SUBMISSION TO AUTHORITY]** and understand that any false statement is punishable under the prevailing laws of Nepal.

**Deponent:**  
Signature: __________________ | Thumbprint (R/L): [____ / ____]  
Name: [FULL NAME]  
Date: [DATE] | Place: [CITY, DISTRICT], Nepal

*(Attestation block — Notary Public / Authorized Officer signature, license no., and seal.)*
""",
    },
    {
        "slug": "land-sale-agreement-np",
        "title": "घरजग्गा बैनाबट्टा / खरिद-बिक्री करार",
        "doc_type": "agreement",
        "language": "NP",
        "authority": "मुलुकी देवानी संहिता, २०७४ — करार तथा सम्पत्ति हस्तान्तरण ढाँचा",
        "source_url": "https://lawcommission.gov.np/",
        "keywords": "land sale bainabatta property deed घरजग्गा बैनाबट्टा कित्ता जग्गा खरिद बिक्री",
        "content_markdown": """# घरजग्गा बैनाबट्टा करार पत्र

**मिति:** [२०८X/XX/XX] | **स्थान:** [जिल्ला, स्थानीय तह]

- **प्रथम पक्ष (जग्गाधनी/बिक्रेता):** श्री [नाम], नागरिकता नं. [नं.], ठेगाना: [ठेगाना]।
- **दोस्रो पक्ष (क्रेता):** श्री [नाम], नागरिकता नं. [नं.], ठेगाना: [ठेगाना]।

## १. जग्गाको विवरण
| जिल्ला | गा.पा./न.पा. | वडा नं. | सिट नं. | कित्ता नं. | क्षेत्रफल | चार किल्ला |
| --- | --- | --- | --- | --- | --- | --- |
| [जिल्ला] | [न.पा.] | [वडा] | [सिट] | [कित्ता] | [रोपनी/कठ्ठा/आना] | [पू/प/उ/द] |

## २. जम्मा मूल्य र बैना रकम
- जम्मा खरिद मूल्य: **रु. [रकम]**
- आजका मितिमा बुझाएको बैना रकम: **रु. [बैना रकम]** ([बैंक ट्रान्सफर / चेक नं.])
- बाँकी भुक्तानी र रजिष्ट्रेशन पास म्याद: मिति **[पास मिति]** सम्म मालपोत कार्यालय **[कार्यालय]** मा राजीनामा पास गरिदिने बखत बुझाउने।

## ३. शर्त र उल्लंघन
- जग्गामा कुनै रोक्का, हकदावी वा बक्यौता कर भए बिक्रेताले पास गर्नुअघि फरफारक गर्नुपर्नेछ।
- [दोस्रो पक्षको कारणले पास नभए / प्रथम पक्षले बेच्न इन्कार गरेमा] प्रचलित कानून र करार बमोजिम बैना जफत वा दोब्बर/क्षतिपूर्ति सम्बन्धी शर्त: [स्पष्ट लेख्नुहोस्]।

| प्रथम पक्ष (बिक्रेता) | दोस्रो पक्ष (क्रेता) |
| --- | --- |
| दस्तखत: ____________ | दस्तखत: ____________ |
| ल्याप्चे (दा/बा): [__/__] | ल्याप्चे (दा/बा): [__/__] |

**साक्षीहरू:** १. [नाम, ठेगाना, दस्तखत] २. [नाम, ठेगाना, दस्तखत]
""",
    },
    {
        "slug": "mutual-divorce-petition-np",
        "title": "आपसी सहमतिमा सम्बन्धविच्छेद निवेदन (District Court)",
        "doc_type": "petition",
        "language": "NP",
        "authority": "मुलुकी देवानी संहिता, २०७४ — सम्बन्धविच्छेद ढाँचा",
        "source_url": "https://supremecourt.gov.np/web/dcform",
        "keywords": "divorce mutual consent सम्बन्धविच्छेद मिलापत्र जिल्ला अदालत पति पत्नी",
        "content_markdown": """# श्रीमान् [जिल्ला] जिल्ला अदालत समक्ष पेश गरेको संयुक्त सम्बन्धविच्छेद निवेदन

- **निवेदक (पति):** श्री [पतिको पूरा नाम], उमेर [उमेर], नागरिकता नं. [नं.], ठेगाना: [ठेगाना]।
- **निवेदिका (पत्नी):** श्रीमती [पत्नीको पूरा नाम], उमेर [उमेर], नागरिकता नं. [नं.], ठेगाना: [ठेगाना]।

## १. विवाह र पारिवारिक विवरण
हामी निवेदकहरू बीच मिति [विवाह मिति] मा [परम्परागत/अदालती] विवाह भई [विवाह दर्ता नं.] कायम भएको हो। सन्तान विवरण: [छैन / नाम र जन्ममिति]।

## २. सम्बन्धविच्छेदको कारण र आपसी सहमति
हाम्रो पारिवारिक जीवनमा निरन्तर मनमुटाव भई सँगै बस्न नसक्ने अवस्था आएकोले **मुलुकी देवानी संहिता, २०७४** बमोजिम आपसी सहमतिमा वैवाहिक सम्बन्ध विच्छेद गर्न राजी भएका छौं।

## ३. अंश, मानाचामल र सन्तान हेरचाह सम्बन्धी सहमति
- **सम्पत्ति/अंश/खर्च:** [पत्नीले अंश दावी गर्ने वा नगर्ने / आपसी सहमतिमा प्राप्त रकम विवरण]।
- **सन्तान संरक्षण तथा भेटघाट:** [लागू हुने भए स्पष्ट विवरण]।

## ४. माग दावी
तसर्थ, कानून बमोजिम हाम्रो संयुक्त निवेदन दर्ता गरी आपसी सहमतिमा सम्बन्धविच्छेदको मिलापत्र/फैसला गरिपाऊँ।

**संलग्न कागजात:** विवाह दर्ता प्रमाणपत्र, दुवैको नागरिकता प्रतिलिपि, नाबालक जन्मदर्ता (भएमा), पासपोर्ट साइज फोटो।

| पति | पत्नी |
| --- | --- |
| दस्तखत: ____________ | दस्तखत: ____________ |
| ल्याप्चे (दा/बा): [__/__] | ल्याप्चे (दा/बा): [__/__] |
""",
    },
    {
        "slug": "authorization-letter-en",
        "title": "General Letter of Authorization (Akhtiyarinama)",
        "doc_type": "letter",
        "language": "EN",
        "authority": "Wakil Statutory Blueprint (General Administrative Authorization)",
        "source_url": "https://lawcommission.gov.np/",
        "keywords": "authorization letter representative collect document bank ocr akhtiyarinama अख्तियारीनामा",
        "content_markdown": """# LETTER OF AUTHORIZATION

**Date:** [DATE]  
**To:** [OFFICE / BANK / GOVERNMENT AGENCY / RECIPIENT NAME], [ADDRESS], Nepal

**Subject:** Authorization to Act on Behalf of [PRINCIPAL FULL NAME / COMPANY]

Dear Sir/Madam,

I, **[PRINCIPAL FULL NAME]**, holder of Citizenship/Passport No. **[NO.]**, residing at **[ADDRESS]** (Contact: [PHONE]), hereby authorize Mr./Ms. **[AUTHORIZED PERSON FULL NAME]**, holder of Citizenship No. **[NO.]**, to perform the following specific task(s) on my behalf:

1. [TASK — e.g., submit application, verify records, collect certificate/cheque book/original document from your office].
2. Sign necessary receipt/acknowledgment strictly in connection with the above task.

This authorization is valid from **[START DATE]** to **[END DATE]** unless revoked earlier in writing. Copies of both parties' identification documents are attached.

Sincerely,

__________________________  
**[PRINCIPAL NAME]** | Date: [DATE]

**Specimen Signature of Authorized Person:** __________________________ (**[NAME]**)
""",
    },
]
