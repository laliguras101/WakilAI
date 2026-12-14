import 'package:flutter/foundation.dart';

import 'grounding_citation.dart';
import 'statute_citation.dart';
import 'statutory_takeaway.dart';

export 'grounding_citation.dart';
export 'statute_citation.dart'
    show
        StatuteCitationDetail,
        SupremeCourtPrecedentNote,
        normalizeCitationDigits,
        normalizeCitationSection,
        parseStatuteCitationDetails;
export 'statutory_takeaway.dart';

/// Input modality used to compose or submit a user prompt in `US-17`.
enum PromptInputModality {
  /// Standard typed keyboard prompt.
  text('text'),

  /// Speech-to-text microphone dictation inserted into the prompt bar.
  voiceDictation('mic_dictation'),

  /// Direct Live Voice conversational query.
  liveVoice('live_voice');

  /// Wire format sent to FastAPI `ChatRequest.input_modality` and stored in DB.
  final String wireValue;

  const PromptInputModality(this.wireValue);

  /// Alias for [wireValue] matching REST/Firestore wire serialization.
  String get wireString => wireValue;

  /// Human-readable display label for UI badges and audit metadata.
  String get label {
    switch (this) {
      case PromptInputModality.text:
        return 'Text';
      case PromptInputModality.voiceDictation:
        return 'Mic Dictation';
      case PromptInputModality.liveVoice:
        return 'Live Voice';
    }
  }

  /// Parses a wire string (`'text'`, `'mic_dictation'`, `'live_voice'`) or enum
  /// name into a [PromptInputModality], defaulting to [PromptInputModality.text].
  static PromptInputModality fromWireValue(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in PromptInputModality.values) {
      if (value.wireValue == normalized ||
          value.name.toLowerCase() == normalized) {
        return value;
      }
    }
    return PromptInputModality.text;
  }
}

/// Script/language family detected for a user prompt in the floating bar.
enum DetectedInputScript {
  /// Standard English or non-Nepali Latin text.
  english,

  /// Devanagari Nepali script (`\u0900-\u097F`).
  nepali,

  /// Romanized Nepali (Nepglish) legal or conversational queries.
  nepglish,
}

/// Presentation and API language helpers for [DetectedInputScript].
extension DetectedInputScriptX on DetectedInputScript {
  /// Compact script badge label shown in the floating prompt bar (`US-17`).
  String get badgeLabel {
    switch (this) {
      case DetectedInputScript.english:
        return 'EN';
      case DetectedInputScript.nepali:
        return 'नेपाली';
      case DetectedInputScript.nepglish:
        return 'Nepglish';
    }
  }

  /// Language tag expected by FastAPI `ChatRequest.language` and Firestore
  /// `ChatSession.language` (`'EN'` or `'NP'`).
  String get apiLanguage {
    switch (this) {
      case DetectedInputScript.nepali:
        return 'NP';
      case DetectedInputScript.english:
      case DetectedInputScript.nepglish:
        return 'EN';
    }
  }
}

/// Deterministic script detector supporting English, Devanagari Nepali, and
/// Romanized Nepglish legal queries (`US-17`).
class PromptScriptDetector {
  PromptScriptDetector._();

  static final RegExp _devanagariPattern = RegExp(r'[\u0900-\u097F]');
  static final RegExp _asciiWordPattern = RegExp(r'[a-z]+');

  static const Set<String> _strongNepglishTokens = <String>{
    'dafa',
    'kanun',
    'kanoon',
    'samvidhan',
    'sambidhan',
    'muluki',
    'gharbahal',
    'ghar',
    'gharbeti',
    'gharbheti',
    'ke',
    'kasto',
    'tapai',
    'hajur',
    'nagarikta',
    'karja',
    'byaj',
    'sampatti',
    'bhada',
    'dhara',
    'ain',
    'niyam',
    'dewani',
    'faujdari',
    'bahal',
    'ansha',
    'jarimana',
    'sajaya',
    'adalat',
    'mudda',
    'wakil',
    'nyaya',
    'talab',
    'jyala',
    'bibaha',
    'bihaha',
    'chhodpatra',
    'sambandha',
    'bicched',
    'firyad',
    'phirad',
    'phiradpatra',
    'dinuparchha',
    'dinuparcha',
    'parchha',
    'parcha',
    'milchha',
    'milcha',
    'hunchha',
    'huncha',
    'chha',
    'cha',
    'chhan',
    'chhaina',
    'chaina',
    'barema',
    'bhannuhos',
    'kati',
    'kasari',
    'nikalna',
    'nikalne',
    'dharauti',
  };

  static const Set<String> _generalNepglishTokens = <String>{
    'ho',
    'ra',
    'le',
    'din',
    'mahina',
    'suchana',
    'myad',
    'ma',
    'ko',
    'lai',
    'bata',
    'haru',
    'mero',
    'hamro',
    'kina',
    'kun',
    'haina',
    'hoina',
    'bhane',
    'pachhi',
    'aghi',
    'mathi',
    'garna',
    'garnu',
    'lagne',
    'badhauna',
  };

  /// Classifies [text] as [DetectedInputScript.nepali],
  /// [DetectedInputScript.nepglish], or [DetectedInputScript.english].
  static DetectedInputScript detect(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return DetectedInputScript.english;
    }

    if (_devanagariPattern.hasMatch(trimmed)) {
      return DetectedInputScript.nepali;
    }

    final tokens = _asciiWordPattern
        .allMatches(trimmed.toLowerCase())
        .map((match) => match.group(0)!)
        .toSet();
    if (tokens.isEmpty) {
      return DetectedInputScript.english;
    }

    if (tokens.any(_strongNepglishTokens.contains)) {
      return DetectedInputScript.nepglish;
    }

    final generalHits = tokens.where(_generalNepglishTokens.contains).length;
    if (generalHits >= 2) {
      return DetectedInputScript.nepglish;
    }

    return DetectedInputScript.english;
  }

  static const Map<String, String> _nepglishToStatutoryTerm = <String, String>{
        'gharbeti': 'landlord',
        'gharbheti': 'landlord',
        'gharbahal': 'house rent tenancy',
        'bahal': 'rent tenancy',
        'bhada': 'rent',
        'dharauti': 'security deposit',
        'nikalna': 'evict vacate',
        'nikalne': 'evict vacate',
        'din': 'days',
        'mahina': 'months',
        'suchana': 'notice',
        'myad': 'notice period',
        'dafa': 'section',
        'dhara': 'article',
        'kanun': 'law statute',
        'kanoon': 'law statute',
        'samvidhan': 'constitution',
        'sambidhan': 'constitution',
        'muluki': 'muluki civil code',
        'dewani': 'civil',
        'faujdari': 'criminal',
        'ansha': 'inheritance partition',
        'bibaha': 'marriage',
        'bihaha': 'marriage',
        'chhodpatra': 'divorce',
        'bicched': 'divorce',
        'adalat': 'court',
        'mudda': 'case lawsuit',
      };

  /// Normalizes Romanized Nepglish legal terms into English statutory equivalents
  /// for RAG query augmentation (`US-23`).
  static String normalizeNepglishForRag(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final tokens = _asciiWordPattern
        .allMatches(trimmed.toLowerCase())
        .map((m) => m.group(0)!)
        .toList();
    final expansions = <String>[];
    for (final token in tokens) {
      final mapped = _nepglishToStatutoryTerm[token];
      if (mapped != null && !trimmed.toLowerCase().contains(mapped)) {
        expansions.add(mapped);
      }
    }
    if (expansions.isEmpty) {
      return trimmed;
    }
    return '$trimmed (${expansions.join(', ')})';
  }
}

DateTime _parseTimestamp(dynamic value, {DateTime? fallback}) {
  if (value is DateTime) {
    return value.toUtc();
  }
  if (value is String) {
    final parsed = DateTime.tryParse(value);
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
  return (fallback ?? DateTime.now()).toUtc();
}

String _normalizeBlueprintLanguage(String? language) {
  final upper = (language ?? '').trim().toUpperCase();
  return upper == 'NP' ? 'NP' : 'EN';
}

String _normalizeMessageSender(String? sender) {
  final upper = (sender ?? '').trim().toUpperCase();
  switch (upper) {
    case 'ASSISTANT':
      return 'ASSISTANT';
    case 'VOICE':
      return 'VOICE';
    case 'USER':
    default:
      return 'USER';
  }
}

List<String> _parseCitations(dynamic raw) {
  if (raw is! List) {
    return const <String>[];
  }
  final citations = <String>[];
  for (final item in raw) {
    if (item is String) {
      final trimmed = item.trim();
      if (trimmed.isNotEmpty) {
        citations.add(trimmed);
      }
    } else if (item is Map) {
      final label =
          (item['citation_label'] ??
              item['citationLabel'] ??
              item['label'] ??
              '')
          .toString()
          .trim();
      if (label.isNotEmpty) {
        citations.add(label);
        continue;
      }
      final act = (item['act_name'] ?? item['actName'] ?? '').toString().trim();
      final sec = (item['section_num'] ?? item['sectionNum'] ?? '')
          .toString()
          .trim();
      if (act.isNotEmpty && sec.isNotEmpty) {
        citations.add('$act, Sec. $sec');
      } else if (act.isNotEmpty) {
        citations.add(act);
      }
    }
  }
  return List<String>.unmodifiable(citations);
}

/// Persistent representation of a legal inquiry conversation thread matching
/// `ChatSession` in `firebase-blueprint.json` (`/users/{userId}/chats/{chatId}`).
@immutable
class PromptChatSessionRecord {
  /// Document identifier (`chatId`).
  final String id;

  /// UID of the authenticated owner.
  final String userId;

  /// Conversation title.
  final String title;

  /// Preview of the most recent message.
  final String lastMessage;

  /// Whether this conversation is pinned in the slide-out drawer.
  final bool pinned;

  /// Active language code for the session (`'EN'` or `'NP'`).
  final String language;

  /// UTC timestamp of creation.
  final DateTime createdAt;

  /// UTC timestamp of last update.
  final DateTime updatedAt;

  /// Creates a [PromptChatSessionRecord].
  PromptChatSessionRecord({
    required this.id,
    required this.userId,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.lastMessage = '',
    this.pinned = false,
    String language = 'EN',
  }) : language = _normalizeBlueprintLanguage(language);

  /// Returns a copy of this session record with selected fields replaced.
  PromptChatSessionRecord copyWith({
    String? id,
    String? userId,
    String? title,
    String? lastMessage,
    bool? pinned,
    String? language,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return PromptChatSessionRecord(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      title: title ?? this.title,
      lastMessage: lastMessage ?? this.lastMessage,
      pinned: pinned ?? this.pinned,
      language: language ?? this.language,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  /// Serializes this session for local JSON persistence.
  Map<String, dynamic> toJson() {
    return <String, dynamic>{'id': id, ...toFirestoreMap()};
  }

  /// Serializes this session matching the `ChatSession` schema in
  /// `firebase-blueprint.json`.
  Map<String, dynamic> toFirestoreMap() {
    return <String, dynamic>{
      'userId': userId,
      'title': title,
      'lastMessage': lastMessage,
      'pinned': pinned,
      'language': language,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'updatedAt': updatedAt.toUtc().toIso8601String(),
    };
  }

  /// Reconstructs a [PromptChatSessionRecord] from JSON or Firestore data.
  factory PromptChatSessionRecord.fromJson(
    Map<String, dynamic> json, {
    String? id,
  }) {
    final now = DateTime.now().toUtc();
    final createdAt = _parseTimestamp(json['createdAt'], fallback: now);
    final updatedAt = _parseTimestamp(json['updatedAt'], fallback: createdAt);
    return PromptChatSessionRecord(
      id: id ?? (json['id'] as String? ?? ''),
      userId: json['userId'] as String? ?? '',
      title: json['title'] as String? ?? 'New Legal Inquiry',
      lastMessage: json['lastMessage'] as String? ?? '',
      pinned: json['pinned'] as bool? ?? false,
      language: json['language'] as String? ?? 'EN',
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PromptChatSessionRecord &&
        other.id == id &&
        other.userId == userId &&
        other.title == title &&
        other.lastMessage == lastMessage &&
        other.pinned == pinned &&
        other.language == language &&
        other.createdAt.toUtc() == createdAt.toUtc() &&
        other.updatedAt.toUtc() == updatedAt.toUtc();
  }

  @override
  int get hashCode => Object.hash(
        id,
        userId,
        title,
        lastMessage,
        pinned,
        language,
        createdAt.toUtc(),
        updatedAt.toUtc(),
      );
}

/// Persistent representation of a single chat turn matching `ChatMessage` in
/// `firebase-blueprint.json` (`/users/{userId}/chats/{chatId}/messages/{messageId}`).
@immutable
class PromptMessageRecord {
  /// Document identifier (`messageId`).
  final String id;

  /// UID of the authenticated owner.
  final String userId;

  /// Parent [PromptChatSessionRecord.id].
  final String chatId;

  /// Message origin role (`'USER'`, `'ASSISTANT'`, or `'VOICE'`).
  final String sender;

  /// Message text body.
  final String content;

  /// Input modality associated with this message (`text`, `mic_dictation`,
  /// `live_voice`).
  final PromptInputModality modality;

  /// Script detected for this message (`english`, `nepali`, `nepglish`).
  final DetectedInputScript detectedScript;

  /// Bounded list of statutory citation labels referenced in the message.
  final List<String> citations;

  /// Transient structured citation details (verbatim text + linked NKP
  /// precedent notes, `US-32`) resolved from the backend payload. Kept out
  /// of [toFirestoreMap] so the 9-field `ChatMessage` contract is unchanged.
  final List<StatuteCitationDetail> citationDetails;

  /// Numbered statutory takeaways parsed from or attached to this message
  /// (`US-25`).
  final List<StatutoryTakeaway> takeaways;

  /// Extracted or backend-hydrated tappable grounding citation chips (`US-29`).
  ///
  /// Persisted locally in JSON and `PromptDatabaseService`, never added to the
  /// strict Firestore `ChatMessage` field payload.
  final List<GroundingCitationChip> groundingChips;

  /// Whether this message links to a drafted legal canvas document.
  final bool hasCanvasDoc;

  /// ID of the linked `LegalDocument` if [hasCanvasDoc] is `true`, else `''`.
  final String canvasDocId;

  /// Whether this assistant response was flagged for legal audit.
  final bool flagged;

  /// Optional user feedback (`'up'`, `'down'`, or `null`).
  final String? feedback;

  /// Transient UI flag indicating the assistant message is currently streaming.
  final bool isStreaming;

  /// UTC timestamp of message creation.
  final DateTime createdAt;

  /// Creates a [PromptMessageRecord].
  PromptMessageRecord({
    required this.id,
    required this.userId,
    required this.chatId,
    required String sender,
    required this.content,
    required this.createdAt,
    this.modality = PromptInputModality.text,
    this.detectedScript = DetectedInputScript.english,
    List<String> citations = const <String>[],
    List<StatutoryTakeaway>? takeaways,
    List<StatuteCitationDetail> citationDetails =
        const <StatuteCitationDetail>[],
    List<GroundingCitationChip>? groundingChips,
    this.hasCanvasDoc = false,
    this.canvasDocId = '',
    this.flagged = false,
    this.feedback,
    this.isStreaming = false,
  })  : sender = _normalizeMessageSender(sender),
        citations = List<String>.unmodifiable(citations),
       citationDetails = List<StatuteCitationDetail>.unmodifiable(
         citationDetails,
       ),
        takeaways = List<StatutoryTakeaway>.unmodifiable(
          takeaways ??
              (_normalizeMessageSender(sender) == 'ASSISTANT'
                 ? StatutoryTakeawayParser.parse(content, citations: citations)
                  : const <StatutoryTakeaway>[]),
        ),
        groundingChips = List<GroundingCitationChip>.unmodifiable(
          groundingChips ??
              (_normalizeMessageSender(sender) == 'ASSISTANT'
                  ? GroundingCitationExtractor.extract(
                      content: content,
                      citations: citations,
                      takeaways: takeaways ?? const <StatutoryTakeaway>[],
                    )
                  : const <GroundingCitationChip>[]),
        );

  /// Returns a copy of this message record with selected fields replaced.
  PromptMessageRecord copyWith({
    String? id,
    String? userId,
    String? chatId,
    String? sender,
    String? content,
    PromptInputModality? modality,
    DetectedInputScript? detectedScript,
    List<String>? citations,
    List<StatutoryTakeaway>? takeaways,
    List<StatuteCitationDetail>? citationDetails,
    List<GroundingCitationChip>? groundingChips,
    bool? hasCanvasDoc,
    String? canvasDocId,
    bool? flagged,
    String? feedback,
    bool clearFeedback = false,
    bool? isStreaming,
    DateTime? createdAt,
  }) {
    final nextSender = _normalizeMessageSender(sender ?? this.sender);
    final nextContent = content ?? this.content;
    final nextCitations = citations ?? this.citations;
    final nextTakeaways =
        takeaways ??
        ((content != null || citations != null)
            ? (nextSender == 'ASSISTANT'
                ? StatutoryTakeawayParser.parse(
                    nextContent,
                    citations: nextCitations,
                  )
                : const <StatutoryTakeaway>[])
            : this.takeaways);
    final List<GroundingCitationChip> nextGroundingChips;
    if (groundingChips != null) {
      nextGroundingChips = groundingChips;
    } else if (content != null || citations != null || takeaways != null) {
      if (nextSender == 'ASSISTANT') {
        final extracted = GroundingCitationExtractor.extract(
          content: nextContent,
          citations: nextCitations,
          takeaways: nextTakeaways,
        );
        nextGroundingChips = _enrichWithExistingChips(
          extracted,
          this.groundingChips,
          retainExtrasWhenCitationsUnchanged: citations == null,
        );
      } else {
        nextGroundingChips = const <GroundingCitationChip>[];
      }
    } else {
      nextGroundingChips = this.groundingChips;
    }
    return PromptMessageRecord(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      chatId: chatId ?? this.chatId,
      sender: nextSender,
      content: nextContent,
      modality: modality ?? this.modality,
      detectedScript: detectedScript ?? this.detectedScript,
      citations: nextCitations,
      takeaways: nextTakeaways,
      citationDetails: citationDetails ?? this.citationDetails,
      groundingChips: nextGroundingChips,
      hasCanvasDoc: hasCanvasDoc ?? this.hasCanvasDoc,
      canvasDocId: canvasDocId ?? this.canvasDocId,
      flagged: flagged ?? this.flagged,
      feedback: clearFeedback ? null : (feedback ?? this.feedback),
      isStreaming: isStreaming ?? this.isStreaming,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  /// Serializes this message for local JSON persistence (preserving [takeaways]
  /// and [groundingChips]).
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      if (feedback != null) 'feedback': feedback,
      ...toFirestoreMap(),
      if (takeaways.isNotEmpty)
        'takeaways': takeaways.map((item) => item.toJson()).toList(),
      if (citationDetails.isNotEmpty)
        'citationDetails': citationDetails
            .map((item) => item.toJson())
            .toList(),
      if (groundingChips.isNotEmpty)
        'groundingChips':
            groundingChips.map((chip) => chip.toJson()).toList(),
    };
  }

  /// Serializes this message matching the `ChatMessage` schema in
  /// `firebase-blueprint.json` plus `US-17` modality and script metadata.
  Map<String, dynamic> toFirestoreMap() {
    return <String, dynamic>{
      'userId': userId,
      'chatId': chatId,
      'sender': sender,
      'content': content,
      'modality': modality.wireValue,
      'detectedScript': detectedScript.name,
      'citations': List<String>.from(citations),
      'hasCanvasDoc': hasCanvasDoc,
      'canvasDocId': canvasDocId,
      'flagged': flagged,
      'createdAt': createdAt.toUtc().toIso8601String(),
    };
  }

  /// Reconstructs a [PromptMessageRecord] from JSON or Firestore data,
  /// restoring [takeaways] and [groundingChips] or hydrating them from
  /// [content] and [citations] when absent.
  factory PromptMessageRecord.fromJson(
    Map<String, dynamic> json, {
    String? id,
  }) {
    final content = json['content'] as String? ?? '';
    final normalizedSender = _normalizeMessageSender(json['sender'] as String?);
    final citations = _parseCitations(json['citations']);
    final explicitTakeaways = StatutoryTakeawayParser.fromJsonList(
      json['takeaways'],
      citations: citations,
    );
    final resolvedTakeaways = explicitTakeaways.isNotEmpty
        ? explicitTakeaways
        : (normalizedSender == 'ASSISTANT'
            ? StatutoryTakeawayParser.parse(content, citations: citations)
            : const <StatutoryTakeaway>[]);
    final explicitChips = _parseGroundingChipList(
      json['groundingChips'] ??
          json['grounding_chips'] ??
          json['citation_chips'],
    );
    final resolvedChips = explicitChips.isNotEmpty
        ? explicitChips
        : (normalizedSender == 'ASSISTANT'
            ? GroundingCitationExtractor.extract(
                content: content,
                citations: citations,
                takeaways: resolvedTakeaways,
              )
            : const <GroundingCitationChip>[]);
    final scriptRaw = (json['detectedScript'] as String? ?? '').trim();
    final detectedScript = DetectedInputScript.values.firstWhere(
      (value) => value.name == scriptRaw,
      orElse: () => PromptScriptDetector.detect(content),
    );
    return PromptMessageRecord(
      id: id ?? (json['id'] as String? ?? ''),
      userId: json['userId'] as String? ?? '',
      chatId: json['chatId'] as String? ?? '',
      sender: normalizedSender,
      content: content,
      modality: PromptInputModality.fromWireValue(json['modality'] as String?),
      detectedScript: detectedScript,
      citations: citations,
      takeaways: resolvedTakeaways,
      citationDetails: parseStatuteCitationDetails(json['citationDetails']),
      groundingChips: resolvedChips,
      hasCanvasDoc: json['hasCanvasDoc'] as bool? ?? false,
      canvasDocId: json['canvasDocId'] as String? ?? '',
      flagged: json['flagged'] as bool? ?? false,
      feedback: json['feedback'] as String?,
      createdAt: _parseTimestamp(json['createdAt']),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PromptMessageRecord &&
        other.id == id &&
        other.userId == userId &&
        other.chatId == chatId &&
        other.sender == sender &&
        other.content == content &&
        other.modality == modality &&
        other.detectedScript == detectedScript &&
        listEquals(other.citations, citations) &&
        listEquals(other.citationDetails, citationDetails) &&
        listEquals(other.takeaways, takeaways) &&
        listEquals(other.groundingChips, groundingChips) &&
        other.hasCanvasDoc == hasCanvasDoc &&
        other.canvasDocId == canvasDocId &&
        other.flagged == flagged &&
        other.createdAt.toUtc() == createdAt.toUtc();
  }

  @override
  int get hashCode => Object.hash(
        id,
        userId,
        chatId,
        sender,
        content,
        modality,
        detectedScript,
        Object.hashAll(citations),
    Object.hashAll(citationDetails),
        Object.hashAll(takeaways),
        Object.hashAll(groundingChips),
        hasCanvasDoc,
        canvasDocId,
        flagged,
        createdAt.toUtc(),
      );
}

/// Structured assistant response returned by FastAPI `/api/v1/chat` or the
/// offline Nepal Law fallback engine (`US-17`, `US-25`).
@immutable
class PromptRagReply {
  /// Grounded legal answer text.
  final String answer;

  /// Resolved response language (`'EN'` or `'NP'`).
  final String language;

  /// Statutory citations returned alongside [answer].
  final List<String> citations;

  /// Structured citation details (verbatim text + linked NKP precedent
  /// notes, `US-32`) parsed from the same backend `citations` payload.
  final List<StatuteCitationDetail> citationDetails;

  /// Numbered statutory takeaways parsed from backend JSON or [answer].
  final List<StatutoryTakeaway> takeaways;

  /// Extracted or backend-hydrated grounding citation chips (`US-29`).
  final List<GroundingCitationChip> groundingChips;

  /// Backend LLM provider identifier (e.g. `gemini`, `kilo`, `wakil-local-fallback`).
  final String provider;

  /// Model identifier used to generate [answer].
  final String model;

  /// Whether hybrid Qdrant + BM25 RAG retrieval ran.
  final bool usedRag;

  /// Whether live web search supplemented RAG retrieval.
  final bool usedWebSearch;

  /// Whether this reply came from local statutory fallback rather than HTTP.
  final bool isFallback;

  /// End-to-end latency in milliseconds if reported.
  final double? latencyMs;

  /// Creates a [PromptRagReply].
  PromptRagReply({
    required this.answer,
    String language = 'EN',
    List<String> citations = const <String>[],
    List<StatutoryTakeaway>? takeaways,
    List<StatuteCitationDetail> citationDetails =
        const <StatuteCitationDetail>[],
    List<GroundingCitationChip>? groundingChips,
    this.provider = 'wakil-local-fallback',
    this.model = 'nepal-statutes-v1',
    this.usedRag = false,
    this.usedWebSearch = false,
    this.isFallback = false,
    this.latencyMs,
  })  : language = _normalizeBlueprintLanguage(language),
        citations = List<String>.unmodifiable(citations),
       citationDetails = List<StatuteCitationDetail>.unmodifiable(
         citationDetails,
       ),
        takeaways = List<StatutoryTakeaway>.unmodifiable(
          takeaways ??
              StatutoryTakeawayParser.parse(
                answer,
                citations: citations,
              ),
        ),
        groundingChips = List<GroundingCitationChip>.unmodifiable(
          groundingChips ??
              GroundingCitationExtractor.extract(
                content: answer,
                citations: citations,
                takeaways: takeaways ?? const <StatutoryTakeaway>[],
                language: _normalizeBlueprintLanguage(language),
              ),
        );

  /// Parses a FastAPI `ChatResponse` JSON payload into a [PromptRagReply],
  /// reading `decoded['takeaways']`, `decoded['citation_chips']`,
  /// `decoded['groundingChips']`, and `decoded['chunks']` metadata.
  factory PromptRagReply.fromChatResponseJson(Map<String, dynamic> json) {
    final answer = json['answer'] as String? ?? '';
    final language = _normalizeBlueprintLanguage(json['language'] as String? ?? 'EN');
    final citations = _parseCitations(json['citations']);
    final explicitTakeaways = StatutoryTakeawayParser.fromJsonList(
      json['takeaways'],
      citations: citations,
    );
    final resolvedTakeaways = explicitTakeaways.isNotEmpty
        ? explicitTakeaways
        : StatutoryTakeawayParser.parse(answer, citations: citations);

    final chipCandidates = _parseResponseGroundingChips(json);
    final resolvedChips = GroundingCitationExtractor.extract(
      content: answer,
      citations: citations,
      takeaways: resolvedTakeaways,
      explicitChips: chipCandidates.isEmpty ? null : chipCandidates,
      language: language,
    );

    return PromptRagReply(
      answer: answer,
      language: language,
      citations: citations,
      takeaways: resolvedTakeaways,
      citationDetails: parseStatuteCitationDetails(json['citations']),
      groundingChips: resolvedChips,
      provider: json['provider'] as String? ?? 'fastapi-rag',
      model: json['model'] as String? ?? '',
      usedRag: json['used_rag'] as bool? ?? false,
      usedWebSearch: json['used_web_search'] as bool? ?? false,
      isFallback: false,
      latencyMs: (json['latency_ms'] as num?)?.toDouble(),
    );
  }

  /// Returns a copy of this reply with selected fields replaced.
  PromptRagReply copyWith({
    String? answer,
    String? language,
    List<String>? citations,
    List<StatutoryTakeaway>? takeaways,
    List<StatuteCitationDetail>? citationDetails,
    List<GroundingCitationChip>? groundingChips,
    String? provider,
    String? model,
    bool? usedRag,
    bool? usedWebSearch,
    bool? isFallback,
    double? latencyMs,
  }) {
    final nextAnswer = answer ?? this.answer;
    final nextLanguage = _normalizeBlueprintLanguage(language ?? this.language);
    final nextCitations = citations ?? this.citations;
    final nextTakeaways =
        takeaways ??
        ((answer != null || citations != null)
            ? StatutoryTakeawayParser.parse(
                nextAnswer,
                citations: nextCitations,
              )
            : this.takeaways);
    final List<GroundingCitationChip> nextChips;
    if (groundingChips != null) {
      nextChips = groundingChips;
    } else if (answer != null || citations != null || takeaways != null) {
      final extracted = GroundingCitationExtractor.extract(
        content: nextAnswer,
        citations: nextCitations,
        takeaways: nextTakeaways,
        language: nextLanguage,
      );
      nextChips = _enrichWithExistingChips(
        extracted,
        this.groundingChips,
        retainExtrasWhenCitationsUnchanged: citations == null,
      );
    } else {
      nextChips = this.groundingChips;
    }
    return PromptRagReply(
      answer: nextAnswer,
      language: nextLanguage,
      citations: nextCitations,
      takeaways: nextTakeaways,
      citationDetails: citationDetails ?? this.citationDetails,
      groundingChips: nextChips,
      provider: provider ?? this.provider,
      model: model ?? this.model,
      usedRag: usedRag ?? this.usedRag,
      usedWebSearch: usedWebSearch ?? this.usedWebSearch,
      isFallback: isFallback ?? this.isFallback,
      latencyMs: latencyMs ?? this.latencyMs,
    );
  }
}

List<GroundingCitationChip> _parseGroundingChipList(Object? raw) {
  if (raw is! List || raw.isEmpty) {
    return const <GroundingCitationChip>[];
  }
  final parsed = <GroundingCitationChip>[];
  for (final item in raw) {
    if (item is Map<String, dynamic>) {
      final chip = GroundingCitationChip.fromJson(item);
      if (chip.label.isNotEmpty || (chip.url != null && chip.url!.isNotEmpty)) {
        parsed.add(chip);
      }
    } else if (item is Map) {
      final chip = GroundingCitationChip.fromJson(
        Map<String, dynamic>.from(item),
      );
      if (chip.label.isNotEmpty || (chip.url != null && chip.url!.isNotEmpty)) {
        parsed.add(chip);
      }
    }
  }
  return parsed;
}

List<GroundingCitationChip> _parseResponseGroundingChips(
  Map<String, dynamic> json,
) {
  final primary = _parseGroundingChipList(
    json['citation_chips'] ??
        json['groundingChips'] ??
        json['grounding_chips'],
  );
  final chunkChips = _parseGroundingChipList(json['chunks']);
  final citationMaps = <GroundingCitationChip>[];
  final rawCitations = json['citations'];
  if (rawCitations is List) {
    for (final entry in rawCitations) {
      if (entry is Map<String, dynamic>) {
        final chip = GroundingCitationChip.fromJson(entry);
        if (chip.label.isNotEmpty ||
            (chip.url != null && chip.url!.isNotEmpty)) {
          citationMaps.add(chip);
        }
      } else if (entry is Map) {
        final chip = GroundingCitationChip.fromJson(
          Map<String, dynamic>.from(entry),
        );
        if (chip.label.isNotEmpty ||
            (chip.url != null && chip.url!.isNotEmpty)) {
          citationMaps.add(chip);
        }
      }
    }
  }
  final webChips = _parseGroundingChipList(json['web_results']);

  if (primary.isEmpty) {
    return <GroundingCitationChip>[
      ...citationMaps,
      ...chunkChips,
      ...webChips,
    ];
  }

  final chunkByChunkId = <String, GroundingCitationChip>{};
  for (final c in <GroundingCitationChip>[...chunkChips, ...citationMaps]) {
    if (c.chunkId != null && c.chunkId!.isNotEmpty) {
      chunkByChunkId[c.chunkId!] = c;
    }
  }

  final enrichedPrimary = primary.map((chip) {
    final matchingChunk =
        (chip.chunkId != null && chunkByChunkId.containsKey(chip.chunkId))
            ? chunkByChunkId[chip.chunkId!]
            : null;
    if (matchingChunk == null) {
      return chip;
    }
    final mergedSources = <String>[
      ...chip.retrievalSources,
      for (final s in matchingChunk.retrievalSources)
        if (!chip.retrievalSources.contains(s)) s,
    ];
    return chip.copyWith(
      actName: (chip.actName != null && chip.actName!.isNotEmpty)
          ? chip.actName
          : matchingChunk.actName,
      sectionNum: (chip.sectionNum != null && chip.sectionNum!.isNotEmpty)
          ? chip.sectionNum
          : matchingChunk.sectionNum,
      decisionNumber:
          (chip.decisionNumber != null && chip.decisionNumber!.isNotEmpty)
              ? chip.decisionNumber
              : matchingChunk.decisionNumber,
      docId: (chip.docId != null && chip.docId!.isNotEmpty)
          ? chip.docId
          : matchingChunk.docId,
      snippet: (chip.snippet != null && chip.snippet!.isNotEmpty)
          ? chip.snippet
          : matchingChunk.snippet,
      retrievalSources: mergedSources,
      score: chip.score ?? matchingChunk.score,
      url: (chip.url != null && chip.url!.isNotEmpty)
          ? chip.url
          : matchingChunk.url,
    );
  }).toList();

  return <GroundingCitationChip>[
    ...enrichedPrimary,
    ...chunkChips,
    ...citationMaps,
    ...webChips,
  ];
}

List<GroundingCitationChip> _enrichWithExistingChips(
  List<GroundingCitationChip> extracted,
  List<GroundingCitationChip> existing, {
  required bool retainExtrasWhenCitationsUnchanged,
}) {
  if (existing.isEmpty) {
    return extracted;
  }
  final byKey = <String, GroundingCitationChip>{};
  final byUrl = <String, GroundingCitationChip>{};
  for (final chip in existing) {
    final key = GroundingCitationExtractor.normalizeKey(chip.label);
    if (key.isNotEmpty) {
      byKey[key] = chip;
    }
    if (chip.url != null && chip.url!.isNotEmpty) {
      byUrl[chip.url!.trim().toLowerCase()] = chip;
    }
  }

  final merged = <GroundingCitationChip>[];
  final seenKeys = <String>{};
  for (final chip in extracted) {
    final key = GroundingCitationExtractor.normalizeKey(chip.label);
    final urlKey = chip.url?.trim().toLowerCase();
    final match = byKey[key] ?? (urlKey != null ? byUrl[urlKey] : null);
    if (match != null) {
      final mergedSources = <String>[
        ...match.retrievalSources,
        for (final s in chip.retrievalSources)
          if (!match.retrievalSources.contains(s)) s,
      ];
      merged.add(
        match.copyWith(
          label: chip.label.isNotEmpty ? chip.label : match.label,
          actName: (match.actName != null && match.actName!.isNotEmpty)
              ? match.actName
              : chip.actName,
          sectionNum:
              (match.sectionNum != null && match.sectionNum!.isNotEmpty)
                  ? match.sectionNum
                  : chip.sectionNum,
          decisionNumber: (match.decisionNumber != null &&
                  match.decisionNumber!.isNotEmpty)
              ? match.decisionNumber
              : chip.decisionNumber,
          retrievalSources: mergedSources,
        ),
      );
    } else {
      merged.add(chip);
    }
    if (key.isNotEmpty) {
      seenKeys.add(key);
    }
  }

  if (retainExtrasWhenCitationsUnchanged) {
    for (final chip in existing) {
      final key = GroundingCitationExtractor.normalizeKey(chip.label);
      if (key.isNotEmpty &&
          !seenKeys.contains(key) &&
          merged.length < GroundingCitationExtractor.defaultMaxChips) {
        merged.add(chip);
        seenKeys.add(key);
      }
    }
  }
  return merged;
}

/// Numbered statutory takeaway item (`01`, `02`, `03`) rendered inside a
/// Legal Assessment card (`US-25`).
@immutable
class LegalTakeaway {
  /// Two-digit display index (e.g. `'01'`, `'02'`, `'03'`).
  final String number;

  /// Concise statutory rule heading.
  final String title;

  /// Actionable rule detail or statutory mandate.
  final String detail;

  /// Creates a [LegalTakeaway].
  const LegalTakeaway({
    required this.number,
    required this.title,
    required this.detail,
  });
}

/// Structured sections parsed from an assistant legal response for rendering
/// the Sprint 4 Legal Assessment dossier card (`US-24`, `US-25`).
@immutable
class LegalAssessmentSections {
  /// Primary legal analysis prose (English or Nepali depending on query).
  final String englishAnalysis;

  /// Bilingual Nepali legal summary (*नेपाली कानुनी सार*).
  final String nepaliSummary;

  /// Numbered statutory takeaways (`01`, `02`, `03`).
  final List<LegalTakeaway> takeaways;

  /// Optional informational boundary note.
  final String? note;

  /// Creates a [LegalAssessmentSections].
  const LegalAssessmentSections({
    required this.englishAnalysis,
    required this.nepaliSummary,
    this.takeaways = const <LegalTakeaway>[],
    this.note,
  });

  static final RegExp _numberedItemPattern = RegExp(
    r'^\s*(?:0?(\d{1,2})|[१२३४५६७८९०]{1,2})[\.\)]\s+(.+)$',
  );
  static final RegExp _boldSplitPattern = RegExp(
    r'^\*\*(.+?)\*\*\s*[:\-–—]?\s*(.*)$',
  );

  /// Parses [content] into [LegalAssessmentSections], extracting numbered
  /// statutory takeaways and an explicit or synthesized *नेपाली कानुनी सार* box.
  factory LegalAssessmentSections.parse(
    String content, {
    List<String> citations = const <String>[],
  }) {
    final trimmed = content.trim();
    if (trimmed.isEmpty) {
      return const LegalAssessmentSections(
        englishAnalysis: '',
        nepaliSummary: '',
      );
    }

    final lines = trimmed.split('\n');
    final analysisLines = <String>[];
    final nepaliSummaryLines = <String>[];
    final takeaways = <LegalTakeaway>[];
    String? noteLine;

    bool inNepaliSummarySection = false;

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) {
        if (!inNepaliSummarySection && analysisLines.isNotEmpty) {
          analysisLines.add('');
        }
        continue;
      }

      final lower = line.toLowerCase();
      if (line.contains('नेपाली कानुनी सार')) {
        inNepaliSummarySection = true;
        final colonIdx = line.indexOf(':');
        if (colonIdx != -1 && colonIdx + 1 < line.length) {
          final after = line.substring(colonIdx + 1).trim();
          if (after.isNotEmpty) {
            nepaliSummaryLines.add(after);
          }
        }
        continue;
      }

      if (lower.startsWith('note:') ||
          line.startsWith('नोट:') ||
          lower.startsWith('disclaimer:')) {
        inNepaliSummarySection = false;
        noteLine = line;
        continue;
      }

      if (inNepaliSummarySection) {
        nepaliSummaryLines.add(line);
        continue;
      }

      final numMatch = _numberedItemPattern.firstMatch(line);
      if (numMatch != null) {
        final rawDigits = numMatch.group(1);
        final numIndex = rawDigits != null
            ? int.tryParse(rawDigits) ?? (takeaways.length + 1)
            : (takeaways.length + 1);
        final body = (numMatch.group(2) ?? '').trim();
        final boldMatch = _boldSplitPattern.firstMatch(body);
        String title;
        String detail;
        if (boldMatch != null) {
          title = (boldMatch.group(1) ?? '').trim();
          detail = (boldMatch.group(2) ?? '').trim();
          if (detail.isEmpty) {
            detail = title;
          }
        } else {
          final colonIdx = body.indexOf(':');
          if (colonIdx > 0 && colonIdx < 48) {
            title = body.substring(0, colonIdx).trim();
            detail = body.substring(colonIdx + 1).trim();
          } else {
            title = 'Statutory Mandate';
            detail = body;
          }
        }
        takeaways.add(
          LegalTakeaway(
            number: numIndex.toString().padLeft(2, '0'),
            title: title,
            detail: detail,
          ),
        );
        continue;
      }

      analysisLines.add(line);
    }

    final cleanedAnalysis = analysisLines.join('\n').trim();
    final explicitNepaliSummary = nepaliSummaryLines.join('\n').trim();
    final resolvedNepaliSummary = explicitNepaliSummary.isNotEmpty
        ? explicitNepaliSummary
        : _buildDefaultNepaliSummary(trimmed, citations: citations);

    return LegalAssessmentSections(
      englishAnalysis: cleanedAnalysis.isNotEmpty ? cleanedAnalysis : trimmed,
      nepaliSummary: resolvedNepaliSummary,
      takeaways: List<LegalTakeaway>.unmodifiable(takeaways),
      note: noteLine,
    );
  }

  static String _buildDefaultNepaliSummary(
    String content, {
    List<String> citations = const <String>[],
  }) {
    final lower = content.toLowerCase();
    if (lower.contains('tenancy') ||
        lower.contains('landlord') ||
        lower.contains('rent') ||
        lower.contains('gharbeti') ||
        lower.contains('386') ||
        lower.contains('391') ||
        lower.contains('394') ||
        content.contains('घरबहाल')) {
      return 'मुलुकी देवानी संहिता, २०७४ (दफा ३८६–३९४) अनुसार घरबहाल खाली गराउन कम्तीमा ३५ दिनको पूर्व लिखित सूचना दिनुपर्छ र सम्झौता अनुसार धरौटी फिर्ता गर्नुपर्छ।';
    }
    if (lower.contains('inheritance') ||
        lower.contains('partition') ||
        lower.contains('ansha') ||
        lower.contains('205') ||
        content.contains('अंश')) {
      return 'मुलुकी देवानी संहिता, २०७४ (दफा २०५–२३९) अनुसार पैतृक सम्पत्तिमा छोरा, छोरी तथा पति/पत्नी सबै अंशियारको समान हक लाग्दछ।';
    }
    if (lower.contains('company') ||
        lower.contains('registration') ||
        lower.contains('ocr') ||
        content.contains('कम्पनी')) {
      return 'कम्पनी ऐन, २०६३ अनुसार प्राइभेट कम्पनी दर्ताका लागि कम्पनी रजिस्ट्रारको कार्यालय (OCR) मा प्रबन्धपत्र र नियमावली सहित निवेदन पेश गर्नुपर्छ।';
    }
    if (lower.contains('constitution') ||
        lower.contains('privacy') ||
        lower.contains('fundamental') ||
        content.contains('संविधान')) {
      return 'नेपालको संविधान, २०७२ ले मौलिक हक (समानता, न्याय र गोपनीयता) को संरक्षण तथा हनन भएमा संवैधानिक उपचारको हक सुनिश्चित गरेको छ।';
    }
    if (citations.isNotEmpty) {
      return 'उल्लेखित नेपाली कानुनी सन्दर्भ (${citations.take(2).join(', ')}) अनुसार सम्बन्धित दफा र कार्यविधि पालना गर्नु आवश्यक हुन्छ।';
    }
    return 'नेपालको प्रचलित संविधान तथा संहिताहरूका आधारमा प्रस्तुत गरिएको संक्षिप्त कानुनी विश्लेषण।';
  }
}
