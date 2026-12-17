import 'package:flutter/foundation.dart';

String _cleanText(dynamic raw) => raw == null ? '' : raw.toString().trim();

/// Maps Devanagari digits to ASCII so section matching works across scripts.
String normalizeCitationDigits(String value) {
  const devanagari = '०१२३४५६७८९';
  const ascii = '0123456789';
  var result = value;
  for (var i = 0; i < devanagari.length; i++) {
    result = result.replaceAll(devanagari[i], ascii[i]);
  }
  return result;
}

/// Normalized comparison key for a section / *Dafa* number.
String normalizeCitationSection(dynamic raw) {
  var text = normalizeCitationDigits(_cleanText(raw)).toLowerCase();
  text = text.replaceFirst(
    RegExp(r'^(sec(?:tion)?|dafa|दफा|article)\.?\s*'),
    '',
  );
  return text.trim();
}

/// Supreme Court (NKP) precedent interpreting a statutory section (`US-32`).
@immutable
class SupremeCourtPrecedentNote {
  /// NKP decision identifier (e.g. `'NKP 2078 Decision #10245'`).
  final String decisionNumber;

  /// Deciding bench (`'Full Bench'`, `'Division Bench'`, `'Single Bench'`).
  final String benchType;

  /// English summary of the precedent holding.
  final String summaryEn;

  /// Nepali summary of the precedent holding, when available.
  final String summaryNp;

  /// Citation label of the NKP source, when available.
  final String citationLabel;

  /// Act name of the interpreted section.
  final String linkedActName;

  /// Normalized section number (*Dafa*) interpreted by this precedent.
  final String linkedSectionNum;

  const SupremeCourtPrecedentNote({
    required this.decisionNumber,
    this.benchType = '',
    this.summaryEn = '',
    this.summaryNp = '',
    this.citationLabel = '',
    this.linkedActName = '',
    this.linkedSectionNum = '',
  });

  bool get isEmpty =>
      decisionNumber.trim().isEmpty &&
      summaryEn.trim().isEmpty &&
      summaryNp.trim().isEmpty;

  /// Localized holding summary with cross-language fallback.
  String summaryFor({required bool isNepali}) {
    final en = summaryEn.trim();
    final np = summaryNp.trim();
    if (isNepali) {
      return np.isNotEmpty ? np : en;
    }
    return en.isNotEmpty ? en : np;
  }

  factory SupremeCourtPrecedentNote.fromJson(dynamic raw) {
    if (raw is Map) {
      final decision = _cleanText(
        raw['decision_number'] ??
            raw['decisionNumber'] ??
            raw['decision_no'] ??
            raw['nkp_decision'] ??
            raw['citation_label'] ??
            raw['citationLabel'],
      );
      return SupremeCourtPrecedentNote(
        decisionNumber: decision,
        benchType: _cleanText(
          raw['bench_type'] ?? raw['benchType'] ?? raw['bench'],
        ),
        summaryEn: _cleanText(
          raw['summary_en'] ?? raw['summaryEn'] ?? raw['summary'],
        ),
        summaryNp: _cleanText(
          raw['summary_np'] ?? raw['summaryNP'] ?? raw['summary_ne'],
        ),
        citationLabel: _cleanText(
          raw['citation_label'] ?? raw['citationLabel'],
        ),
        linkedActName: _cleanText(
          raw['linked_act_name'] ?? raw['linkedActName'],
        ),
        linkedSectionNum: normalizeCitationSection(
          raw['linked_section_num'] ?? raw['linkedSectionNum'],
        ),
      );
    }
    if (raw is String) {
      return SupremeCourtPrecedentNote(decisionNumber: raw.trim());
    }
    return const SupremeCourtPrecedentNote(decisionNumber: '');
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'decision_number': decisionNumber,
      if (benchType.trim().isNotEmpty) 'bench_type': benchType.trim(),
      if (summaryEn.trim().isNotEmpty) 'summary_en': summaryEn.trim(),
      if (summaryNp.trim().isNotEmpty) 'summary_np': summaryNp.trim(),
      if (citationLabel.trim().isNotEmpty)
        'citation_label': citationLabel.trim(),
      if (linkedActName.trim().isNotEmpty)
        'linked_act_name': linkedActName.trim(),
      if (linkedSectionNum.trim().isNotEmpty)
        'linked_section_num': linkedSectionNum.trim(),
    };
  }

  @override
  bool operator ==(Object other) =>
      other is SupremeCourtPrecedentNote &&
      other.decisionNumber == decisionNumber &&
      other.benchType == benchType &&
      other.summaryEn == summaryEn &&
      other.summaryNp == summaryNp &&
      other.citationLabel == citationLabel &&
      other.linkedActName == linkedActName &&
      other.linkedSectionNum == linkedSectionNum;

  @override
  int get hashCode => Object.hash(
    decisionNumber,
    benchType,
    summaryEn,
    summaryNp,
    citationLabel,
    linkedActName,
    linkedSectionNum,
  );
}

/// Verbatim statutory text plus linked precedent notes behind one citation
/// chip (`US-29`–`US-33`), parsed from a backend `RetrievedChunk` payload.
@immutable
class StatuteCitationDetail {
  /// Display citation label (e.g. `'Muluki Civil Code 2074, Sec. 391'`).
  final String citationLabel;

  /// Act / statute name.
  final String actName;

  /// Normalized section number (*Dafa*), possibly empty.
  final String sectionNum;

  /// Section heading, when available.
  final String sectionTitle;

  /// Chapter heading/description, when available.
  final String chapter;

  /// Corpus category (`CODES`, `NKP`, `CONSTITUTION`, ...).
  final String category;

  /// Raw retrieved chunk text (single-language fallback body).
  final String text;

  /// Authentic Nepali Devanagari statutory text, when available.
  final String textNp;

  /// Authorized English translation text, when available.
  final String textEn;

  /// Linked NKP precedent notes (`US-32`); empty when none link to this section.
  final List<SupremeCourtPrecedentNote> precedentNotes;

  const StatuteCitationDetail({
    required this.citationLabel,
    this.actName = '',
    this.sectionNum = '',
    this.sectionTitle = '',
    this.chapter = '',
    this.category = '',
    this.text = '',
    this.textNp = '',
    this.textEn = '',
    this.precedentNotes = const <SupremeCourtPrecedentNote>[],
  });

  bool get hasPrecedentNotes => precedentNotes.isNotEmpty;

  /// Body text for the Nepali authentic tab, falling back to English/raw text.
  String get nepaliText {
    if (textNp.trim().isNotEmpty) return textNp.trim();
    return textEn.trim().isNotEmpty ? textEn.trim() : text.trim();
  }

  /// Body text for the authorized-translation tab, falling back to Nepali/raw.
  String get englishText {
    if (textEn.trim().isNotEmpty) return textEn.trim();
    return textNp.trim().isNotEmpty ? textNp.trim() : text.trim();
  }

  /// Body text for the selected tab.
  String textForTab({required bool isNepali}) =>
      isNepali ? nepaliText : englishText;

  /// Whether any statutory body text (Nepali, English, or raw fallback) is
  /// available to copy.
  bool get hasCopyableText =>
      textNp.trim().isNotEmpty ||
      textEn.trim().isNotEmpty ||
      text.trim().isNotEmpty;

  /// Whether copyable text exists for the authentic Nepali tab.
  bool get hasCopyableNepaliText => nepaliText.trim().isNotEmpty;

  /// Whether copyable text exists for the authorized English translation tab.
  bool get hasCopyableEnglishText => englishText.trim().isNotEmpty;

  /// Whether copyable text exists for the selected language tab.
  bool hasCopyableTextForTab({required bool isNepali}) =>
      textForTab(isNepali: isNepali).trim().isNotEmpty;

  /// Formats the verbatim statutory text for one-tap clipboard copy (`US-33`).
  ///
  /// Returns `''` when the selected tab has no body text. When
  /// [includeAttribution] is `true` and [citationLabel] is non-empty,
  /// appends `\n— <citationLabel>`.
  String formatVerbatimCopyPayload({
    required bool isNepali,
    bool includeAttribution = true,
  }) {
    final body = textForTab(isNepali: isNepali).trim();
    if (body.isEmpty) {
      return '';
    }
    if (!includeAttribution) {
      return body;
    }
    final attribution = citationLabel.trim();
    return attribution.isEmpty ? body : '$body\n— $attribution';
  }

  /// Label-only detail used when only a citation string is available
  /// (persisted history, offline fallback): the sheet still opens with the
  /// provenance label and simply has no precedent section.
  factory StatuteCitationDetail.fromCitationLabel(String label) {
    final clean = label.trim();
    if (clean.isEmpty) {
      return const StatuteCitationDetail(citationLabel: '');
    }
    final match = RegExp(
      r'^(.*?),?\s*(?:sec(?:tion)?\.?|dafa|दफा)\s*([0-9०-९]+)\s*$',
      caseSensitive: false,
    ).firstMatch(normalizeCitationDigits(clean));
    if (match != null) {
      return StatuteCitationDetail(
        citationLabel: clean,
        actName: (match.group(1) ?? '').trim(),
        sectionNum: match.group(2) ?? '',
      );
    }
    return StatuteCitationDetail(citationLabel: clean, actName: clean);
  }

  /// Parses one backend `RetrievedChunk` map (or plain label string).
  factory StatuteCitationDetail.fromJson(dynamic raw) {
    if (raw is String) {
      return StatuteCitationDetail.fromCitationLabel(raw);
    }
    if (raw is! Map) {
      return const StatuteCitationDetail(citationLabel: '');
    }
    final actName = _cleanText(raw['act_name'] ?? raw['actName']);
    final sectionNum = normalizeCitationSection(
      raw['section_num'] ?? raw['sectionNum'],
    );
    var label = _cleanText(
      raw['citation_label'] ?? raw['citationLabel'] ?? raw['label'],
    );
    if (label.isEmpty) {
      if (actName.isNotEmpty && sectionNum.isNotEmpty) {
        label = '$actName, Sec. $sectionNum';
      } else {
        label = actName;
      }
    }
    final metadata = raw['metadata'] is Map
        ? Map<String, dynamic>.from(raw['metadata'] as Map)
        : const <String, dynamic>{};
    final rawNotes =
        raw['precedent_notes'] ??
        raw['precedentNotes'] ??
        metadata['precedent_notes'];
    final notes = <SupremeCourtPrecedentNote>[];
    if (rawNotes is List) {
      for (final item in rawNotes) {
        final note = SupremeCourtPrecedentNote.fromJson(item);
        if (!note.isEmpty) {
          notes.add(note);
        }
      }
    }
    return StatuteCitationDetail(
      citationLabel: label,
      actName: actName,
      sectionNum: sectionNum,
      sectionTitle: _cleanText(raw['section_title'] ?? raw['sectionTitle']),
      chapter: _cleanText(raw['chapter'] ?? metadata['chapter']),
      category: _cleanText(raw['category']),
      text: _cleanText(raw['text']),
      textNp: _cleanText(
        raw['text_np'] ??
            raw['textNp'] ??
            raw['text_ne'] ??
            metadata['text_np'],
      ),
      textEn: _cleanText(
        raw['text_en'] ?? raw['textEn'] ?? metadata['text_en'],
      ),
      precedentNotes: List<SupremeCourtPrecedentNote>.unmodifiable(notes),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'citation_label': citationLabel,
      if (actName.trim().isNotEmpty) 'act_name': actName.trim(),
      if (sectionNum.trim().isNotEmpty) 'section_num': sectionNum.trim(),
      if (sectionTitle.trim().isNotEmpty) 'section_title': sectionTitle.trim(),
      if (chapter.trim().isNotEmpty) 'chapter': chapter.trim(),
      if (category.trim().isNotEmpty) 'category': category.trim(),
      if (text.trim().isNotEmpty) 'text': text.trim(),
      if (textNp.trim().isNotEmpty) 'text_np': textNp.trim(),
      if (textEn.trim().isNotEmpty) 'text_en': textEn.trim(),
      if (precedentNotes.isNotEmpty)
        'precedent_notes': precedentNotes.map((note) => note.toJson()).toList(),
    };
  }

  /// Resolves the best detail for [label]: exact label match, then same
  /// section number, then a label-only fallback detail.
  static StatuteCitationDetail resolveForLabel(
    List<StatuteCitationDetail> details,
    String label,
  ) {
    final clean = label.trim();
    for (final detail in details) {
      if (detail.citationLabel.trim() == clean && clean.isNotEmpty) {
        return detail;
      }
    }
    final fallback = StatuteCitationDetail.fromCitationLabel(clean);
    if (fallback.sectionNum.isNotEmpty) {
      for (final detail in details) {
        if (detail.sectionNum == fallback.sectionNum) {
          return detail;
        }
      }
    }
    return fallback;
  }

  @override
  bool operator ==(Object other) =>
      other is StatuteCitationDetail &&
      other.citationLabel == citationLabel &&
      other.actName == actName &&
      other.sectionNum == sectionNum &&
      other.sectionTitle == sectionTitle &&
      other.chapter == chapter &&
      other.category == category &&
      other.text == text &&
      other.textNp == textNp &&
      other.textEn == textEn &&
      listEquals(other.precedentNotes, precedentNotes);

  @override
  int get hashCode => Object.hash(
    citationLabel,
    actName,
    sectionNum,
    sectionTitle,
    chapter,
    category,
    text,
    textNp,
    textEn,
    Object.hashAll(precedentNotes),
  );
}

/// Parses a backend `citations` payload into structured details, skipping
/// entries that carry neither a label nor an act name.
List<StatuteCitationDetail> parseStatuteCitationDetails(dynamic raw) {
  if (raw is! List) {
    return const <StatuteCitationDetail>[];
  }
  final details = <StatuteCitationDetail>[];
  for (final item in raw) {
    final detail = StatuteCitationDetail.fromJson(item);
    if (detail.citationLabel.trim().isEmpty && detail.actName.trim().isEmpty) {
      continue;
    }
    details.add(detail);
  }
  return List<StatuteCitationDetail>.unmodifiable(details);
}

DateTime _parseCopyTimestamp(dynamic value) {
  if (value is DateTime) {
    return value.toUtc();
  }
  if (value is String && value.trim().isNotEmpty) {
    final parsed = DateTime.tryParse(value.trim());
    if (parsed != null) {
      return parsed.toUtc();
    }
  }
  if (value is int) {
    return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
  }
  if (value is num) {
    return DateTime.fromMillisecondsSinceEpoch(value.toInt(), isUtc: true);
  }
  return DateTime.now().toUtc();
}

/// Local statutory copy audit log entry (`US-33`), persisted in
/// `SecureKeyValueStore` under `wakil.prompt.statute_copies.<safeUid>`.
@immutable
class StatuteCopyRecord {
  /// Unique local audit record identifier.
  final String id;

  /// Owner user identifier.
  final String userId;

  /// Optional chat message ID associated with the copied citation chip.
  final String messageId;

  /// Display citation label (e.g. `'Muluki Civil Code 2074, Sec. 391'`).
  final String citationLabel;

  /// Statute or act name.
  final String actName;

  /// Normalized section / *Dafa* number, if present.
  final String sectionNum;

  /// Normalized language tab of the copied text (`'EN'` or `'NP'`).
  final String language;

  /// Exact formatted text copied to the clipboard.
  final String copiedText;

  /// UTC timestamp of the copy action.
  final DateTime copiedAt;

  /// Creates an immutable [StatuteCopyRecord].
  StatuteCopyRecord({
    required this.id,
    this.userId = '',
    this.messageId = '',
    required this.citationLabel,
    this.actName = '',
    this.sectionNum = '',
    String language = 'EN',
    required this.copiedText,
    DateTime? copiedAt,
  }) : language = normalizeLanguage(language),
       copiedAt = (copiedAt ?? DateTime.now()).toUtc();

  /// Normalizes language codes and aliases into `'EN'` or `'NP'`.
  static String normalizeLanguage(dynamic raw) {
    final normalized = _cleanText(raw).toUpperCase();
    if (normalized == 'NP' ||
        normalized == 'NE' ||
        normalized == 'NEPALI' ||
        normalized == 'ने' ||
        normalized == 'नेपाली') {
      return 'NP';
    }
    return 'EN';
  }

  /// Returns a copy of this record with selected fields replaced.
  StatuteCopyRecord copyWith({
    String? id,
    String? userId,
    String? messageId,
    String? citationLabel,
    String? actName,
    String? sectionNum,
    String? language,
    String? copiedText,
    DateTime? copiedAt,
  }) {
    return StatuteCopyRecord(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      messageId: messageId ?? this.messageId,
      citationLabel: citationLabel ?? this.citationLabel,
      actName: actName ?? this.actName,
      sectionNum: sectionNum ?? this.sectionNum,
      language: language ?? this.language,
      copiedText: copiedText ?? this.copiedText,
      copiedAt: copiedAt ?? this.copiedAt,
    );
  }

  /// Serializes this record for local `SecureKeyValueStore` persistence.
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'userId': userId,
      'messageId': messageId,
      'citationLabel': citationLabel,
      'actName': actName,
      'sectionNum': sectionNum,
      'language': language,
      'copiedText': copiedText,
      'copiedAt': copiedAt.toUtc().toIso8601String(),
    };
  }

  /// Reconstructs a [StatuteCopyRecord] from camelCase or snake_case JSON.
  factory StatuteCopyRecord.fromJson(dynamic raw) {
    if (raw is! Map) {
      return StatuteCopyRecord(
        id: '',
        citationLabel: '',
        copiedText: '',
        copiedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );
    }
    return StatuteCopyRecord(
      id: _cleanText(raw['id'] ?? raw['copy_id']),
      userId: _cleanText(raw['userId'] ?? raw['user_id']),
      messageId: _cleanText(raw['messageId'] ?? raw['message_id']),
      citationLabel: _cleanText(
        raw['citationLabel'] ?? raw['citation_label'] ?? raw['label'],
      ),
      actName: _cleanText(raw['actName'] ?? raw['act_name']),
      sectionNum: _cleanText(raw['sectionNum'] ?? raw['section_num']),
      language: normalizeLanguage(raw['language']),
      copiedText: _cleanText(
        raw['copiedText'] ?? raw['copied_text'] ?? raw['formatted_copy_text'],
      ),
      copiedAt: _parseCopyTimestamp(raw['copiedAt'] ?? raw['copied_at']),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StatuteCopyRecord &&
          other.id == id &&
          other.userId == userId &&
          other.messageId == messageId &&
          other.citationLabel == citationLabel &&
          other.actName == actName &&
          other.sectionNum == sectionNum &&
          other.language == language &&
          other.copiedText == copiedText &&
          other.copiedAt.toUtc() == copiedAt.toUtc();

  @override
  int get hashCode => Object.hash(
    id,
    userId,
    messageId,
    citationLabel,
    actName,
    sectionNum,
    language,
    copiedText,
    copiedAt.toUtc(),
  );
}
