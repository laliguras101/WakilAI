import 'package:flutter/foundation.dart';

/// Structured numbered statutory takeaway extracted from or formatted into an
/// assistant legal response (`US-25`).
@immutable
class StatutoryTakeaway {
  /// 1-based ordinal position (`1`, `2`, `3`, ...).
  final int index;

  /// Canonical two-digit zero-padded display code (`'01'`, `'02'`, ...).
  final String code;

  /// Concise takeaway headline (e.g., `'Written Agreement'`).
  final String title;

  /// Statutory rule, obligation, or procedural mandate summary.
  final String summary;

  /// Grounded statutory citation associated with this takeaway, if any.
  final String? citation;

  /// Concise scannable badge label (e.g., `'35-day notice'`,
  /// `'15-day cure window'`, `'NPR 20,000'`, `'३५ दिन'`, `'रु. २०,०००'`).
  final String? highlightTag;

  /// Creates an immutable [StatutoryTakeaway].
  const StatutoryTakeaway({
    required this.index,
    required this.code,
    required this.title,
    required this.summary,
    this.citation,
    this.highlightTag,
  });

  /// Creates a normalized [StatutoryTakeaway], automatically zero-padding
  /// [code] from [index] when omitted and trimming optional metadata.
  factory StatutoryTakeaway.numbered({
    required int index,
    String? code,
    required String title,
    required String summary,
    String? citation,
    String? highlightTag,
  }) {
    final safeIndex = index < 1 ? 1 : index;
    return StatutoryTakeaway(
      index: safeIndex,
      code: normalizeCode(code, fallbackIndex: safeIndex),
      title: title.trim(),
      summary: summary.trim(),
      citation: _cleanOptional(citation),
      highlightTag: _cleanOptional(highlightTag),
    );
  }

  /// Formats a 1-based [index] as a two-digit zero-padded code (`'01'`, `'02'`).
  static String formatCode(int index) {
    final safeIndex = index < 1 ? 1 : index;
    return safeIndex.toString().padLeft(2, '0');
  }

  /// Normalizes a numeric code string (including Devanagari digits like `'०१'`)
  /// into a canonical two-digit ASCII code (`'01'`).
  static String normalizeCode(String? raw, {int fallbackIndex = 1}) {
    final normalizedDigits = StatutoryTakeawayParser.normalizeDigits(
      (raw ?? '').trim(),
    );
    final parsed = int.tryParse(normalizedDigits);
    if (parsed != null && parsed >= 1) {
      return formatCode(parsed);
    }
    return formatCode(fallbackIndex);
  }

  static String? _cleanOptional(String? value) {
    if (value == null) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Returns a copy of this takeaway with selected fields updated.
  StatutoryTakeaway copyWith({
    int? index,
    String? code,
    String? title,
    String? summary,
    String? citation,
    String? highlightTag,
    bool clearCitation = false,
    bool clearHighlightTag = false,
  }) {
    final nextIndex = index ?? this.index;
    return StatutoryTakeaway(
      index: nextIndex,
      code: code ?? (index != null ? formatCode(nextIndex) : this.code),
      title: title ?? this.title,
      summary: summary ?? this.summary,
      citation: clearCitation ? null : (citation ?? this.citation),
      highlightTag:
          clearHighlightTag ? null : (highlightTag ?? this.highlightTag),
    );
  }

  /// Serializes this takeaway for local JSON persistence.
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'index': index,
      'code': code,
      'title': title,
      'summary': summary,
      if (citation != null && citation!.isNotEmpty) 'citation': citation,
      if (highlightTag != null && highlightTag!.isNotEmpty)
        'highlightTag': highlightTag,
    };
  }

  /// Reconstructs a [StatutoryTakeaway] from Dart camelCase or FastAPI
  /// snake_case JSON.
  factory StatutoryTakeaway.fromJson(
    Map<String, dynamic> json, {
    int fallbackIndex = 1,
  }) {
    final rawIndex = json['index'];
    int? parsedIndex;
    if (rawIndex is int) {
      parsedIndex = rawIndex;
    } else if (rawIndex is num) {
      parsedIndex = rawIndex.toInt();
    } else if (rawIndex is String) {
      parsedIndex = int.tryParse(
        StatutoryTakeawayParser.normalizeDigits(rawIndex.trim()),
      );
    }

    final rawCode = json['code']?.toString();
    if ((parsedIndex == null || parsedIndex < 1) && rawCode != null) {
      parsedIndex = int.tryParse(
        StatutoryTakeawayParser.normalizeDigits(rawCode.trim()),
      );
    }

    final resolvedIndex =
        (parsedIndex != null && parsedIndex >= 1) ? parsedIndex : fallbackIndex;

    final rawTitle = (json['title'] ?? '').toString().trim();
    final rawSummary = (json['summary'] ?? '').toString().trim();
    final rawCitation =
        (json['citation'] ?? json['citation_label'] ?? json['citationLabel'])
            ?.toString();
    final rawHighlight =
        (json['highlightTag'] ?? json['highlight_tag'])?.toString();

    return StatutoryTakeaway(
      index: resolvedIndex,
      code: normalizeCode(rawCode, fallbackIndex: resolvedIndex),
      title: rawTitle,
      summary: rawSummary,
      citation: _cleanOptional(rawCitation),
      highlightTag: _cleanOptional(rawHighlight),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is StatutoryTakeaway &&
        other.index == index &&
        other.code == code &&
        other.title == title &&
        other.summary == summary &&
        other.citation == citation &&
        other.highlightTag == highlightTag;
  }

  @override
  int get hashCode =>
      Object.hash(index, code, title, summary, citation, highlightTag);
}

/// Bilingual (English / Nepali / Nepglish) parser and canonical formatter for
/// numbered statutory takeaways (`US-25`).
class StatutoryTakeawayParser {
  StatutoryTakeawayParser._();

  static final RegExp _numberedLineRegex = RegExp(
    r'^(?:#{1,4}\s+)?(?:\*{1,2})?(?:[-*]\s+)?(?:\(([0-9\u0966-\u096F]{1,2})\)|([0-9\u0966-\u096F]{1,2})[.)])\s+(?:\*{1,2})?(.+)$',
  );

  static final RegExp _inlineClauseMarkerRegex = RegExp(
    r'(?:^|[\s:;।.,\-—–])\(([0-9\u0966-\u096F]{1,2})\)\s+',
  );

  static final RegExp _disclaimerLineRegex = RegExp(
    r'^(?:\*{0,2})(?:Note|Disclaimer|Reference|References|Sources|नोट|अस्वीकरण|सन्दर्भ)(?:\*{0,2})\s*[:：]\s*(.+)$',
    caseSensitive: false,
  );

  static final RegExp _inlineCitationRegex = RegExp(
    r'`*\s*\[([^\[\]]+)\](?!\()\s*`*',
  );

  static final RegExp _boldPrefixRegex = RegExp(
    r'^\*\*(.+?)\*\*\s*(?:[:：\-—–]\s*)?(.*)$',
  );

  static final RegExp _boldColonInsideRegex = RegExp(
    r'^\*\*(.+?)\s*[:：]\*\*\s*(.*)$',
  );

  static final RegExp _plainHeadlineRegex = RegExp(
    r'^([^:：\n]{2,64}?)\s*[:：]\s+(.+)$',
  );

  static final RegExp _plainDashHeadlineRegex = RegExp(
    r'^([^—–\n]{2,64}?)\s+[—–]\s+(.+)$',
  );

  static final RegExp _englishWindowPattern = RegExp(
    r'(\d+)\s*[-\s]?\s*day(?:s)?(?:\s+written)?\s+(notice|cure(?:\s+window|\s+period)?|window|period|deadline|limit|appeal|review)',
    caseSensitive: false,
  );

  static final RegExp _englishCurePhrasePattern = RegExp(
    r'\bcure\b.{0,24}?(\d+)\s*[-\s]?\s*day(?:s)?',
    caseSensitive: false,
  );

  static final RegExp _englishNoticePhrasePattern = RegExp(
    r'(\d+)\s*[-\s]?\s*day(?:s)?\b',
    caseSensitive: false,
  );

  static final RegExp _englishNprPattern = RegExp(
    r'\b(?:NPR|NRs\.?|Rs\.?)\s*(\d[\d,]*(?:\.\d+)?)',
    caseSensitive: false,
  );

  static final RegExp _nepaliNprPattern = RegExp(
    r'(?:रु\.?\s*([0-9\u0966-\u096F,]+(?:\.[0-9\u0966-\u096F]+)?)|([0-9\u0966-\u096F,]+)\s*रुपैयाँ)',
  );

  static final RegExp _nepaliDaysPattern = RegExp(
    r'([0-9\u0966-\u096F]+)\s*दिन(?:को|भित्र|मा)?',
  );

  static final RegExp _nepaliDurationPattern = RegExp(
    r'([0-9\u0966-\u096F]+)\s*(महिना|वर्ष)',
  );

  static final RegExp _englishDurationPattern = RegExp(
    r'(\d+)\s*[-\s]?\s*(month|year)s?\b',
    caseSensitive: false,
  );

  static final RegExp _percentPattern = RegExp(
    r'([0-9\u0966-\u096F]+(?:\.[0-9\u0966-\u096F]+)?)\s*(?:%|प्रतिशत)',
  );

  static final RegExp _sectionNumberRegex = RegExp(
    r'(?:Sec\.?|Section|Sections|Art\.?|Article|Articles|dafa|dhara|दफा|धारा)\s*([0-9\u0966-\u096F]+)',
    caseSensitive: false,
  );

  static final RegExp _wordTokenRegex = RegExp(
    r'[a-z0-9\u0900-\u097F]{3,}',
    caseSensitive: false,
  );

  /// Converts Devanagari numerals (`०`–`९`) to ASCII digits (`0`–`9`).
  static String normalizeDigits(String input) {
    if (input.isEmpty) {
      return input;
    }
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

  /// Parses numbered statutory takeaways from [content], or normalizes
  /// [explicitTakeaways] when provided and non-empty.
  static List<StatutoryTakeaway> parse(
    String content, {
    List<String> citations = const <String>[],
    List<StatutoryTakeaway>? explicitTakeaways,
  }) {
    return splitContent(
      content,
      citations: citations,
      explicitTakeaways: explicitTakeaways,
    ).takeaways;
  }

  /// Parses an untyped JSON list (e.g., from FastAPI `ChatResponse['takeaways']`
  /// or local cache JSON) into normalized [StatutoryTakeaway] objects.
  static List<StatutoryTakeaway> fromJsonList(
    Object? raw, {
    List<String> citations = const <String>[],
  }) {
    if (raw is! List || raw.isEmpty) {
      return const <StatutoryTakeaway>[];
    }
    final parsed = <StatutoryTakeaway>[];
    for (var i = 0; i < raw.length; i++) {
      final entry = raw[i];
      if (entry is Map<String, dynamic>) {
        final item = StatutoryTakeaway.fromJson(entry, fallbackIndex: i + 1);
        if (item.title.isNotEmpty || item.summary.isNotEmpty) {
          parsed.add(item);
        }
      } else if (entry is Map) {
        final item = StatutoryTakeaway.fromJson(
          Map<String, dynamic>.from(entry),
          fallbackIndex: i + 1,
        );
        if (item.title.isNotEmpty || item.summary.isNotEmpty) {
          parsed.add(item);
        }
      }
    }
    if (parsed.isEmpty) {
      return const <StatutoryTakeaway>[];
    }
    return _normalizeExplicitTakeaways(parsed, citations: citations);
  }

  /// Extracts the prose summary preceding numbered takeaways (or full content
  /// when no numbered takeaways exist), skipping trailing disclaimer lines.
  static String extractLeadSummary(String content) {
    return splitContent(content).leadSummary;
  }

  /// Splits [content] into `(leadSummary, takeaways, disclaimerNote)`.
  static ({
    String leadSummary,
    List<StatutoryTakeaway> takeaways,
    String? disclaimerNote,
  }) splitContent(
    String content, {
    List<String> citations = const <String>[],
    List<StatutoryTakeaway>? explicitTakeaways,
  }) {
    final trimmed = content.trim();
    if (trimmed.isEmpty) {
      if (explicitTakeaways != null && explicitTakeaways.isNotEmpty) {
        return (
          leadSummary: '',
          takeaways: _normalizeExplicitTakeaways(
            explicitTakeaways,
            citations: citations,
          ),
          disclaimerNote: null,
        );
      }
      return (
        leadSummary: '',
        takeaways: const <StatutoryTakeaway>[],
        disclaimerNote: null,
      );
    }

    final normalizedInput = trimmed.replaceAll('\r\n', '\n');
    final extracted = _extractDisclaimerTail(normalizedInput);
    final bodyWithoutDisclaimer = extracted.body;
    final disclaimerNote = extracted.disclaimerNote;

    if (explicitTakeaways != null && explicitTakeaways.isNotEmpty) {
      // Preserve full multi-section Markdown answers (e.g. `##` headings or
      // bullet lists after a numbered list) in their original reading order
      // instead of hoisting later sections above bottom `01..05` cards.
      if (_hasStructuredSectionsAfterNumberedList(bodyWithoutDisclaimer)) {
        return (
          leadSummary: bodyWithoutDisclaimer,
          takeaways: const <StatutoryTakeaway>[],
          disclaimerNote: disclaimerNote,
        );
      }
      final lineSplit = _tryParseLineTakeaways(
        bodyWithoutDisclaimer,
        citations: citations,
      );
      final lead = lineSplit != null
          ? lineSplit.leadSummary
          : (_tryParseInlineTakeaways(
                  bodyWithoutDisclaimer,
                  citations: citations,
                )?.leadSummary ??
                bodyWithoutDisclaimer);
      return (
        leadSummary: lead,
        takeaways: _normalizeExplicitTakeaways(
          explicitTakeaways,
          citations: citations,
        ),
        disclaimerNote: disclaimerNote,
      );
    }

    if (_hasStructuredSectionsAfterNumberedList(bodyWithoutDisclaimer)) {
      return (
        leadSummary: bodyWithoutDisclaimer,
        takeaways: const <StatutoryTakeaway>[],
        disclaimerNote: disclaimerNote,
      );
    }

    final lineResult = _tryParseLineTakeaways(
      bodyWithoutDisclaimer,
      citations: citations,
    );
    if (lineResult != null && lineResult.takeaways.isNotEmpty) {
      return (
        leadSummary: lineResult.leadSummary,
        takeaways: lineResult.takeaways,
        disclaimerNote: disclaimerNote,
      );
    }

    final inlineResult = _tryParseInlineTakeaways(
      bodyWithoutDisclaimer,
      citations: citations,
    );
    if (inlineResult != null && inlineResult.takeaways.isNotEmpty) {
      return (
        leadSummary: inlineResult.leadSummary,
        takeaways: inlineResult.takeaways,
        disclaimerNote: disclaimerNote,
      );
    }

    return (
      leadSummary: bodyWithoutDisclaimer,
      takeaways: const <StatutoryTakeaway>[],
      disclaimerNote: disclaimerNote,
    );
  }

  /// Deterministically formats [leadSummary], [takeaways], and optional
  /// [disclaimerNote] into canonical markdown (`01.`, `02.`, `03.`) suitable
  /// for persistence inside `ChatMessage.content`.
  static String formatWithTakeaways(
    String leadSummary,
    List<StatutoryTakeaway> takeaways, {
    String? disclaimerNote,
  }) {
    final cleanLead = leadSummary.trim();
    final cleanNote = disclaimerNote?.trim();

    if (takeaways.isEmpty) {
      final parts = <String>[
        if (cleanLead.isNotEmpty) cleanLead,
        if (cleanNote != null && cleanNote.isNotEmpty) cleanNote,
      ];
      return parts.join('\n\n');
    }

    final buffer = StringBuffer();
    if (cleanLead.isNotEmpty) {
      buffer.writeln(cleanLead);
    }

    for (var i = 0; i < takeaways.length; i++) {
      final item = takeaways[i];
      final ordinal = item.index > 0 ? item.index : (i + 1);
      final code = StatutoryTakeaway.formatCode(ordinal);
      final cleanTitle = _stripBoldMarkers(item.title).trim();
      final cleanSummary = item.summary.trim();
      final cleanCitation = item.citation?.trim();

      final line = StringBuffer('$code. ');
      if (cleanTitle.isNotEmpty) {
        line.write('**$cleanTitle**');
        if (cleanSummary.isNotEmpty) {
          line.write(': ');
        }
      }

      if (cleanCitation != null &&
          cleanCitation.isNotEmpty &&
          !_hasInlineCitation(cleanSummary)) {
        line.write(_appendCitationToSummary(cleanSummary, cleanCitation));
      } else {
        line.write(cleanSummary);
      }

      if (i < takeaways.length - 1) {
        buffer.writeln(line.toString().trimRight());
      } else {
        buffer.write(line.toString().trimRight());
      }
    }

    if (cleanNote != null && cleanNote.isNotEmpty) {
      buffer.write('\n\n$cleanNote');
    }

    return buffer.toString().trim();
  }

  static String _appendCitationToSummary(String summary, String citation) {
    final trimmed = summary.trim();
    if (trimmed.isEmpty) {
      return '[$citation]';
    }
    if (trimmed.endsWith('।') || trimmed.endsWith('.')) {
      final punctuation = trimmed.substring(trimmed.length - 1);
      final stem = trimmed.substring(0, trimmed.length - 1).trimRight();
      return '$stem [$citation]$punctuation';
    }
    return '$trimmed [$citation]';
  }

  static bool _hasInlineCitation(String text) {
    return _inlineCitationRegex.hasMatch(text);
  }

  static List<StatutoryTakeaway> _normalizeExplicitTakeaways(
    List<StatutoryTakeaway> raw, {
    required List<String> citations,
  }) {
    final normalized = <StatutoryTakeaway>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      final index = i + 1;
      final code = StatutoryTakeaway.formatCode(index);

      var summary = item.summary.trim();
      var citation = item.citation?.trim();
      if (citation == null || citation.isEmpty) {
        final extracted = _extractInlineCitation(summary);
        summary = extracted.cleanedText;
        citation = extracted.citation ??
            _matchCitation(
              title: item.title,
              summary: summary,
              citations: citations,
            );
      }

      var cleanTitle = _stripBoldMarkers(item.title).trim();
      var cleanSummary = _stripBoldMarkers(summary).trim();
      cleanSummary = _normalizeInlineBullets(cleanSummary);
      if (cleanTitle.endsWith(':') && cleanTitle.length > 1) {
        cleanTitle = cleanTitle.substring(0, cleanTitle.length - 1).trim();
      }
      final highlightTag = item.highlightTag?.trim().isNotEmpty == true
          ? item.highlightTag!.trim()
          : detectHighlightTag('$cleanTitle $cleanSummary');

      normalized.add(
        StatutoryTakeaway(
          index: index,
          code: code,
          title: cleanTitle.isNotEmpty
              ? cleanTitle
              : _deriveFallbackTitle(cleanSummary, index),
          summary: cleanSummary,
          citation: (citation != null && citation.isNotEmpty) ? citation : null,
          highlightTag: highlightTag,
        ),
      );
    }
    return List<StatutoryTakeaway>.unmodifiable(normalized);
  }

  static ({String body, String? disclaimerNote}) _extractDisclaimerTail(
    String text,
  ) {
    final lines = text.split('\n');
    var firstDisclaimerLine = -1;
    for (var i = lines.length - 1; i >= 0; i--) {
      final trimmedLine = lines[i].trim();
      if (trimmedLine.isEmpty) {
        continue;
      }
      if (_disclaimerLineRegex.hasMatch(trimmedLine)) {
        firstDisclaimerLine = i;
      } else {
        break;
      }
    }

    if (firstDisclaimerLine == -1) {
      return (body: text.trim(), disclaimerNote: null);
    }

    final body = lines.sublist(0, firstDisclaimerLine).join('\n').trim();
    final note = lines
        .sublist(firstDisclaimerLine)
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
    return (
      body: body,
      disclaimerNote: note.isEmpty ? null : note,
    );
  }

  /// Returns true when the answer contains Markdown headings or bullet lists
  /// *after* a numbered list, meaning splitting out `01..05` cards would
  /// reorder sections and flatten structured Markdown into a wall of text.
  static bool _hasStructuredSectionsAfterNumberedList(String text) {
    final lines = text.split('\n');
    var sawNumbered = false;
    var leftNumbered = false;
    for (final line in lines) {
      final trimmed = line.trim();
      if (_numberedLineRegex.hasMatch(trimmed)) {
        sawNumbered = true;
        leftNumbered = false;
        continue;
      }
      if (!sawNumbered) continue;
      if (trimmed.isEmpty) {
        leftNumbered = true;
        continue;
      }
      if (RegExp(r'^#{1,6}\s+').hasMatch(trimmed)) {
        return true;
      }
      if (leftNumbered && RegExp(r'^[-*•]\s+').hasMatch(trimmed)) {
        return true;
      }
    }
    return false;
  }

  static ({String leadSummary, List<StatutoryTakeaway> takeaways})?
  _tryParseLineTakeaways(
    String text, {
    required List<String> citations,
  }) {
    final lines = text.split('\n');
    final leadLines = <String>[];
    final rawItems = <({int parsedNum, String body})>[];
    String? activeBody;
    int? activeNum;
    var sawNumberedItem = false;
    var stopNumberedParsing = false;
    final trailingProse = <String>[];

    for (final line in lines) {
      final trimmed = line.trim();
      final match =
          stopNumberedParsing ? null : _numberedLineRegex.firstMatch(trimmed);

      if (match != null) {
        if (activeBody != null && activeNum != null) {
          rawItems.add((parsedNum: activeNum, body: activeBody.trim()));
        }
        final numStr = normalizeDigits(
          (match.group(1) ?? match.group(2) ?? '1').trim(),
        );
        activeNum = int.tryParse(numStr) ?? (rawItems.length + 1);
        activeBody = (match.group(3) ?? '').trim();
        sawNumberedItem = true;
        continue;
      }

      if (!sawNumberedItem) {
        leadLines.add(line);
      } else if (trimmed.isEmpty) {
        if (activeBody != null && activeNum != null) {
          rawItems.add((parsedNum: activeNum, body: activeBody.trim()));
          activeBody = null;
          activeNum = null;
        } else if (stopNumberedParsing && trailingProse.isNotEmpty) {
          trailingProse.add('');
        }
      } else if (activeBody != null && !stopNumberedParsing) {
        activeBody = '$activeBody $trimmed';
      } else {
        stopNumberedParsing = true;
        trailingProse.add(line);
      }
    }

    if (activeBody != null && activeNum != null) {
      rawItems.add((parsedNum: activeNum, body: activeBody.trim()));
    }

    if (rawItems.isEmpty) {
      return null;
    }

    // Guard against accidental single-line numeric prefixes like "35. days".
    if (rawItems.length == 1 && rawItems.first.parsedNum != 1) {
      return null;
    }

    // Require non-decreasing item numbers on multi-item lists to avoid noise.
    for (var i = 1; i < rawItems.length; i++) {
      if (rawItems[i].parsedNum < rawItems[i - 1].parsedNum) {
        return null;
      }
    }

    final leadBuffer = <String>[];
    final leadCandidate = leadLines.join('\n').trim();
    if (leadCandidate.isNotEmpty) {
      leadBuffer.add(leadCandidate);
    }
    if (trailingProse.isNotEmpty) {
      leadBuffer.add(trailingProse.join('\n').trim());
    }

    final takeaways = <StatutoryTakeaway>[
      for (var i = 0; i < rawItems.length; i++)
        _buildTakeawayFromBody(
          index: i + 1,
          rawBody: rawItems[i].body,
          citations: citations,
        ),
    ];

    return (
      leadSummary: leadBuffer.join('\n\n').trim(),
      takeaways: List<StatutoryTakeaway>.unmodifiable(takeaways),
    );
  }

  static ({String leadSummary, List<StatutoryTakeaway> takeaways})?
  _tryParseInlineTakeaways(
    String text, {
    required List<String> citations,
  }) {
    final matches = _inlineClauseMarkerRegex.allMatches(text).toList();
    if (matches.length < 2) {
      return null;
    }

    // Find a valid sequential run starting at (1) / (१), rejecting statutory
    // subsection references such as `Sec. 18 (1)` or `दफा ३९१ (१)`.
    var startMatchIdx = -1;
    for (var i = 0; i < matches.length; i++) {
      final numValue = int.tryParse(
        normalizeDigits(matches[i].group(1) ?? ''),
      );
      if (numValue == 1 &&
          _isValidInlineClauseStart(text, matches[i])) {
        startMatchIdx = i;
        break;
      }
    }
    if (startMatchIdx == -1) {
      return null;
    }

    final sequential = <({int number, RegExpMatch match, int markerStart})>[];
    var expected = 1;
    for (var i = startMatchIdx; i < matches.length; i++) {
      final m = matches[i];
      final numValue = int.tryParse(normalizeDigits(m.group(1) ?? ''));
      if (numValue == expected) {
        final fullMatch = m.group(0)!;
        final parenOffset = fullMatch.indexOf('(');
        sequential.add((
          number: numValue!,
          match: m,
          markerStart: m.start + (parenOffset < 0 ? 0 : parenOffset),
        ));
        expected += 1;
      }
    }

    if (sequential.length < 2) {
      return null;
    }

    final lead = text.substring(0, sequential.first.markerStart).trim();
    final rawClauses = <String>[];
    for (var i = 0; i < sequential.length; i++) {
      final contentStart = sequential[i].match.end;
      final contentEnd =
          i + 1 < sequential.length ? sequential[i + 1].markerStart : text.length;
      var slice = text.substring(contentStart, contentEnd).trim();
      slice = slice.replaceFirst(RegExp(r'[;\s]+$'), '').trim();
      if (slice.length < 10) {
        return null;
      }
      rawClauses.add(slice);
    }

    final takeaways = <StatutoryTakeaway>[
      for (var i = 0; i < rawClauses.length; i++)
        _buildTakeawayFromBody(
          index: i + 1,
          rawBody: rawClauses[i],
          citations: citations,
        ),
    ];

    return (
      leadSummary: lead,
      takeaways: List<StatutoryTakeaway>.unmodifiable(takeaways),
    );
  }

  static StatutoryTakeaway _buildTakeawayFromBody({
    required int index,
    required String rawBody,
    required List<String> citations,
  }) {
    final code = StatutoryTakeaway.formatCode(index);
    final extractedCitation = _extractInlineCitation(rawBody);
    final bodyNoCitation = extractedCitation.cleanedText;

    String title = '';
    String summary = bodyNoCitation;

    final boldColonInside = _boldColonInsideRegex.firstMatch(bodyNoCitation);
    if (boldColonInside != null) {
      title = _stripBoldMarkers(boldColonInside.group(1) ?? '').trim();
      summary = _stripBoldMarkers(boldColonInside.group(2) ?? '').trim();
    } else {
      final boldPrefix = _boldPrefixRegex.firstMatch(bodyNoCitation);
      if (boldPrefix != null) {
        title = _stripBoldMarkers(boldPrefix.group(1) ?? '').trim();
        summary = _stripBoldMarkers(boldPrefix.group(2) ?? '').trim();
      } else {
        final normalizedForSplit = _normalizeInlineBullets(bodyNoCitation);
        final plainHeadline = _plainHeadlineRegex.firstMatch(
          normalizedForSplit,
        );
        if (plainHeadline != null) {
          final candidate = (plainHeadline.group(1) ?? '').trim();
          final rest = (plainHeadline.group(2) ?? '').trim();
          if (_isPlausibleHeadline(candidate) && rest.isNotEmpty) {
            title = _stripBoldMarkers(candidate);
            summary = _stripBoldMarkers(rest);
          }
        } else {
          final dashHeadline = _plainDashHeadlineRegex.firstMatch(
            normalizedForSplit,
          );
          if (dashHeadline != null) {
            final candidate = (dashHeadline.group(1) ?? '').trim();
            final rest = (dashHeadline.group(2) ?? '').trim();
            if (_isPlausibleHeadline(candidate) && rest.isNotEmpty) {
              title = _stripBoldMarkers(candidate);
              summary = _stripBoldMarkers(rest);
            }
          }
        }
      }
    }

    summary = _normalizeInlineBullets(_stripBoldMarkers(summary)).trim();
    if (title.endsWith(':') && title.length > 1) {
      title = title.substring(0, title.length - 1).trim();
    }
    if (title.isNotEmpty && summary.startsWith('$title:')) {
      summary = summary.substring(title.length + 1).trim();
    }
    if (summary.isEmpty && title.isNotEmpty) {
      summary = title;
      title = _deriveFallbackTitle(summary, index);
    }
    if (title.isEmpty) {
      title = _deriveFallbackTitle(summary, index);
    }

    final resolvedCitation = extractedCitation.citation ??
        _matchCitation(
          title: title,
          summary: summary,
          citations: citations,
        );

    final highlightTag = detectHighlightTag('$title $summary');

    return StatutoryTakeaway(
      index: index,
      code: code,
      title: title,
      summary: summary,
      citation: resolvedCitation,
      highlightTag: highlightTag,
    );
  }

  static bool _isPlausibleHeadline(String candidate) {
    if (candidate.isEmpty || candidate.length > 48) {
      return false;
    }
    if (candidate.contains('.') ||
        candidate.contains('।') ||
        candidate.contains('?')) {
      return false;
    }
    final words =
        candidate.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    if (words > 6) {
      return false;
    }
    final lower = candidate.toLowerCase();
    if (lower.startsWith('http') ||
        lower.startsWith('npr') ||
        lower.startsWith('note')) {
      return false;
    }
    return true;
  }

  static String _stripBoldMarkers(String text) {
    return text.replaceAll('**', '');
  }

  /// Converts flattened markdown bullet markers (`* ` / `- `) into clean
  /// newline-separated `• ` bullets so literal asterisks never render in UI.
  static String _normalizeInlineBullets(String text) {
    if (text.isEmpty || (!text.contains('* ') && !text.contains('- '))) {
      return text;
    }
    var normalized = text.trim();
    if (normalized.startsWith('* ')) {
      normalized = '• ${normalized.substring(2).trimLeft()}';
    }
    normalized = normalized.replaceAllMapped(
      RegExp(r'(?:^|\n|\s)\*\s+(?=[A-Za-z0-9\u0900-\u097F"“‘(\[])'),
      (match) {
        final raw = match.group(0) ?? '';
        if (raw.startsWith('\n')) {
          return '\n• ';
        }
        return '\n• ';
      },
    );
    return normalized.replaceFirst(RegExp(r'^\n+'), '').trim();
  }

  static String _deriveFallbackTitle(String summary, int index) {
    final clean = _stripBoldMarkers(summary)
        .replaceAll(RegExp(r'^[•\-\*\s]+'), '')
        .split('\n')
        .first
        .trim();
    if (clean.isEmpty) {
      return 'Provision ${StatutoryTakeaway.formatCode(index)}';
    }
    final colonIdx = clean.indexOf(':');
    if (colonIdx > 1 && colonIdx <= 44) {
      final candidate = clean.substring(0, colonIdx).trim();
      if (_isPlausibleHeadline(candidate)) {
        return candidate;
      }
    }
    final words = clean
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty && w != '*' && w != '•' && w != '-')
        .take(5)
        .toList();
    var phrase = words.join(' ').replaceFirst(RegExp(r'[,:;।.\-]+$'), '').trim();
    if (phrase.length > 48) {
      phrase = '${phrase.substring(0, 45).trimRight()}...';
    }
    return phrase.isEmpty
        ? 'Provision ${StatutoryTakeaway.formatCode(index)}'
        : phrase;
  }

  static ({String cleanedText, String? citation}) _extractInlineCitation(
    String rawText,
  ) {
    final matches = _inlineCitationRegex.allMatches(rawText).toList();
    if (matches.isEmpty) {
      return (cleanedText: rawText.trim(), citation: null);
    }

    final extractedLabels = <String>[];
    for (final match in matches) {
      final label = (match.group(1) ?? '').trim();
      if (label.isNotEmpty && !extractedLabels.contains(label)) {
        extractedLabels.add(label);
      }
    }

    var cleaned = rawText.replaceAll(_inlineCitationRegex, '');
    cleaned = cleaned.replaceAll(RegExp(r'`{2,}'), '');
    cleaned = cleaned.replaceAll(RegExp(r'\s+`\s*(?=[.,।;:])'), '');
    cleaned = cleaned.replaceAll(RegExp(r'\s{2,}'), ' ');
    cleaned = cleaned.replaceAllMapped(
      RegExp(r'\s+([.,।;:])'),
      (match) => match.group(1)!,
    );
    cleaned = cleaned.trim();

    return (
      cleanedText: cleaned,
      citation: extractedLabels.isEmpty ? null : extractedLabels.join('; '),
    );
  }

  static bool _isValidInlineClauseStart(String text, RegExpMatch match) {
    final full = match.group(0)!;
    final parenOffset = full.indexOf('(');
    final parenIdx = match.start + (parenOffset < 0 ? 0 : parenOffset);
    if (parenIdx == 0) {
      return true;
    }
    final prefix = text.substring(0, parenIdx).trimRight();
    if (prefix.isEmpty) {
      return true;
    }
    final tokens = prefix.split(RegExp(r'\s+'));
    final last = tokens.last.toLowerCase();
    const subsectionPrefixes = <String>{
      'sec',
      'sec.',
      'section',
      'art',
      'art.',
      'article',
      'rule',
      'clause',
      'दफा',
      'धारा',
      'नियम',
      'उपदफा',
    };
    if (subsectionPrefixes.contains(last)) {
      return false;
    }
    if (tokens.length >= 2 &&
        RegExp(r'^[0-9\u0966-\u096F]+[a-zA-Z]*$').hasMatch(last) &&
        subsectionPrefixes.contains(tokens[tokens.length - 2].toLowerCase())) {
      return false;
    }
    return true;
  }

  static String? _matchCitation({
    required String title,
    required String summary,
    required List<String> citations,
  }) {
    if (citations.isEmpty) {
      return null;
    }
    final combined = '$title $summary';
    final normalizedCombined = normalizeDigits(combined).toLowerCase();

    // 1. Exact section / article number match against citation labels.
    final itemSections = _sectionNumberRegex
        .allMatches(normalizedCombined)
        .map((m) => m.group(1)!)
        .toSet();
    if (itemSections.isNotEmpty) {
      for (final citation in citations) {
        final normalizedCitation = normalizeDigits(citation).toLowerCase();
        for (final sec in itemSections) {
          if (RegExp('(?<!\\d)$sec(?!\\d)').hasMatch(normalizedCitation)) {
            return citation;
          }
        }
      }
    }

    // 2. Statutory act / keyword overlap scoring.
    final itemTokens = _wordTokenRegex
        .allMatches(normalizedCombined)
        .map((m) => m.group(0)!)
        .toSet();
    String? bestCitation;
    var bestScore = 0;

    for (final citation in citations) {
      final normalizedCitation = normalizeDigits(citation).toLowerCase();
      final citationTokens = _wordTokenRegex
          .allMatches(normalizedCitation)
          .map((m) => m.group(0)!)
          .where((t) => !_genericTokens.contains(t))
          .toSet();
      var score = 0;
      for (final token in citationTokens) {
        if (itemTokens.contains(token)) {
          score += 1;
        }
      }
      if (score > bestScore) {
        bestScore = score;
        bestCitation = citation;
      }
    }

    if (bestScore >= 1 && bestCitation != null) {
      return bestCitation;
    }

    // 3. Unambiguous single citation fallback.
    if (citations.length == 1) {
      return citations.first;
    }
    return null;
  }

  static const Set<String> _genericTokens = <String>{
    'nepal',
    'act',
    'code',
    'sec',
    'art',
    'part',
    '2074',
    '2072',
    '2063',
    '2076',
    '२०७४',
    '२०७२',
    '२०६३',
    '२०७६',
    'ऐन',
    'दफा',
    'धारा',
    'भाग',
    'नेपाल',
  };

  /// Detects a concise statutory deadline, threshold, or quantitative highlight
  /// tag (e.g., `'35-day notice'`, `'15-day cure window'`, `'NPR 20,000'`,
  /// `'३५ दिन'`, `'१५ दिन'`, `'रु. २०,०००'`).
  static String? detectHighlightTag(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return null;
    }

    final windowMatch = _englishWindowPattern.firstMatch(trimmed);
    if (windowMatch != null) {
      final days = windowMatch.group(1)!;
      final kind = windowMatch.group(2)!.toLowerCase().trim();
      if (kind.startsWith('cure')) {
        return '$days-day cure window';
      }
      if (kind == 'notice') {
        return '$days-day notice';
      }
      return '$days-day $kind';
    }

    final curePhrase = _englishCurePhrasePattern.firstMatch(trimmed);
    if (curePhrase != null) {
      return '${curePhrase.group(1)!}-day cure window';
    }

    final enDaysMatch = _englishNoticePhrasePattern.firstMatch(trimmed);
    if (enDaysMatch != null) {
      final days = enDaysMatch.group(1)!;
      final lower = trimmed.toLowerCase();
      if (lower.contains('notice') ||
          lower.contains('vacate') ||
          lower.contains('evict') ||
          lower.contains('terminat')) {
        return '$days-day notice';
      }
      if (lower.contains('cure') || lower.contains('remedy')) {
        return '$days-day cure window';
      }
      return '$days days';
    }

    final npDaysMatch = _nepaliDaysPattern.firstMatch(trimmed);
    if (npDaysMatch != null) {
      return '${npDaysMatch.group(1)!} दिन';
    }

    final enNprMatch = _englishNprPattern.firstMatch(trimmed);
    if (enNprMatch != null) {
      return 'NPR ${enNprMatch.group(1)!}';
    }

    final npNprMatch = _nepaliNprPattern.firstMatch(trimmed);
    if (npNprMatch != null) {
      final amount = npNprMatch.group(1) ?? npNprMatch.group(2);
      if (amount != null && amount.isNotEmpty) {
        return 'रु. $amount';
      }
    }

    final npDuration = _nepaliDurationPattern.firstMatch(trimmed);
    if (npDuration != null) {
      return '${npDuration.group(1)!} ${npDuration.group(2)!}';
    }

    final enDuration = _englishDurationPattern.firstMatch(trimmed);
    if (enDuration != null) {
      final value = enDuration.group(1)!;
      final unit = enDuration.group(2)!.toLowerCase();
      final plural = value == '1' ? unit : '${unit}s';
      return '$value $plural';
    }

    final percentMatch = _percentPattern.firstMatch(trimmed);
    if (percentMatch != null) {
      return '${percentMatch.group(1)!}%';
    }

    return null;
  }
}
