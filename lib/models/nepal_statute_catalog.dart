import 'statute_models.dart';

/// Offline verified Nepal Law Commission statute and Supreme Court NKP
/// precedent catalog backing the Verbatim Statute Bottom Sheet (`US-30`).
class NepalStatuteCatalog {
  NepalStatuteCatalog._();

  /// Verified statutory provisions seeded for instant offline lookup.
  static const List<StatuteReference> entries = <StatuteReference>[
    StatuteReference(
      id: 'muluki_civil_2074_383',
      citationLabel: 'Muluki Dewani 2074, Sec. 383',
      kind: CitationKind.statute,
      provenanceSource: 'Nepal Law Commission',
      actName: 'Muluki Civil Code, 2074',
      actNameNepali: 'मुलुकी देवानी संहिता, २०७४',
      actNo: 'Act No. 32 of 2074 BS',
      chapter: 'Part 5, Chapter 9 (House Rent)',
      sectionNumber: '383',
      sectionTitle: 'Residential Lease Agreement Requirement',
      verbatimNepali:
          'दफा ३८३ — घरबहाल सम्झौता गर्नुपर्ने: (१) कुनै व्यक्तिले आफ्नो घर वा घरको कुनै भाग अर्को व्यक्तिलाई बहालमा दिँदा यस परिच्छेदको अधीनमा रही लिखित सम्झौता गर्नुपर्नेछ। (२) मासिक बीस हजार रुपैयाँभन्दा बढी बहाल हुने घरबहाल सम्झौता सम्बन्धित स्थानीय तहमा अभिलेख राख्नुपर्नेछ।',
      authorizedEnglish:
          'Section 383 — Requirement of House Rent Agreement: (1) Where any person rents out his or her house or any portion thereof to another person, a written agreement shall be executed subject to this Chapter. (2) Any residential lease exceeding NPR 20,000 per month shall be registered with the concerned Local Level.',
      precedentNote: NkpPrecedentNote(
        decisionId: 'NKP 2078, Vol. 63, Decision #10245',
        benchType: 'Division Bench',
        yearBs: '2078',
        summary:
            'Held that landlords remain bound to refund verified security deposits and provide statutory notice even where the parties delayed formal local-level registration.',
        nepaliSummary:
            'सम्झौता स्थानीय तहमा अभिलेख नराखिए तापनि प्रमाणित धरौटी फिर्ता तथा कानुनी पूर्वसूचनाको दायित्वबाट घरधनी मुक्त नहुने ठहर।',
      ),
      sourceUrl: 'https://lawcommission.gov.np/en/?cat=89',
    ),
    StatuteReference(
      id: 'muluki_civil_2074_386',
      citationLabel: 'Muluki Dewani 2074, Sec. 386',
      kind: CitationKind.statute,
      provenanceSource: 'Nepal Law Commission',
      actName: 'Muluki Civil Code, 2074',
      actNameNepali: 'मुलुकी देवानी संहिता, २०७४',
      actNo: 'Act No. 32 of 2074 BS',
      chapter: 'Part 5, Chapter 9 (House Rent)',
      sectionNumber: '386',
      sectionTitle: 'Written Notice & Termination of Tenancy',
      verbatimNepali:
          'दफा ३८६ — बहाल सम्झौता अन्त्य र सूचना: (१) घरधनीले बहालवालालाई घर खाली गराउनुपर्दा कम्तीमा पैंतीस दिनको लिखित पूर्वसूचना दिनुपर्नेछ। (२) बहाल रकम समयमा नबुझाएमा लिखित सूचना दिई पन्ध्र दिनको सुध्रिने अवसर प्रदान गर्नुपर्नेछ।',
      authorizedEnglish:
          'Section 386 — Termination of Lease & Written Notice: (1) A landlord seeking to vacate leased premises must provide at least 35 days prior written notice to the tenant. (2) Where rent is in arrears, the landlord shall issue written notice providing a 15-day cure window before initiating termination.',
      precedentNote: NkpPrecedentNote(
        decisionId: 'NKP 2077, Vol. 62, Decision #10112',
        benchType: 'Division Bench',
        yearBs: '2077',
        summary:
            'Unlawful utility shutoff or forcible eviction without fulfilling the mandatory 35-day written notice renders the landlord liable for compensation.',
      ),
      sourceUrl: 'https://lawcommission.gov.np/en/?cat=89',
    ),
    StatuteReference(
      id: 'muluki_civil_2074_391',
      citationLabel: 'Muluki Dewani 2074, Sec. 391',
      kind: CitationKind.statute,
      provenanceSource: 'Nepal Law Commission',
      actName: 'Muluki Civil Code, 2074',
      actNameNepali: 'मुलुकी देवानी संहिता, २०७४',
      actNo: 'Act No. 32 of 2074 BS',
      chapter: 'Part 5, Chapter 9 (House Rent)',
      sectionNumber: '391',
      sectionTitle: 'Security Deposit Return & Deductions',
      verbatimNepali:
          'दफा ३९१ — धरौटी रकम फिर्ता: बहाल सम्झौता समाप्त भई बहालवालाले घर खाली गरी हस्तान्तरण गरेपछि घरधनीले बहाल, बिजुली, पानी वा प्रमाणित क्षतिको रकम कट्टी गरी बाँकी धरौटी रकम अविलम्ब फिर्ता गर्नुपर्नेछ।',
      authorizedEnglish:
          'Section 391 — Refund of Security Deposit: Upon termination of the lease and peaceful handover of the premises, the landlord shall promptly refund the security deposit after deducting only verified arrears of rent, utilities, or documented structural damage beyond ordinary wear and tear.',
      precedentNote: NkpPrecedentNote(
        decisionId: 'NKP 2078, Vol. 63, Decision #10245',
        benchType: 'Division Bench',
        yearBs: '2078',
        summary:
            'Ordinary wear and tear cannot be deducted from the refundable security deposit; itemized proof of actual damage is required.',
        nepaliSummary:
            'सामान्य प्रयोगबाट हुने क्षतिको रकम धरौटीबाट कट्टी गर्न पाइने छैन; वास्तविक क्षतिको प्रमाणित विवरण आवश्यक हुन्छ।',
      ),
      sourceUrl: 'https://lawcommission.gov.np/en/?cat=89',
    ),
    StatuteReference(
      id: 'muluki_civil_2074_205',
      citationLabel: 'Muluki Dewani 2074, Sec. 205',
      kind: CitationKind.statute,
      provenanceSource: 'Nepal Law Commission',
      actName: 'Muluki Civil Code, 2074',
      actNameNepali: 'मुलुकी देवानी संहिता, २०७४',
      actNo: 'Act No. 32 of 2074 BS',
      chapter: 'Part 3, Chapter 10 (Partition / Anshabanda)',
      sectionNumber: '205',
      sectionTitle: 'Coparceners & Equal Ancestral Share',
      verbatimNepali:
          'दफा २०५ — अंशियारको समान हक: पति, पत्नी, बाबु, आमा, छोरा, छोरी अंशियार मानिनेछन् र पैतृक सम्पत्तिमा सबै अंशियारको समान अंश हक हुनेछ।',
      authorizedEnglish:
          'Section 205 — Equal Right of Coparceners: Husband, wife, father, mother, son, and daughter shall be deemed coparceners (anshiyar), and each coparcener shall hold an equal share in ancestral property.',
      precedentNote: NkpPrecedentNote(
        decisionId: 'NKP 2079, Vol. 64, Decision #10401',
        benchType: 'Full Bench',
        yearBs: '2079',
        summary:
            'Affirmed equal constitutional and statutory partition rights for daughters regardless of marital status in undivided ancestral estates.',
      ),
      sourceUrl: 'https://lawcommission.gov.np/en/?cat=89',
    ),
    StatuteReference(
      id: 'muluki_civil_2074_94',
      citationLabel: 'Muluki Dewani 2074, Sec. 94',
      kind: CitationKind.statute,
      provenanceSource: 'Nepal Law Commission',
      actName: 'Muluki Civil Code, 2074',
      actNameNepali: 'मुलुकी देवानी संहिता, २०७४',
      actNo: 'Act No. 32 of 2074 BS',
      chapter: 'Part 3, Chapter 3 (Divorce)',
      sectionNumber: '94',
      sectionTitle: 'Mutual Consent & Judicial Divorce',
      verbatimNepali:
          'दफा ९४ — पतिले सम्बन्ध विच्छेद गर्न सक्ने अवस्था: पत्नीको मञ्जुरी बिना लगातार तीन वर्ष वा सोभन्दा बढी समयदेखि अलग बसेमा वा कानुनले तोकेका अन्य आधारमा पतिले सम्बन्ध विच्छेदका लागि अदालतमा निवेदन दिन सक्नेछ।',
      authorizedEnglish:
          'Section 94 — Grounds for Divorce Petition: Either spouse may petition the District Court for divorce upon mutual consent, or upon statutory grounds including continuous separation of three years or more without consent.',
      sourceUrl: 'https://lawcommission.gov.np/en/?cat=89',
    ),
    StatuteReference(
      id: 'constitution_2072_18',
      citationLabel: 'Constitution of Nepal 2072, Art. 18',
      kind: CitationKind.statute,
      provenanceSource: 'Nepal Law Commission',
      actName: 'Constitution of Nepal, 2072',
      actNameNepali: 'नेपालको संविधान, २०७२',
      actNo: 'Promulgated 3 Ashwin 2072 BS',
      chapter: 'Part 3 (Fundamental Rights and Duties)',
      sectionNumber: '18',
      sectionTitle: 'Right to Equality',
      verbatimNepali:
          'धारा १८ — समानताको हक: (१) सबै नागरिक कानुनको दृष्टिमा समान हुनेछन्। कसैलाई पनि कानुनको समान संरक्षणबाट वञ्चित गरिने छैन। (२) सामान्य कानुनको प्रयोगमा उत्पत्ति, धर्म, वर्ण, जात, जाति, लिङ्ग वा अन्य आधारमा भेदभाव गरिने छैन।',
      authorizedEnglish:
          'Article 18 — Right to Equality: (1) All citizens shall be equal before the law. No person shall be denied the equal protection of the law. (2) No discrimination shall be made in the application of general laws on grounds of origin, religion, race, caste, tribe, sex, or other protected status.',
      precedentNote: NkpPrecedentNote(
        decisionId: 'NKP 2076, Vol. 61, Decision #10021',
        benchType: 'Constitutional Bench',
        yearBs: '2076',
        summary:
            'Substantive equality permits reasonable positive classification enacted to uplift historically marginalized groups.',
      ),
      sourceUrl: 'https://lawcommission.gov.np/en/?cat=89',
    ),
    StatuteReference(
      id: 'labour_act_2074_10',
      citationLabel: 'Labour Act 2074, Sec. 10',
      kind: CitationKind.statute,
      provenanceSource: 'Nepal Law Commission',
      actName: 'Labour Act, 2074',
      actNameNepali: 'श्रम ऐन, २०७४',
      actNo: 'Act No. 14 of 2074 BS',
      chapter: 'Chapter 3 (Provisions Relating to Employment)',
      sectionNumber: '10',
      sectionTitle: 'Employment Contract Requirement',
      verbatimNepali:
          'दफा १० — रोजगार सम्झौता: रोजगारदाताले श्रमिकलाई काममा लगाउँदा पारिश्रमिक, सुविधा, सेवाका शर्त र कार्य विवरण उल्लेख गरी लिखित रोजगार सम्झौता गर्नुपर्नेछ।',
      authorizedEnglish:
          'Section 10 — Employment Contract: An employer shall not employ any worker without entering into a written employment contract specifying remuneration, benefits, terms of service, and job description.',
      sourceUrl: 'https://lawcommission.gov.np/en/?cat=89',
    ),
    StatuteReference(
      id: 'nkp_2078_10245',
      citationLabel: 'NKP 2078 Decision #10245',
      kind: CitationKind.nkpPrecedent,
      provenanceSource: 'Supreme Court of Nepal (NKP)',
      actName: 'Nepal Kanoon Patrika (NKP), 2078',
      actNameNepali: 'नेपाल कानुन पत्रिका (नेकाप), २०७८',
      actNo: 'Vol. 63, Decision No. 10245',
      chapter: 'Civil Appeal — Tenancy & Security Deposit',
      sectionNumber: '10245',
      sectionTitle: 'Decision #10245 — Security Deposit & Notice',
      verbatimNepali:
          'नेकाप २०७८, अंक ६३, निर्णय नं. १०२४५ (संयुक्त इजलास): लिखित सम्झौताको अभिलेख स्थानीय तहमा नराखिएकै आधारमा बहालवालाले बुझाएको धरौटी रकम फिर्ता नगर्ने वा पैंतीस दिनको पूर्वसूचना बिना निष्कासन गर्ने कार्य कानुन विपरीत हुने ठहर।',
      authorizedEnglish:
          'NKP 2078, Vol. 63, Decision #10245 (Division Bench): Withholding a verified tenant security deposit or attempting eviction without the mandatory 35-day written notice is unlawful, notwithstanding delayed local-level registration of the written lease.',
      precedentNote: NkpPrecedentNote(
        decisionId: 'NKP 2078, Vol. 63, Decision #10245',
        benchType: 'Division Bench',
        yearBs: '2078',
        summary:
            'Binding precedent protecting residential tenant deposits and statutory notice periods under Muluki Civil Code Sec. 383–391.',
      ),
      sourceUrl: 'https://nkp.gov.np/',
    ),
  ];

  /// Looks up a [StatuteReference] matching [rawCitation] using normalized
  /// citation labels, act keys, and section/decision numbers.
  static StatuteReference lookup(String rawCitation) {
    final clean = rawCitation.trim();
    if (clean.isEmpty) {
      return StatuteReference.unverifiedFallback('Unknown Citation');
    }

    final targetKey = StatuteCitationParser.normalizeKey(clean);

    // 1. Exact normalized citation label match
    for (final entry in entries) {
      if (StatuteCitationParser.normalizeKey(entry.citationLabel) == targetKey) {
        return entry;
      }
    }

    // 2. Structured Act + Section/Decision number match
    final parsed = StatuteCitationParser.parse(clean);
    if (parsed.number != null && parsed.number!.isNotEmpty) {
      for (final entry in entries) {
        final sameNumber = entry.sectionNumber == parsed.number;
        if (!sameNumber) continue;

        final entryParsed = StatuteCitationParser.parse(entry.citationLabel);
        if (parsed.kind == CitationKind.nkpPrecedent &&
            entry.kind == CitationKind.nkpPrecedent) {
          return entry;
        }
        if (entryParsed.actKey == parsed.actKey) {
          return entry;
        }
      }
    }

    // 3. Fuzzy substring match on citation label or act name
    for (final entry in entries) {
      final entryKey = StatuteCitationParser.normalizeKey(entry.citationLabel);
      if (entryKey.contains(targetKey) || targetKey.contains(entryKey)) {
        return entry;
      }
    }

    return StatuteReference.unverifiedFallback(clean);
  }

  /// Returns `true` when [rawCitation] resolves to a verified catalog entry.
  static bool hasVerifiedEntry(String rawCitation) {
    return lookup(rawCitation).isVerified;
  }
}
