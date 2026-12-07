import 'package:flutter/foundation.dart';

import 'statutory_takeaway.dart';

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
  };

  static const Set<String> _generalNepglishTokens = <String>{
    'ho',
    'ra',
    'le',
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
      final label = (item['citation_label'] ??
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
      final sec =
          (item['section_num'] ?? item['sectionNum'] ?? '').toString().trim();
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
    return <String, dynamic>{
      'id': id,
      ...toFirestoreMap(),
    };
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

  /// Numbered statutory takeaways parsed from or attached to this message
  /// (`US-25`).
  final List<StatutoryTakeaway> takeaways;

  /// Whether this message links to a drafted legal canvas document.
  final bool hasCanvasDoc;

  /// ID of the linked `LegalDocument` if [hasCanvasDoc] is `true`, else `''`.
  final String canvasDocId;

  /// Whether this assistant response was flagged for legal audit.
  final bool flagged;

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
    this.hasCanvasDoc = false,
    this.canvasDocId = '',
    this.flagged = false,
  })  : sender = _normalizeMessageSender(sender),
        citations = List<String>.unmodifiable(citations),
        takeaways = List<StatutoryTakeaway>.unmodifiable(
          takeaways ??
              (_normalizeMessageSender(sender) == 'ASSISTANT'
                  ? StatutoryTakeawayParser.parse(
                      content,
                      citations: citations,
                    )
                  : const <StatutoryTakeaway>[]),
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
    bool? hasCanvasDoc,
    String? canvasDocId,
    bool? flagged,
    DateTime? createdAt,
  }) {
    final nextSender = _normalizeMessageSender(sender ?? this.sender);
    final nextContent = content ?? this.content;
    final nextCitations = citations ?? this.citations;
    final nextTakeaways = takeaways ??
        ((content != null || citations != null)
            ? (nextSender == 'ASSISTANT'
                ? StatutoryTakeawayParser.parse(
                    nextContent,
                    citations: nextCitations,
                  )
                : const <StatutoryTakeaway>[])
            : this.takeaways);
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
      hasCanvasDoc: hasCanvasDoc ?? this.hasCanvasDoc,
      canvasDocId: canvasDocId ?? this.canvasDocId,
      flagged: flagged ?? this.flagged,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  /// Serializes this message for local JSON persistence (preserving [takeaways]).
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      ...toFirestoreMap(),
      if (takeaways.isNotEmpty)
        'takeaways': takeaways.map((item) => item.toJson()).toList(),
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
  /// restoring [takeaways] or parsing them from [content] when absent.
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
      hasCanvasDoc: json['hasCanvasDoc'] as bool? ?? false,
      canvasDocId: json['canvasDocId'] as String? ?? '',
      flagged: json['flagged'] as bool? ?? false,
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
        listEquals(other.takeaways, takeaways) &&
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
        Object.hashAll(takeaways),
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

  /// Numbered statutory takeaways parsed from backend JSON or [answer].
  final List<StatutoryTakeaway> takeaways;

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
    this.provider = 'wakil-local-fallback',
    this.model = 'nepal-statutes-v1',
    this.usedRag = false,
    this.usedWebSearch = false,
    this.isFallback = false,
    this.latencyMs,
  })  : language = _normalizeBlueprintLanguage(language),
        citations = List<String>.unmodifiable(citations),
        takeaways = List<StatutoryTakeaway>.unmodifiable(
          takeaways ??
              StatutoryTakeawayParser.parse(
                answer,
                citations: citations,
              ),
        );

  /// Parses a FastAPI `ChatResponse` JSON payload into a [PromptRagReply],
  /// reading `decoded['takeaways']` with fallback to
  /// `StatutoryTakeawayParser.parse(answer, citations: citations)`.
  factory PromptRagReply.fromChatResponseJson(Map<String, dynamic> json) {
    final answer = json['answer'] as String? ?? '';
    final citations = _parseCitations(json['citations']);
    final explicitTakeaways = StatutoryTakeawayParser.fromJsonList(
      json['takeaways'],
      citations: citations,
    );
    final resolvedTakeaways = explicitTakeaways.isNotEmpty
        ? explicitTakeaways
        : StatutoryTakeawayParser.parse(answer, citations: citations);
    return PromptRagReply(
      answer: answer,
      language: json['language'] as String? ?? 'EN',
      citations: citations,
      takeaways: resolvedTakeaways,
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
    String? provider,
    String? model,
    bool? usedRag,
    bool? usedWebSearch,
    bool? isFallback,
    double? latencyMs,
  }) {
    final nextAnswer = answer ?? this.answer;
    final nextCitations = citations ?? this.citations;
    final nextTakeaways = takeaways ??
        ((answer != null || citations != null)
            ? StatutoryTakeawayParser.parse(
                nextAnswer,
                citations: nextCitations,
              )
            : this.takeaways);
    return PromptRagReply(
      answer: nextAnswer,
      language: language ?? this.language,
      citations: nextCitations,
      takeaways: nextTakeaways,
      provider: provider ?? this.provider,
      model: model ?? this.model,
      usedRag: usedRag ?? this.usedRag,
      usedWebSearch: usedWebSearch ?? this.usedWebSearch,
      isFallback: isFallback ?? this.isFallback,
      latencyMs: latencyMs ?? this.latencyMs,
    );
  }
}
