import 'package:flutter/foundation.dart';

/// Language tab displayed inside the Verbatim Statute Bottom Sheet (`US-30`,
/// `US-31`).
enum StatuteLanguageTab {
  /// Official Nepali authenticated text (`नेपाली प्रमाणीकरण मूल पाठ`).
  nepali('नेपाली प्रमाणीकरण मूल पाठ'),

  /// Authorized English statutory translation (`Authorized Translation`).
  english('Authorized Translation');

  /// Label displayed on the segmented tab bar.
  final String label;

  const StatuteLanguageTab(this.label);
}

/// Classification of a legal citation badge rendered in chat (`US-29`, `US-30`).
enum CitationKind {
  /// Statutory act, code, or constitution provision.
  statute('STATUTE'),

  /// Supreme Court Nepal Kanoon Patrika (NKP) binding precedent.
  nkpPrecedent('NKP'),

  /// Procedural directive, regulation, or notice.
  directive('DIRECTIVE');

  /// Canonical wire label.
  final String wireValue;

  const CitationKind(this.wireValue);

  /// Parses a wire value into a [CitationKind].
  static CitationKind fromWireValue(String? raw) {
    final normalized = (raw ?? '').trim().toUpperCase();
    for (final value in CitationKind.values) {
      if (value.wireValue == normalized || value.name.toUpperCase() == normalized) {
        return value;
      }
    }
    return CitationKind.statute;
  }
}

/// Linked Supreme Court of Nepal (NKP) precedent interpretation (`US-32`).
@immutable
class NkpPrecedentNote {
  /// Decision identifier, e.g., `'NKP 2078, Vol. 63, Decision #10245'`.
  final String decisionId;

  /// Bench composition, e.g., `'Full Bench'`, `'Division Bench'`, `'Constitutional Bench'`.
  final String benchType;

  /// Concise holding summary explaining how the Court interprets the section.
  final String summary;

  /// Optional Nepali summary of the binding precedent.
  final String? nepaliSummary;

  /// Optional decision year in Bikram Sambat (e.g., `'2078'`).
  final String? yearBs;

  /// Creates an immutable [NkpPrecedentNote].
  const NkpPrecedentNote({
    required this.decisionId,
    required this.benchType,
    required this.summary,
    this.nepaliSummary,
    this.yearBs,
  });

  /// Serializes this precedent note to JSON.
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'decision_id': decisionId,
      'bench_type': benchType,
      'summary': summary,
      if (nepaliSummary != null && nepaliSummary!.isNotEmpty)
        'nepali_summary': nepaliSummary,
      if (yearBs != null && yearBs!.isNotEmpty) 'year_bs': yearBs,
    };
  }

  /// Reconstructs an [NkpPrecedentNote] from camelCase or snake_case JSON.
  factory NkpPrecedentNote.fromJson(Map<String, dynamic> json) {
    return NkpPrecedentNote(
      decisionId: (json['decision_id'] ?? json['decisionId'] ?? '').toString().trim(),
      benchType: (json['bench_type'] ?? json['benchType'] ?? 'Division Bench').toString().trim(),
      summary: (json['summary'] ?? '').toString().trim(),
      nepaliSummary: _cleanOptional(json['nepali_summary'] ?? json['nepaliSummary']),
      yearBs: _cleanOptional(json['year_bs'] ?? json['yearBs']),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is NkpPrecedentNote &&
        other.decisionId == decisionId &&
        other.benchType == benchType &&
        other.summary == summary &&
        other.nepaliSummary == nepaliSummary &&
        other.yearBs == yearBs;
  }

  @override
  int get hashCode => Object.hash(decisionId, benchType, summary, nepaliSummary, yearBs);
}

/// Complete verbatim statute provenance record displayed in the Statute Bottom
/// Sheet (`US-30`).
@immutable
class StatuteReference {
  /// Stable identifier for caching and deduplication.
  final String id;

  /// Inline citation chip label, e.g., `'Muluki Dewani 2074, Sec. 391'`.
  final String citationLabel;

  /// Citation category (`statute`, `nkpPrecedent`, or `directive`).
  final CitationKind kind;

  /// Official provenance body header (e.g., `'Nepal Law Commission'`).
  final String provenanceSource;

  /// Official Act name in English.
  final String actName;

  /// Official Act name in Devanagari Nepali.
  final String actNameNepali;

  /// Official Act number and enactment year, e.g., `'Act No. 32 of 2074 BS'`.
  final String actNo;

  /// Chapter/Part identifier, e.g., `'Part 4, Chapter 9'`.
  final String chapter;

  /// Section (*Dafa*) or Article (*Dhara*) number, e.g., `'391'`.
  final String sectionNumber;

  /// Section heading / title.
  final String sectionTitle;

  /// Verbatim authentic Nepali statutory text.
  final String verbatimNepali;

  /// Authorized English statutory translation.
  final String authorizedEnglish;

  /// Optional linked Supreme Court NKP precedent note (`US-32`).
  final NkpPrecedentNote? precedentNote;

  /// Optional source URL from Nepal Law Commission or Supreme Court.
  final String? sourceUrl;

  /// Whether this record came from the verified corpus/catalog vs fallback stub.
  final bool isVerified;

  /// Creates an immutable [StatuteReference].
  const StatuteReference({
    required this.id,
    required this.citationLabel,
    this.kind = CitationKind.statute,
    this.provenanceSource = 'Nepal Law Commission',
    required this.actName,
    this.actNameNepali = '',
    required this.actNo,
    required this.chapter,
    required this.sectionNumber,
    required this.sectionTitle,
    required this.verbatimNepali,
    required this.authorizedEnglish,
    this.precedentNote,
    this.sourceUrl,
    this.isVerified = true,
  });

  /// Returns the verbatim text for the selected [tab].
  String textForTab(StatuteLanguageTab tab) {
    if (tab == StatuteLanguageTab.nepali) {
      return verbatimNepali.trim().isNotEmpty
          ? verbatimNepali
          : authorizedEnglish;
    }
    return authorizedEnglish.trim().isNotEmpty
        ? authorizedEnglish
        : verbatimNepali;
  }

  /// Formatted Dafa / Section metadata line for UI headers and copied text.
  String get formattedSectionLabel =>
      kind == CitationKind.nkpPrecedent
          ? sectionTitle
          : (sectionNumber.trim().isNotEmpty
              ? 'Sec. $sectionNumber (दफा $sectionNumber)'
              : sectionTitle);

  /// Serializes this [StatuteReference] to snake_case JSON compatible with the
  /// FastAPI backend and local offline cache.
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'citation_label': citationLabel,
      'kind': kind.wireValue,
      'provenance_source': provenanceSource,
      'act_name': actName,
      'act_name_nepali': actNameNepali,
      'act_no': actNo,
      'chapter': chapter,
      'section_number': sectionNumber,
      'section_title': sectionTitle,
      'verbatim_nepali': verbatimNepali,
      'authorized_english': authorizedEnglish,
      if (precedentNote != null) 'precedent_note': precedentNote!.toJson(),
      if (sourceUrl != null && sourceUrl!.isNotEmpty) 'source_url': sourceUrl,
      'is_verified': isVerified,
    };
  }

  /// Reconstructs a [StatuteReference] from backend snake_case or Dart
  /// camelCase JSON.
  factory StatuteReference.fromJson(Map<String, dynamic> json) {
    final rawPrecedent = json['precedent_note'] ?? json['precedentNote'];
    NkpPrecedentNote? precedent;
    if (rawPrecedent is Map<String, dynamic>) {
      precedent = NkpPrecedentNote.fromJson(rawPrecedent);
    } else if (rawPrecedent is Map) {
      precedent = NkpPrecedentNote.fromJson(
        Map<String, dynamic>.from(rawPrecedent),
      );
    }

    return StatuteReference(
      id: (json['id'] ?? '').toString().trim(),
      citationLabel: (json['citation_label'] ?? json['citationLabel'] ?? '').toString().trim(),
      kind: CitationKind.fromWireValue(json['kind']?.toString()),
      provenanceSource: (json['provenance_source'] ??
              json['provenanceSource'] ??
              'Nepal Law Commission')
          .toString()
          .trim(),
      actName: (json['act_name'] ?? json['actName'] ?? '').toString().trim(),
      actNameNepali: (json['act_name_nepali'] ?? json['actNameNepali'] ?? '').toString().trim(),
      actNo: (json['act_no'] ?? json['actNo'] ?? '').toString().trim(),
      chapter: (json['chapter'] ?? '').toString().trim(),
      sectionNumber: (json['section_number'] ?? json['sectionNumber'] ?? '').toString().trim(),
      sectionTitle: (json['section_title'] ?? json['sectionTitle'] ?? '').toString().trim(),
      verbatimNepali: (json['verbatim_nepali'] ?? json['verbatimNepali'] ?? '').toString().trim(),
      authorizedEnglish: (json['authorized_english'] ?? json['authorizedEnglish'] ?? '').toString().trim(),
      precedentNote: precedent,
      sourceUrl: _cleanOptional(json['source_url'] ?? json['sourceUrl']),
      isVerified: json['is_verified'] is bool
          ? json['is_verified'] as bool
          : (json['isVerified'] is bool ? json['isVerified'] as bool : true),
    );
  }

  /// Creates an unverified fallback stub when a citation is not found in the
  /// backend or offline catalog.
  factory StatuteReference.unverifiedFallback(String rawCitation) {
    final clean = rawCitation.trim();
    final isNkp = clean.toUpperCase().contains('NKP') ||
        clean.contains('नेकाप');
    return StatuteReference(
      id: 'unverified_${clean.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_')}',
      citationLabel: clean,
      kind: isNkp ? CitationKind.nkpPrecedent : CitationKind.statute,
      provenanceSource: 'Nepal Law Commission',
      actName: clean,
      actNo: 'Pending Corpus Verification',
      chapter: 'Reference Metadata',
      sectionNumber: '',
      sectionTitle: clean,
      verbatimNepali:
          'यो उद्धरण ("$clean") को आधिकारिक मूल पाठ स्थानीय अफलाइन भण्डारमा उपलब्ध छैन। कृपया इन्टरनेट जडान वा कानुन आयोगको आधिकारिक पोर्टलबाट प्रमाणीकरण गर्नुहोस्।',
      authorizedEnglish:
          'The full verbatim text for "$clean" is not currently cached offline. Connect to the WakilAI legal RAG backend or verify directly against the Nepal Law Commission portal.',
      isVerified: false,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is StatuteReference &&
        other.id == id &&
        other.citationLabel == citationLabel &&
        other.kind == kind &&
        other.provenanceSource == provenanceSource &&
        other.actName == actName &&
        other.actNameNepali == actNameNepali &&
        other.actNo == actNo &&
        other.chapter == chapter &&
        other.sectionNumber == sectionNumber &&
        other.sectionTitle == sectionTitle &&
        other.verbatimNepali == verbatimNepali &&
        other.authorizedEnglish == authorizedEnglish &&
        other.precedentNote == precedentNote &&
        other.sourceUrl == sourceUrl &&
        other.isVerified == isVerified;
  }

  @override
  int get hashCode => Object.hash(
        id,
        citationLabel,
        kind,
        provenanceSource,
        actName,
        actNameNepali,
        actNo,
        chapter,
        sectionNumber,
        sectionTitle,
        verbatimNepali,
        authorizedEnglish,
        precedentNote,
        sourceUrl,
        isVerified,
      );
}

String? _cleanOptional(Object? value) {
  if (value == null) return null;
  final trimmed = value.toString().trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// Parsed representation of an inline legal citation label (`US-29`, `US-30`).
@immutable
class ParsedCitation {
  /// Raw label as rendered in the citation badge.
  final String raw;

  /// Detected citation category (`statute`, `nkpPrecedent`, or `directive`).
  final CitationKind kind;

  /// Extracted normalized ASCII act/source token for lookup matching.
  final String actKey;

  /// Extracted normalized ASCII section/article/decision number, if present.
  final String? number;

  /// Creates a [ParsedCitation].
  const ParsedCitation({
    required this.raw,
    required this.kind,
    required this.actKey,
    this.number,
  });
}

/// Normalizes inline Nepal law and NKP citation badges into structured lookup
/// keys (`US-29`, `US-30`).
class StatuteCitationParser {
  StatuteCitationParser._();

  static final RegExp _nkpDecisionRegex = RegExp(
    r'(?:decision|dec\.?|निर्णय)\s*#?\s*([0-9\u0966-\u096F]+)',
    caseSensitive: false,
  );

  static final RegExp _sectionNumberRegex = RegExp(
    r'(?:sec\.?|section|art\.?|article|dafa|dhara|दफा|धारा)\s*([0-9\u0966-\u096F]+)',
    caseSensitive: false,
  );

  static final RegExp _yearRegex = RegExp(r'(20[0-9]{2}|[\u0966-\u096F]{4})');

  /// Converts Devanagari numerals (`०`–`९`) to ASCII digits (`0`–`9`).
  static String normalizeDigits(String input) {
    if (input.isEmpty) return input;
    const devanagariZero = 0x0966;
    const asciiZero = 0x0030;
    final buffer = StringBuffer();
    for (final unit in input.codeUnits) {
      if (unit >= devanagariZero && unit <= devanagariZero + 9) {
        buffer.writeCharCode(asciiZero + (unit - devanagariZero));
      } else {
        buffer.writeCharCode(unit);
      }
    }
    return buffer.toString();
  }

  /// Normalizes a citation label into a lowercase alphanumeric lookup key.
  static String normalizeKey(String raw) {
    final ascii = normalizeDigits(raw.trim().toLowerCase());
    return ascii.replaceAll(RegExp(r'[\[\](),.#]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Returns `true` when [raw] refers to a Supreme Court NKP precedent ruling.
  static bool isNkpCitation(String raw) {
    final lower = raw.toLowerCase();
    return lower.contains('nkp') ||
        lower.contains('nepal kanoon patrika') ||
        raw.contains('नेकाप');
  }

  /// Parses [rawCitation] into a [ParsedCitation] for catalog and API lookup.
  static ParsedCitation parse(String rawCitation) {
    final clean = rawCitation.trim().replaceAll(RegExp(r'^\[|\]$'), '').trim();
    final normalized = normalizeDigits(clean);
    final lower = normalized.toLowerCase();

    if (isNkpCitation(clean)) {
      final decMatch = _nkpDecisionRegex.firstMatch(normalized);
      final number = decMatch?.group(1);
      final yearMatch = _yearRegex.firstMatch(normalized);
      final year = yearMatch?.group(1) ?? '';
      return ParsedCitation(
        raw: clean,
        kind: CitationKind.nkpPrecedent,
        actKey: year.isNotEmpty ? 'nkp $year' : 'nkp',
        number: number,
      );
    }

    final secMatch = _sectionNumberRegex.firstMatch(normalized);
    final number = secMatch?.group(1);

    String actKey;
    if (lower.contains('dewani') || lower.contains('civil code') || clean.contains('देवानी')) {
      actKey = 'muluki civil code 2074';
    } else if (lower.contains('faujdari') || lower.contains('penal') || lower.contains('criminal') || clean.contains('फौजदारी')) {
      actKey = 'muluki penal code 2074';
    } else if (lower.contains('constitution') || lower.contains('samvidhan') || clean.contains('संविधान')) {
      actKey = 'constitution of nepal 2072';
    } else if (lower.contains('labour') || lower.contains('labor') || clean.contains('श्रम')) {
      actKey = 'labour act 2074';
    } else if (lower.contains('companies') || lower.contains('company') || clean.contains('कम्पनी')) {
      actKey = 'companies act 2063';
    } else if (lower.contains('directive') || lower.contains('regulation') || clean.contains('निर्देशिका')) {
      return ParsedCitation(
        raw: clean,
        kind: CitationKind.directive,
        actKey: normalizeKey(clean),
        number: number,
      );
    } else {
      actKey = normalizeKey(clean);
    }

    return ParsedCitation(
      raw: clean,
      kind: CitationKind.statute,
      actKey: actKey,
      number: number,
    );
  }
}
