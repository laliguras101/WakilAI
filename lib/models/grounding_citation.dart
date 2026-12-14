import 'package:flutter/foundation.dart';

import 'statutory_takeaway.dart';

/// Legal provenance category for a grounded inline citation badge (`US-29`).
enum GroundingSourceType {
  /// Primary Nepalese legislation (Constitution, Muluki Codes, Acts).
  statute('statute'),

  /// Supreme Court of Nepal precedent (*Nepal Kanoon Patrika* / NKP).
  nkpPrecedent('nkp_precedent'),

  /// Subordinate rules, regulations, directives, or municipal bylaws.
  regulation('regulation'),

  /// Live web legal portal reference (e.g. Supreme Court / Law Commission URL).
  web('web');

  /// Snake_case wire value aligned with FastAPI `CitationChipMeta.source_type`.
  final String wireValue;

  const GroundingSourceType(this.wireValue);

  /// Parses either snake_case (`'nkp_precedent'`) or camelCase (`'nkpPrecedent'`)
  /// source type strings, defaulting to [GroundingSourceType.statute].
  static GroundingSourceType fromWire(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    switch (normalized) {
      case 'nkp_precedent':
      case 'nkpprecedent':
      case 'nkp':
      case 'precedent':
        return GroundingSourceType.nkpPrecedent;
      case 'regulation':
      case 'regulations':
      case 'rule':
      case 'rules':
      case 'directive':
      case 'directives':
        return GroundingSourceType.regulation;
      case 'web':
      case 'url':
        return GroundingSourceType.web;
      case 'statute':
      case 'constitution':
      case 'codes':
      case 'code':
      case 'act':
      default:
        return GroundingSourceType.statute;
    }
  }
}

/// Immutable domain model for a tappable inline citation chip (`US-29`),
/// carrying statutory/NKP provenance, RAG retrieval metadata, and local
/// user verification state.
@immutable
class GroundingCitationChip {
  /// Stable deterministic or backend-assigned chip identifier.
  final String id;

  /// Canonical citation label matching `ChatMessage.citations` strings.
  final String label;

  /// Compact badge label rendered inside capsule chips.
  final String displayBadge;

  /// Classified legal source type (`statute`, `nkpPrecedent`, `regulation`, `web`).
  final GroundingSourceType sourceType;

  /// Normalized statute, code, or NKP volume name if detected.
  final String? actName;

  /// Normalized ASCII section, article, or rule number (e.g. `'391'`).
  final String? sectionNum;

  /// Normalized ASCII Supreme Court NKP decision number (e.g. `'10245'`).
  final String? decisionNumber;

  /// Backend RAG vector/BM25 chunk identifier if linked to a retrieved chunk.
  final String? chunkId;

  /// Backend corpus parent document identifier if available.
  final String? docId;

  /// Grounded excerpt or chunk text snippet for bottom-sheet preview.
  final String? snippet;

  /// Retrieval signals contributing to this hit (e.g. `['dense', 'bm25']`).
  final List<String> retrievalSources;

  /// Optional fused RAG relevance or web search score.
  final double? score;

  /// Optional authoritative source URL for web or portal citations.
  final String? url;

  /// Whether the user has verified this citation chip locally.
  final bool verified;

  /// UTC timestamp when the citation chip was verified locally.
  final DateTime? verifiedAt;

  /// Creates an immutable [GroundingCitationChip].
  const GroundingCitationChip({
    required this.id,
    required this.label,
    required this.displayBadge,
    this.sourceType = GroundingSourceType.statute,
    this.actName,
    this.sectionNum,
    this.decisionNumber,
    this.chunkId,
    this.docId,
    this.snippet,
    this.retrievalSources = const <String>[],
    this.score,
    this.url,
    this.verified = false,
    this.verifiedAt,
  });

  /// Returns a copy of this chip with selected fields updated.
  GroundingCitationChip copyWith({
    String? id,
    String? label,
    String? displayBadge,
    GroundingSourceType? sourceType,
    String? actName,
    String? sectionNum,
    String? decisionNumber,
    String? chunkId,
    String? docId,
    String? snippet,
    List<String>? retrievalSources,
    double? score,
    String? url,
    bool? verified,
    DateTime? verifiedAt,
    bool clearActName = false,
    bool clearSectionNum = false,
    bool clearDecisionNumber = false,
    bool clearChunkId = false,
    bool clearDocId = false,
    bool clearSnippet = false,
    bool clearScore = false,
    bool clearUrl = false,
    bool clearVerifiedAt = false,
  }) {
    return GroundingCitationChip(
      id: id ?? this.id,
      label: label ?? this.label,
      displayBadge: displayBadge ?? this.displayBadge,
      sourceType: sourceType ?? this.sourceType,
      actName: clearActName ? null : (actName ?? this.actName),
      sectionNum: clearSectionNum ? null : (sectionNum ?? this.sectionNum),
      decisionNumber: clearDecisionNumber
          ? null
          : (decisionNumber ?? this.decisionNumber),
      chunkId: clearChunkId ? null : (chunkId ?? this.chunkId),
      docId: clearDocId ? null : (docId ?? this.docId),
      snippet: clearSnippet ? null : (snippet ?? this.snippet),
      retrievalSources: retrievalSources != null
          ? List<String>.unmodifiable(retrievalSources)
          : this.retrievalSources,
      score: clearScore ? null : (score ?? this.score),
      url: clearUrl ? null : (url ?? this.url),
      verified: verified ?? this.verified,
      verifiedAt: clearVerifiedAt ? null : (verifiedAt ?? this.verifiedAt),
    );
  }

  /// Serializes this chip for local JSON caching (camelCase).
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'label': label,
      'displayBadge': displayBadge,
      'sourceType': sourceType.wireValue,
      if (actName != null && actName!.isNotEmpty) 'actName': actName,
      if (sectionNum != null && sectionNum!.isNotEmpty)
        'sectionNum': sectionNum,
      if (decisionNumber != null && decisionNumber!.isNotEmpty)
        'decisionNumber': decisionNumber,
      if (chunkId != null && chunkId!.isNotEmpty) 'chunkId': chunkId,
      if (docId != null && docId!.isNotEmpty) 'docId': docId,
      if (snippet != null && snippet!.isNotEmpty) 'snippet': snippet,
      if (retrievalSources.isNotEmpty)
        'retrievalSources': List<String>.from(retrievalSources),
      if (score != null) 'score': score,
      if (url != null && url!.isNotEmpty) 'url': url,
      'verified': verified,
      if (verifiedAt != null)
        'verifiedAt': verifiedAt!.toUtc().toIso8601String(),
    };
  }

  /// Reconstructs a [GroundingCitationChip] from Dart camelCase JSON or FastAPI
  /// snake_case JSON (`CitationChipMeta`, `RetrievedChunk`, or `WebSearchResult`).
  factory GroundingCitationChip.fromJson(Map<String, dynamic> json) {
    final rawUrl = _cleanOptional(
      (json['url'] ?? json['source_url'] ?? json['sourceUrl'])?.toString(),
    );
    final rawActName = _cleanOptional(
      (json['actName'] ?? json['act_name'])?.toString(),
    );
    final rawSection = _normalizeOptionalNumber(
      (json['sectionNum'] ?? json['section_num'])?.toString(),
    );
    final rawDecision = _normalizeOptionalNumber(
      (json['decisionNumber'] ?? json['decision_number'])?.toString(),
    );

    var label = _cleanOptional(
      (json['label'] ??
              json['citation_label'] ??
              json['citationLabel'] ??
              json['title'])
          ?.toString(),
    );
    if (label == null) {
      if (rawActName != null && rawSection != null) {
        label = '$rawActName, Sec. $rawSection';
      } else if (rawActName != null) {
        label = rawActName;
      } else if (rawUrl != null) {
        label = rawUrl;
      } else {
        label = '';
      }
    }

    final classified = GroundingCitationExtractor.classifyLabel(
      label,
      snippet: _cleanOptional(
        (json['snippet'] ?? json['text'] ?? json['excerpt'])?.toString(),
      ),
      chunkId: _cleanOptional(
        (json['chunkId'] ?? json['chunk_id'])?.toString(),
      ),
      docId: _cleanOptional((json['docId'] ?? json['doc_id'])?.toString()),
    );

    final rawSourceType =
        (json['sourceType'] ?? json['source_type'])?.toString();
    final rawCategory = json['category']?.toString();
    final GroundingSourceType resolvedSourceType;
    if (rawSourceType != null && rawSourceType.trim().isNotEmpty) {
      resolvedSourceType = GroundingSourceType.fromWire(rawSourceType);
    } else if (rawCategory != null && rawCategory.trim().isNotEmpty) {
      resolvedSourceType = _sourceTypeFromCategory(
        rawCategory,
        fallback: classified.sourceType,
      );
    } else if (rawUrl != null) {
      resolvedSourceType = GroundingSourceType.web;
    } else {
      resolvedSourceType = classified.sourceType;
    }

    final rawId = _cleanOptional(
      (json['id'] ??
              json['chip_id'] ??
              json['chipId'] ??
              json['chunk_id'] ??
              json['chunkId'])
          ?.toString(),
    );
    final rawBadge = _cleanOptional(
      (json['displayBadge'] ?? json['display_badge'])?.toString(),
    );

    final rawSources = json['retrievalSources'] ?? json['retrieval_sources'];
    final parsedSources = <String>[];
    if (rawSources is List) {
      for (final item in rawSources) {
        final clean = item?.toString().trim() ?? '';
        if (clean.isNotEmpty && !parsedSources.contains(clean)) {
          parsedSources.add(clean);
        }
      }
    }

    final rawScore = json['score'];
    double? parsedScore;
    if (rawScore is num) {
      parsedScore = rawScore.toDouble();
    } else if (rawScore is String) {
      parsedScore = double.tryParse(rawScore.trim());
    }

    final rawVerified = json['verified'];
    final verified = rawVerified is bool
        ? rawVerified
        : rawVerified?.toString().toLowerCase() == 'true';

    final rawVerifiedAt = json['verifiedAt'] ?? json['verified_at'];
    final parsedVerifiedAt = _parseOptionalUtcDateTime(rawVerifiedAt);

    final resolvedUrl = rawUrl ?? classified.url;
    final resolvedBadge = rawBadge ??
        (resolvedSourceType == GroundingSourceType.web &&
                classified.sourceType != GroundingSourceType.web
            ? GroundingCitationExtractor.formatDisplayBadge(
                label,
                sourceType: resolvedSourceType,
                url: resolvedUrl,
              )
            : classified.displayBadge);

    return GroundingCitationChip(
      id: rawId ?? classified.id,
      label: classified.label.isNotEmpty ? classified.label : label,
      displayBadge: resolvedBadge,
      sourceType: resolvedSourceType,
      actName: rawActName ?? classified.actName,
      sectionNum: rawSection ?? classified.sectionNum,
      decisionNumber: rawDecision ?? classified.decisionNumber,
      chunkId: classified.chunkId,
      docId: classified.docId,
      snippet: classified.snippet,
      retrievalSources: List<String>.unmodifiable(parsedSources),
      score: parsedScore,
      url: resolvedUrl,
      verified: verified,
      verifiedAt: parsedVerifiedAt,
    );
  }

  static GroundingSourceType _sourceTypeFromCategory(
    String rawCategory, {
    required GroundingSourceType fallback,
  }) {
    final upper = rawCategory.trim().toUpperCase();
    switch (upper) {
      case 'NKP':
        return GroundingSourceType.nkpPrecedent;
      case 'DIRECTIVES':
        return GroundingSourceType.regulation;
      case 'WEB':
        return GroundingSourceType.web;
      case 'CONSTITUTION':
      case 'CODES':
        return GroundingSourceType.statute;
      default:
        return fallback;
    }
  }

  static String? _cleanOptional(String? value) {
    if (value == null) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static String? _normalizeOptionalNumber(String? value) {
    final cleaned = _cleanOptional(value);
    if (cleaned == null) {
      return null;
    }
    return StatutoryTakeawayParser.normalizeDigits(cleaned)
        .replaceAll(RegExp(r'\s*[–—]\s*'), '-')
        .trim();
  }

  static DateTime? _parseOptionalUtcDateTime(Object? raw) {
    if (raw == null) {
      return null;
    }
    if (raw is DateTime) {
      return raw.toUtc();
    }
    if (raw is String && raw.trim().isNotEmpty) {
      return DateTime.tryParse(raw.trim())?.toUtc();
    }
    if (raw is num) {
      return DateTime.fromMillisecondsSinceEpoch(raw.toInt(), isUtc: true);
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is GroundingCitationChip &&
        other.id == id &&
        other.label == label &&
        other.displayBadge == displayBadge &&
        other.sourceType == sourceType &&
        other.actName == actName &&
        other.sectionNum == sectionNum &&
        other.decisionNumber == decisionNumber &&
        other.chunkId == chunkId &&
        other.docId == docId &&
        other.snippet == snippet &&
        listEquals(other.retrievalSources, retrievalSources) &&
        other.score == score &&
        other.url == url &&
        other.verified == verified &&
        other.verifiedAt?.toUtc() == verifiedAt?.toUtc();
  }

  @override
  int get hashCode => Object.hash(
        id,
        label,
        displayBadge,
        sourceType,
        actName,
        sectionNum,
        decisionNumber,
        chunkId,
        docId,
        snippet,
        Object.hashAll(retrievalSources),
        score,
        url,
        verified,
        verifiedAt?.toUtc(),
      );
}

/// Deterministic bilingual (English / Nepali / Nepglish) extractor and
/// classifier for inline grounding citation badges (`US-29`).
class GroundingCitationExtractor {
  GroundingCitationExtractor._();

  /// Maximum number of deduplicated chips emitted per message turn.
  static const int defaultMaxChips = 12;

  static final RegExp _markdownLinkRegex = RegExp(
    r'\[([^\[\]]+)\]\((https?://[^\s)]+)\)',
  );

  static final RegExp _combinedInlineRefRegex = RegExp(
    r'\[([^\[\]]+)\]\((https?://[^\s)]+)\)|\[([^\[\]]+)\](?!\()',
  );

  static final RegExp _urlInTextRegex = RegExp(
    r'(https?://[^\s\])]+)',
    caseSensitive: false,
  );

  static final RegExp _nkpStrictIndicatorRegex = RegExp(
    r'(?:\bNKP\b|\bD\.?N\.?\s*[#:\d]|\bDecision\s*(?:No\.?|#)|ने\.?का\.?प\.?|नेपाल\s+कानून\s+पत्रिका|निर्णय\s*(?:नं\.?|नम्बर)|नि\.?\s*नं\.?|नजीर)',
    caseSensitive: false,
  );

  static final RegExp _supremeCourtRegex = RegExp(
    r'(?:\bSupreme\s+Court\b|सर्वोच्च\s+अदालत)',
    caseSensitive: false,
  );

  static final RegExp _decisionNumberRegex = RegExp(
    r'(?:Decision\s*(?:No\.?|#)?|D\.?N\.?|निर्णय\s*(?:नं\.?|नम्बर)?|नि\.?\s*नं\.?|नजीर\s*(?:नं\.?)?)\s*[#:.\-]?\s*([0-9\u0966-\u096F]+)',
    caseSensitive: false,
  );

  static final RegExp _nkpHashFallbackRegex = RegExp(
    r'#\s*([0-9\u0966-\u096F]+)',
  );

  static final RegExp _regulationIndicatorRegex = RegExp(
    r'(?:\bRules?\b|\bRegulations?\b|\bDirectives?\b|\bGuidelines?\b|\bBy-?laws?\b|\bNiyamawali\b|\bNiyamabali\b|नियमावली|निर्देशिका|कार्यविधि|मापदण्ड|नियम\s*[0-9\u0966-\u096F])',
    caseSensitive: false,
  );

  static final RegExp _sectionExtractRegex = RegExp(
    r'(?:Sec(?:tion)?s?\.?|Art(?:icle)?s?\.?|Rules?\.?|dafa|dhara|दफा|धारा|नियम(?:हरू)?)\s*([0-9\u0966-\u096F]+(?:\s*[-–—]\s*[0-9\u0966-\u096F]+)?)',
    caseSensitive: false,
  );

  static final RegExp _yearLikeRulePrefixRegex = RegExp(
    r'^(?:Rules?|नियम)\s+(?:19|20)[0-9]{2}$',
    caseSensitive: false,
  );

  static final RegExp _validInlineSignalRegex = RegExp(
    r'(?:\b(?:Sec(?:tion)?s?|Art(?:icle)?s?|Rules?|Regulation(?:s)?|Directive(?:s)?|Act|Code|Constitution|Muluki|Dewani|Apradh|Faujdari|Samhita|Niyamawali|NKP|Decision|Supreme\s+Court|dafa|dhara)\b|दफा|धारा|नियम|नियमावली|निर्देशिका|ऐन|संहिता|संविधान|मुलुकी|ने\.?का\.?प\.?|निर्णय|नि\.?\s*नं\.?|नजीर|परिच्छेद|भाग|https?://|(?:19|20)[0-9]{2}|[१२][०९][०-९]{2})',
    caseSensitive: false,
  );

  static final RegExp _webPrefixRegex = RegExp(
    r'^web\s*:\s*',
    caseSensitive: false,
  );

  /// Extracts, classifies, and deduplicates [GroundingCitationChip]s from
  /// [explicitChips], explicit [citations], [takeaways], and inline bracket
  /// references inside [content], preserving ordering and capping at [maxChips].
  static List<GroundingCitationChip> extract({
    required String content,
    List<String> citations = const <String>[],
    List<StatutoryTakeaway> takeaways = const <StatutoryTakeaway>[],
    List<GroundingCitationChip>? explicitChips,
    String language = 'EN',
    int maxChips = defaultMaxChips,
  }) {
    final safeLimit = maxChips < 1 ? 1 : maxChips;
    final ordered = <GroundingCitationChip>[];
    final indexByKey = <String, int>{};
    final indexByUrl = <String, int>{};

    void addOrMergeChip(
      GroundingCitationChip candidate, {
      bool allowBareSectionDedupe = false,
    }) {
      final cleanLabel = candidate.label.trim();
      if (cleanLabel.isEmpty && (candidate.url == null || candidate.url!.isEmpty)) {
        return;
      }

      final key = normalizeKey(cleanLabel);
      final urlKey = candidate.url?.trim().toLowerCase();

      if (key.isNotEmpty && indexByKey.containsKey(key)) {
        final existingIdx = indexByKey[key]!;
        ordered[existingIdx] = _mergeChips(ordered[existingIdx], candidate);
        return;
      }
      if (urlKey != null && urlKey.isNotEmpty && indexByUrl.containsKey(urlKey)) {
        final existingIdx = indexByUrl[urlKey]!;
        ordered[existingIdx] = _mergeChips(ordered[existingIdx], candidate);
        return;
      }

      if (allowBareSectionDedupe &&
          (candidate.actName == null || candidate.actName!.isEmpty) &&
          candidate.sectionNum != null &&
          candidate.sectionNum!.isNotEmpty) {
        final targetSec = candidate.sectionNum!;
        final alreadyCovered = ordered.any(
          (chip) =>
              chip.sectionNum == targetSec &&
              chip.actName != null &&
              chip.actName!.isNotEmpty,
        );
        if (alreadyCovered) {
          return;
        }
      }

      if (ordered.length >= safeLimit) {
        return;
      }

      final targetIdx = ordered.length;
      ordered.add(candidate);
      if (key.isNotEmpty) {
        indexByKey[key] = targetIdx;
      }
      if (urlKey != null && urlKey.isNotEmpty) {
        indexByUrl[urlKey] = targetIdx;
      }
    }

    // 1. Explicit rich chips take highest precedence for metadata preservation.
    if (explicitChips != null && explicitChips.isNotEmpty) {
      for (final chip in explicitChips) {
        addOrMergeChip(chip);
      }
    }

    // 2. Explicit citation strings (e.g., ChatMessage.citations).
    for (final rawCitation in citations) {
      final clean = rawCitation.trim();
      if (clean.isEmpty) {
        continue;
      }
      addOrMergeChip(classifyLabel(clean));
    }

    // 3. Structured takeaway citations (splitting `;`-joined citations if any).
    for (final takeaway in takeaways) {
      final rawTakeawayCitation = takeaway.citation?.trim();
      if (rawTakeawayCitation == null || rawTakeawayCitation.isEmpty) {
        continue;
      }
      for (final part in _splitCitationString(rawTakeawayCitation)) {
        addOrMergeChip(classifyLabel(part), allowBareSectionDedupe: true);
      }
    }

    // 4. Inline bracket references inside `content` (`[Act, Sec.]`, `[NKP ...]`, `[Web: Title](url)`).
    if (content.trim().isNotEmpty) {
      for (final match in _combinedInlineRefRegex.allMatches(content)) {
        final linkTitle = match.group(1)?.trim();
        final linkUrl = match.group(2)?.trim();
        final bracketLabel = match.group(3)?.trim();

        if (linkTitle != null && linkUrl != null) {
          final strippedTitle = linkTitle.replaceFirst(_webPrefixRegex, '').trim();
          final resolvedLabel =
              strippedTitle.isNotEmpty ? strippedTitle : linkUrl;
          final badgeTitle =
              strippedTitle.isNotEmpty ? strippedTitle : linkTitle;
          addOrMergeChip(
            GroundingCitationChip(
              id: _deterministicId('web:$linkUrl|$resolvedLabel'),
              label: resolvedLabel,
              displayBadge: formatDisplayBadge(
                badgeTitle,
                sourceType: GroundingSourceType.web,
                url: linkUrl,
              ),
              sourceType: GroundingSourceType.web,
              url: linkUrl,
            ),
          );
          continue;
        }

        if (bracketLabel != null && _isPlausibleInlineCitation(bracketLabel)) {
          addOrMergeChip(
            classifyLabel(bracketLabel),
            allowBareSectionDedupe: true,
          );
        }
      }
    }

    return List<GroundingCitationChip>.unmodifiable(ordered);
  }

  /// Classifies a single citation [label] as statute, NKP Supreme Court
  /// precedent, regulation/rule, or web URL while extracting `actName`,
  /// `sectionNum`, and `decisionNumber`.
  static GroundingCitationChip classifyLabel(
    String label, {
    String? snippet,
    String? chunkId,
    String? docId,
  }) {
    final trimmedInput = label.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (trimmedInput.isEmpty) {
      return GroundingCitationChip(
        id: 'chip_empty',
        label: '',
        displayBadge: '',
        sourceType: GroundingSourceType.statute,
        snippet: _cleanText(snippet),
        chunkId: _cleanText(chunkId),
        docId: _cleanText(docId),
      );
    }

    final linkMatch = _markdownLinkRegex.firstMatch(trimmedInput);
    if (linkMatch != null && linkMatch.start == 0 && linkMatch.end == trimmedInput.length) {
      final rawTitle = (linkMatch.group(1) ?? '').trim();
      final linkUrl = (linkMatch.group(2) ?? '').trim();
      final cleanTitle = rawTitle.replaceFirst(_webPrefixRegex, '').trim();
      final resolvedLabel = cleanTitle.isNotEmpty ? cleanTitle : linkUrl;
      return GroundingCitationChip(
        id: _deterministicId('web:$linkUrl|$resolvedLabel'),
        label: resolvedLabel,
        displayBadge: formatDisplayBadge(
          resolvedLabel,
          sourceType: GroundingSourceType.web,
          url: linkUrl,
        ),
        sourceType: GroundingSourceType.web,
        chunkId: _cleanText(chunkId),
        docId: _cleanText(docId),
        snippet: _cleanText(snippet),
        url: linkUrl,
      );
    }

    final urlMatch = _urlInTextRegex.firstMatch(trimmedInput);
    if (urlMatch != null || _webPrefixRegex.hasMatch(trimmedInput)) {
      final resolvedUrl = urlMatch?.group(1);
      final cleanWithoutWebPrefix =
          trimmedInput.replaceFirst(_webPrefixRegex, '').trim();
      return GroundingCitationChip(
        id: _deterministicId(resolvedUrl ?? trimmedInput),
        label: trimmedInput,
        displayBadge: formatDisplayBadge(
          cleanWithoutWebPrefix.isNotEmpty ? cleanWithoutWebPrefix : trimmedInput,
          sourceType: GroundingSourceType.web,
          url: resolvedUrl,
        ),
        sourceType: GroundingSourceType.web,
        chunkId: _cleanText(chunkId),
        docId: _cleanText(docId),
        snippet: _cleanText(snippet),
        url: resolvedUrl,
      );
    }

    final isRegulation = _regulationIndicatorRegex.hasMatch(trimmedInput);
    final isNkpPrecedent = _nkpStrictIndicatorRegex.hasMatch(trimmedInput) ||
        (!isRegulation && _supremeCourtRegex.hasMatch(trimmedInput));

    if (isNkpPrecedent) {
      final decisionNum = _extractDecisionNumber(trimmedInput);
      final sectionMatch = _findPrimarySectionMatch(trimmedInput);
      final sectionNum = sectionMatch != null
          ? _normalizeNumber(sectionMatch.group(1)!)
          : null;
      final actName = _extractNkpActName(trimmedInput);
      return GroundingCitationChip(
        id: _cleanText(chunkId) ?? _deterministicId(trimmedInput),
        label: trimmedInput,
        displayBadge: formatDisplayBadge(
          trimmedInput,
          sourceType: GroundingSourceType.nkpPrecedent,
        ),
        sourceType: GroundingSourceType.nkpPrecedent,
        actName: actName,
        sectionNum: sectionNum,
        decisionNumber: decisionNum,
        chunkId: _cleanText(chunkId),
        docId: _cleanText(docId),
        snippet: _cleanText(snippet),
      );
    }

    final sectionMatch = _findPrimarySectionMatch(trimmedInput);
    final sectionNum = sectionMatch != null
        ? _normalizeNumber(sectionMatch.group(1)!)
        : null;
    final sourceType = isRegulation
        ? GroundingSourceType.regulation
        : GroundingSourceType.statute;

    String? actName;
    if (sectionMatch != null) {
      final prefix = trimmedInput
          .substring(0, sectionMatch.start)
          .replaceFirst(RegExp(r'[\s,;:\-—–(]+$'), '')
          .trim();
      actName = prefix.isEmpty ? null : prefix;
    } else {
      actName = trimmedInput;
    }

    return GroundingCitationChip(
      id: _cleanText(chunkId) ?? _deterministicId(trimmedInput),
      label: trimmedInput,
      displayBadge: formatDisplayBadge(trimmedInput, sourceType: sourceType),
      sourceType: sourceType,
      actName: actName,
      sectionNum: sectionNum,
      chunkId: _cleanText(chunkId),
      docId: _cleanText(docId),
      snippet: _cleanText(snippet),
    );
  }

  /// Normalizes a citation label for case- and digit-insensitive deduplication.
  static String normalizeKey(String raw) {
    return StatutoryTakeawayParser.normalizeDigits(raw)
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'[\s,;।.]+$'), '');
  }

  /// Formats a concise capsule display badge from [label] and [sourceType].
  static String formatDisplayBadge(
    String label, {
    required GroundingSourceType sourceType,
    String? url,
  }) {
    final clean = label.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (sourceType == GroundingSourceType.web) {
      if (clean.isNotEmpty && !_urlInTextRegex.hasMatch(clean)) {
        final body = clean.replaceFirst(_webPrefixRegex, '').trim();
        final badge = 'Web: ${body.isNotEmpty ? body : clean}';
        return _clampBadge(badge);
      }
      if (url != null && url.isNotEmpty) {
        final host = Uri.tryParse(url)?.host ?? '';
        if (host.isNotEmpty) {
          return _clampBadge('Web: $host');
        }
      }
    }
    return _clampBadge(clean);
  }

  static String _clampBadge(String badge, {int maxChars = 48}) {
    if (badge.length <= maxChars) {
      return badge;
    }
    return '${badge.substring(0, maxChars - 3).trimRight()}...';
  }

  static bool _isPlausibleInlineCitation(String label) {
    final clean = label.trim();
    if (clean.length < 4 || clean.length > 160) {
      return false;
    }
    if (RegExp(r'^[0-9\u0966-\u096F.\s]+$').hasMatch(clean)) {
      return false;
    }
    final lower = clean.toLowerCase();
    if (lower == 'note' ||
        lower == 'sic' ||
        lower == 'citation needed' ||
        lower == '...') {
      return false;
    }
    return _validInlineSignalRegex.hasMatch(clean);
  }

  static List<String> _splitCitationString(String raw) {
    if (!raw.contains(';')) {
      return <String>[raw.trim()];
    }
    return raw
        .split(';')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
  }

  static String? _extractDecisionNumber(String text) {
    final match = _decisionNumberRegex.firstMatch(text);
    if (match != null) {
      return _normalizeNumber(match.group(1)!);
    }
    final fallback = _nkpHashFallbackRegex.firstMatch(text);
    if (fallback != null) {
      return _normalizeNumber(fallback.group(1)!);
    }
    return null;
  }

  static String _extractNkpActName(String text) {
    final decisionMatch = _decisionNumberRegex.firstMatch(text);
    if (decisionMatch != null) {
      final prefix = text
          .substring(0, decisionMatch.start)
          .replaceFirst(RegExp(r'[\s,;:\-—–(]+$'), '')
          .trim();
      if (prefix.isNotEmpty) {
        return prefix;
      }
    }
    final hashMatch = _nkpHashFallbackRegex.firstMatch(text);
    if (hashMatch != null) {
      final prefix = text
          .substring(0, hashMatch.start)
          .replaceFirst(RegExp(r'[\s,;:\-—–(]+$'), '')
          .trim();
      if (prefix.isNotEmpty) {
        return prefix;
      }
    }
    return text.contains(RegExp(r'[\u0900-\u097F]'))
        ? 'नेकाप (सर्वोच्च अदालत)'
        : 'Supreme Court NKP';
  }

  static String _normalizeNumber(String raw) {
    return StatutoryTakeawayParser.normalizeDigits(raw)
        .replaceAll(RegExp(r'\s*[–—]\s*'), '-')
        .trim();
  }

  static RegExpMatch? _findPrimarySectionMatch(String text) {
    for (final match in _sectionExtractRegex.allMatches(text)) {
      final full = StatutoryTakeawayParser.normalizeDigits(
        match.group(0) ?? '',
      ).trim();
      if (_yearLikeRulePrefixRegex.hasMatch(full)) {
        continue;
      }
      return match;
    }
    return null;
  }

  static String? _cleanText(String? value) {
    if (value == null) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static GroundingCitationChip _mergeChips(
    GroundingCitationChip existing,
    GroundingCitationChip incoming,
  ) {
    final mergedSources = <String>[
      ...existing.retrievalSources,
      for (final s in incoming.retrievalSources)
        if (!existing.retrievalSources.contains(s)) s,
    ];
    final resolvedVerified = existing.verified || incoming.verified;
    final resolvedVerifiedAt = existing.verifiedAt ?? incoming.verifiedAt;
    return existing.copyWith(
      actName: (existing.actName != null && existing.actName!.isNotEmpty)
          ? existing.actName
          : incoming.actName,
      sectionNum:
          (existing.sectionNum != null && existing.sectionNum!.isNotEmpty)
              ? existing.sectionNum
              : incoming.sectionNum,
      decisionNumber: (existing.decisionNumber != null &&
              existing.decisionNumber!.isNotEmpty)
          ? existing.decisionNumber
          : incoming.decisionNumber,
      chunkId: (existing.chunkId != null && existing.chunkId!.isNotEmpty)
          ? existing.chunkId
          : incoming.chunkId,
      docId: (existing.docId != null && existing.docId!.isNotEmpty)
          ? existing.docId
          : incoming.docId,
      snippet: (existing.snippet != null && existing.snippet!.isNotEmpty)
          ? existing.snippet
          : incoming.snippet,
      retrievalSources: mergedSources.isEmpty
          ? const <String>[]
          : List<String>.unmodifiable(mergedSources),
      score: existing.score ?? incoming.score,
      url: (existing.url != null && existing.url!.isNotEmpty)
          ? existing.url
          : incoming.url,
      verified: resolvedVerified,
      verifiedAt: resolvedVerifiedAt,
    );
  }

  static String _deterministicId(String input) {
    const int fnvOffset = 0x811c9dc5;
    const int fnvPrime = 0x01000193;
    var hash = fnvOffset;
    for (final unit in normalizeKey(input).codeUnits) {
      hash ^= unit;
      hash = (hash * fnvPrime) & 0xffffffff;
    }
    return 'chip_${hash.toRadixString(16).padLeft(8, '0')}';
  }
}
