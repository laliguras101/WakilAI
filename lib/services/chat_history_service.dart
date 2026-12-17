import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/grounding_citation.dart';
import '../models/statute_citation.dart';
import '../models/statutory_takeaway.dart';
import 'firebase_bootstrap.dart';
import 'prompt_database_service.dart';
import 'session_service.dart';

/// Optional responder callback for generating assistant replies in tests or
/// custom pipelines without hitting an external HTTP endpoint.
typedef ChatQueryResponder =
    Future<({String answer, List<String> citations, String language})>
    Function({
      required String query,
      required List<ChatMessage> history,
      required String language,
    });

/// Factory creating [HttpClient] instances for FastAPI backend calls.
typedef HttpClientFactory = HttpClient Function();

/// Immutable chat thread metadata matching Firestore `ChatSession` blueprint.
@immutable
class ChatThread {
  final String id;
  final String userId;
  final String title;
  final String lastMessage;
  final bool pinned;
  final String language;
  final DateTime createdAt;
  final DateTime updatedAt;

  const ChatThread({
    required this.id,
    required this.userId,
    required this.title,
    required this.lastMessage,
    required this.pinned,
    required this.language,
    required this.createdAt,
    required this.updatedAt,
  });

  ChatThread copyWith({
    String? id,
    String? userId,
    String? title,
    String? lastMessage,
    bool? pinned,
    String? language,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return ChatThread(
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

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'userId': userId,
      'title': title,
      'lastMessage': lastMessage,
      'pinned': pinned,
      'language': ChatHistoryService.normalizeLanguageCode(language),
      'createdAt': createdAt.toUtc().toIso8601String(),
      'updatedAt': updatedAt.toUtc().toIso8601String(),
    };
  }

  /// Exact 7-field Firestore create payload (NO `id` key) compliant with
  /// `firestore.rules` `isValidChatSession`.
  Map<String, dynamic> toFirestoreCreate({bool useServerTimestamp = true}) {
    return <String, dynamic>{
      'userId': ChatHistoryService.sanitizeId(userId),
      'title': ChatHistoryService.clampTitle(title),
      'lastMessage': ChatHistoryService.clampLastMessage(lastMessage),
      'pinned': pinned,
      'language': ChatHistoryService.normalizeLanguageCode(language),
      'createdAt': useServerTimestamp
          ? FieldValue.serverTimestamp()
          : Timestamp.fromDate(createdAt.toUtc()),
      'updatedAt': useServerTimestamp
          ? FieldValue.serverTimestamp()
          : Timestamp.fromDate(updatedAt.toUtc()),
    };
  }

  /// Partial Firestore update payload containing only `firestore.rules`
  /// allowed mutable `ChatSession` keys.
  Map<String, dynamic> toFirestoreUpdate({
    String? title,
    String? lastMessage,
    bool? pinned,
    String? language,
    bool useServerTimestamp = true,
  }) {
    final update = <String, dynamic>{
      'updatedAt': useServerTimestamp
          ? FieldValue.serverTimestamp()
          : Timestamp.fromDate(updatedAt.toUtc()),
    };
    if (title != null) {
      update['title'] = ChatHistoryService.clampTitle(title);
    }
    if (lastMessage != null) {
      update['lastMessage'] = ChatHistoryService.clampLastMessage(lastMessage);
    }
    if (pinned != null) {
      update['pinned'] = pinned;
    }
    if (language != null) {
      update['language'] = ChatHistoryService.normalizeLanguageCode(language);
    }
    return update;
  }

  factory ChatThread.fromJson(Map<String, dynamic> json, {String? idOverride}) {
    final rawId = (idOverride ?? json['id'] as String? ?? '').trim();
    final safeId = ChatHistoryService.sanitizeId(
      rawId,
      fallback: 'chat_default',
    );
    final rawUid = (json['userId'] as String? ?? 'wakil_user').trim();
    return ChatThread(
      id: safeId,
      userId: ChatHistoryService.sanitizeId(rawUid),
      title: ChatHistoryService.clampTitle(json['title'] as String? ?? ''),
      lastMessage: ChatHistoryService.clampLastMessage(
        json['lastMessage'] as String? ?? '',
      ),
      pinned: json['pinned'] as bool? ?? false,
      language: ChatHistoryService.normalizeLanguageCode(
        json['language'] as String?,
      ),
      createdAt: ChatHistoryService.parseDateTime(json['createdAt']),
      updatedAt: ChatHistoryService.parseDateTime(json['updatedAt']),
    );
  }
}

/// Immutable chat message matching Firestore `ChatMessage` blueprint.
@immutable
class ChatMessage {
  final String id;
  final String userId;
  final String chatId;
  final String sender;
  final String content;
  final List<String> citations;

  /// Transient structured citation details (verbatim text + linked NKP
  /// precedent notes, `US-32`). Only persisted to the local cache via
  /// [toJson]; never part of the 9-field Firestore create payload.
  final List<StatuteCitationDetail> citationDetails;

  final bool hasCanvasDoc;
  final String canvasDocId;
  final bool flagged;
  final String? feedback;
  final bool isStreaming;
  final DateTime createdAt;

  /// Immutable list of numbered statutory takeaways parsed from [content] (or
  /// hydrated from backend/cache metadata).
  final List<StatutoryTakeaway> takeaways;

  /// Extracted or backend-hydrated inline grounding citation chips (`US-29`),
  /// cached locally and omitted from the 9-field Firestore `ChatMessage` payload.
  final List<GroundingCitationChip> groundingChips;

  ChatMessage({
    required this.id,
    required this.userId,
    required this.chatId,
    required this.sender,
    required this.content,
    required this.citations,
    required this.hasCanvasDoc,
    required this.canvasDocId,
    required this.flagged,
    this.feedback,
    this.isStreaming = false,
    required this.createdAt,
    List<StatutoryTakeaway>? takeaways,
    List<StatuteCitationDetail> citationDetails =
        const <StatuteCitationDetail>[],
    List<GroundingCitationChip>? groundingChips,
  }) : citationDetails = List<StatuteCitationDetail>.unmodifiable(
         citationDetails,
       ),
       takeaways = List<StatutoryTakeaway>.unmodifiable(
          takeaways ??
              (ChatHistoryService.normalizeSender(sender) == 'ASSISTANT'
                 ? StatutoryTakeawayParser.parse(content, citations: citations)
                  : const <StatutoryTakeaway>[]),
        ),
        groundingChips = List<GroundingCitationChip>.unmodifiable(
          groundingChips ??
              (ChatHistoryService.normalizeSender(sender) == 'ASSISTANT'
                  ? GroundingCitationExtractor.extract(
                      content: content,
                      citations: citations,
                      takeaways: takeaways ?? const <StatutoryTakeaway>[],
                    )
                  : const <GroundingCitationChip>[]),
        );

  ChatMessage copyWith({
    String? id,
    String? userId,
    String? chatId,
    String? sender,
    String? content,
    List<String>? citations,
    bool? hasCanvasDoc,
    String? canvasDocId,
    bool? flagged,
    String? feedback,
    bool clearFeedback = false,
    bool? isStreaming,
    DateTime? createdAt,
    List<StatutoryTakeaway>? takeaways,
    List<StatuteCitationDetail>? citationDetails,
    List<GroundingCitationChip>? groundingChips,
  }) {
    final nextSender = sender ?? this.sender;
    final nextContent = content ?? this.content;
    final nextCitations = citations ?? this.citations;
    final nextTakeaways =
        takeaways ??
        ((content != null || citations != null)
            ? (ChatHistoryService.normalizeSender(nextSender) == 'ASSISTANT'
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
      if (ChatHistoryService.normalizeSender(nextSender) == 'ASSISTANT') {
        final extracted = GroundingCitationExtractor.extract(
          content: nextContent,
          citations: nextCitations,
          takeaways: nextTakeaways,
        );
        nextGroundingChips = _mergeChatGroundingChips(
          extracted,
          this.groundingChips,
          retainExtras: citations == null,
        );
      } else {
        nextGroundingChips = const <GroundingCitationChip>[];
      }
    } else {
      nextGroundingChips = this.groundingChips;
    }
    return ChatMessage(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      chatId: chatId ?? this.chatId,
      sender: nextSender,
      content: nextContent,
      citations: nextCitations,
      hasCanvasDoc: hasCanvasDoc ?? this.hasCanvasDoc,
      canvasDocId: canvasDocId ?? this.canvasDocId,
      flagged: flagged ?? this.flagged,
      feedback: clearFeedback ? null : (feedback ?? this.feedback),
      isStreaming: isStreaming ?? this.isStreaming,
      createdAt: createdAt ?? this.createdAt,
      takeaways: nextTakeaways,
      citationDetails: citationDetails ?? this.citationDetails,
      groundingChips: nextGroundingChips,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'userId': userId,
      'chatId': chatId,
      'sender': ChatHistoryService.normalizeSender(sender),
      'content': content,
      'citations': citations,
      'hasCanvasDoc': hasCanvasDoc,
      'canvasDocId': canvasDocId,
      'flagged': flagged,
      if (feedback != null) 'feedback': feedback,
      'createdAt': createdAt.toUtc().toIso8601String(),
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

  /// Exact 9-field Firestore create payload (NO `id`, NO `updatedAt`, NO
  /// `language`) compliant with `firestore.rules` `isValidChatMessage`.
  Map<String, dynamic> toFirestoreCreate({bool useServerTimestamp = true}) {
    final safeHasCanvas = hasCanvasDoc;
    final safeCanvasId = safeHasCanvas
        ? ChatHistoryService.clampCanvasDocId(canvasDocId)
        : '';
    return <String, dynamic>{
      'userId': ChatHistoryService.sanitizeId(userId),
      'chatId': ChatHistoryService.sanitizeId(chatId, fallback: 'chat_default'),
      'sender': ChatHistoryService.normalizeSender(sender),
      'content': ChatHistoryService.clampContent(content),
      'citations': ChatHistoryService.clampCitations(citations),
      'hasCanvasDoc': safeHasCanvas,
      'canvasDocId': safeCanvasId,
      'flagged': flagged,
      'createdAt': useServerTimestamp
          ? FieldValue.serverTimestamp()
          : Timestamp.fromDate(createdAt.toUtc()),
    };
  }

  /// Partial Firestore update payload containing only `firestore.rules`
  /// allowed mutable `ChatMessage` keys.
  Map<String, dynamic> toFirestoreUpdate({
    bool? flagged,
    bool? hasCanvasDoc,
    String? canvasDocId,
    String? content,
  }) {
    final update = <String, dynamic>{};
    if (flagged != null) {
      update['flagged'] = flagged;
    }
    if (hasCanvasDoc != null) {
      update['hasCanvasDoc'] = hasCanvasDoc;
    }
    if (canvasDocId != null) {
      update['canvasDocId'] = ChatHistoryService.clampCanvasDocId(canvasDocId);
    }
    if (content != null) {
      update['content'] = ChatHistoryService.clampContent(content);
    }
    return update;
  }

  factory ChatMessage.fromJson(
    Map<String, dynamic> json, {
    String? idOverride,
    String? chatIdOverride,
  }) {
    final rawId = (idOverride ?? json['id'] as String? ?? '').trim();
    final safeId = ChatHistoryService.sanitizeId(
      rawId,
      fallback: 'msg_default',
    );
    final rawChatId =
        (chatIdOverride ?? json['chatId'] as String? ?? 'chat_default').trim();
    final rawCitations = json['citations'];
    final parsedCitations = rawCitations is List
        ? rawCitations.map((item) => item.toString()).toList()
        : const <String>[];
    final normalizedSender = ChatHistoryService.normalizeSender(
      json['sender'] as String?,
    );
    final safeContent = ChatHistoryService.clampContent(
      json['content'] as String? ?? '',
    );
    final safeCitations = ChatHistoryService.clampCitations(parsedCitations);
    final explicitTakeaways = StatutoryTakeawayParser.fromJsonList(
      json['takeaways'],
      citations: safeCitations,
    );
    final hydratedTakeaways = explicitTakeaways.isNotEmpty
        ? explicitTakeaways
        : (normalizedSender == 'ASSISTANT'
            ? StatutoryTakeawayParser.parse(
                safeContent,
                citations: safeCitations,
              )
            : const <StatutoryTakeaway>[]);
    final explicitChips = _parseChatChipList(
      json['groundingChips'] ??
          json['grounding_chips'] ??
          json['citation_chips'],
    );
    final hydratedChips = explicitChips.isNotEmpty
        ? explicitChips
        : (normalizedSender == 'ASSISTANT'
            ? GroundingCitationExtractor.extract(
                content: safeContent,
                citations: safeCitations,
                takeaways: hydratedTakeaways,
              )
            : const <GroundingCitationChip>[]);

    return ChatMessage(
      id: safeId,
      userId: ChatHistoryService.sanitizeId(
        json['userId'] as String? ?? 'wakil_user',
      ),
      chatId: ChatHistoryService.sanitizeId(
        rawChatId,
        fallback: 'chat_default',
      ),
      sender: normalizedSender,
      content: safeContent,
      citations: safeCitations,
      hasCanvasDoc: json['hasCanvasDoc'] as bool? ?? false,
      canvasDocId: ChatHistoryService.clampCanvasDocId(
        json['canvasDocId'] as String? ?? '',
      ),
      flagged: json['flagged'] as bool? ?? false,
      feedback: json['feedback'] as String?,
      createdAt: ChatHistoryService.parseDateTime(json['createdAt']),
      takeaways: hydratedTakeaways,
      citationDetails: parseStatuteCitationDetails(json['citationDetails']),
      groundingChips: hydratedChips,
    );
  }
}

List<GroundingCitationChip> _parseChatChipList(Object? raw) {
  if (raw is! List || raw.isEmpty) {
    return const <GroundingCitationChip>[];
  }
  final chips = <GroundingCitationChip>[];
  for (final item in raw) {
    if (item is Map<String, dynamic>) {
      final chip = GroundingCitationChip.fromJson(item);
      if (chip.label.isNotEmpty || (chip.url != null && chip.url!.isNotEmpty)) {
        chips.add(chip);
      }
    } else if (item is Map) {
      final chip = GroundingCitationChip.fromJson(
        Map<String, dynamic>.from(item),
      );
      if (chip.label.isNotEmpty || (chip.url != null && chip.url!.isNotEmpty)) {
        chips.add(chip);
      }
    }
  }
  return chips;
}

List<GroundingCitationChip> _mergeChatGroundingChips(
  List<GroundingCitationChip> extracted,
  List<GroundingCitationChip> existing, {
  required bool retainExtras,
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
    final prev = byKey[key] ?? (urlKey != null ? byUrl[urlKey] : null);
    if (prev != null) {
      final mergedSources = <String>[
        ...prev.retrievalSources,
        for (final s in chip.retrievalSources)
          if (!prev.retrievalSources.contains(s)) s,
      ];
      merged.add(
        prev.copyWith(
          label: chip.label.isNotEmpty ? chip.label : prev.label,
          actName: (prev.actName != null && prev.actName!.isNotEmpty)
              ? prev.actName
              : chip.actName,
          sectionNum: (prev.sectionNum != null && prev.sectionNum!.isNotEmpty)
              ? prev.sectionNum
              : chip.sectionNum,
          decisionNumber:
              (prev.decisionNumber != null && prev.decisionNumber!.isNotEmpty)
                  ? prev.decisionNumber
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
  if (retainExtras) {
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

/// Result returned by [ChatHistoryService.appendTurn] and
/// [ChatHistoryService.submitQuery].
@immutable
class ChatTurnResult {
  final ChatThread thread;
  final ChatMessage userMessage;
  final ChatMessage assistantMessage;

  const ChatTurnResult({
    required this.thread,
    required this.userMessage,
    required this.assistantMessage,
  });
}

class _UserChatCache {
  final List<ChatThread> threads;
  final Map<String, List<ChatMessage>> messagesByThread;

  _UserChatCache({required this.threads, required this.messagesByThread});
}

/// Manages Sprint 3 chat threads, messages, and language preferences (`US-16`,
/// `US-19`, `US-20`, `US-21`) with Cloud Firestore synchronization, encrypted
/// local fallback persistence, and optional FastAPI `/api/v1/chat` integration.
class ChatHistoryService {
  static const String _defaultSystemPrompt =
      'You are Wakil, an AI legal intelligence assistant grounded exclusively in the Constitution of Nepal and Muluki Codes.';
  static const String _defaultFoundationModel = 'gemini-2.5-flash';
  static const double _defaultTemperature = 0.2;
  static const int _defaultMaxOutputTokens = 2048;

  static final Random _random = Random.secure();

  final FirebaseFirestore? _firestoreOverride;
  final SecureKeyValueStore _localStore;
  final ChatQueryResponder? _queryResponder;
  final String? _backendBaseUrl;
  final HttpClientFactory? _httpClientFactory;
  final bool _forceLocalFallback;
  final Duration _operationTimeout;

  final Map<String, _UserChatCache> _memoryCache = <String, _UserChatCache>{};
  final Map<String, String> _languageCache = <String, String>{};

  ChatHistoryService({
    this._firestoreOverride,
    SecureKeyValueStore? localStore,
    this._queryResponder,
    this._backendBaseUrl,
    this._httpClientFactory,
    this._forceLocalFallback = false,
    this._operationTimeout = const Duration(seconds: 3),
  }) : _localStore = localStore ?? ResilientSecureStorage();

  /// Pure local/in-memory fallback constructor for tests and offline execution.
  factory ChatHistoryService.localFallback({
    SecureKeyValueStore? localStore,
    ChatQueryResponder? queryResponder,
    String? backendBaseUrl,
    Duration operationTimeout = const Duration(seconds: 3),
  }) {
    return ChatHistoryService(
      localStore: localStore ?? InMemoryKeyValueStore(),
      queryResponder: queryResponder,
      backendBaseUrl: backendBaseUrl,
      forceLocalFallback: true,
      operationTimeout: operationTimeout,
    );
  }

  FirebaseFirestore? get _liveFirestore {
    if (_forceLocalFallback) {
      return null;
    }
    return _firestoreOverride ?? FirebaseBootstrap.firestoreOrNull();
  }

  /// Normalizes any identifier/ID to satisfy `firestore.rules` `isValidId`
  /// (`^[a-zA-Z0-9_\-]+$`, 1..128 chars).
  static String sanitizeId(String raw, {String fallback = 'wakil_user'}) {
    final trimmed = raw.trim();
    final replaced = trimmed.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    if (replaced.isEmpty) {
      return fallback;
    }
    return replaced.length > 128 ? replaced.substring(0, 128) : replaced;
  }

  /// Deterministic `isValidId`-compliant fallback UID mirroring `AuthService`.
  static String deterministicUidFor(String identifier) {
    final normalized = identifier.trim().toLowerCase();
    final hash = normalized.codeUnits.fold<int>(
      17,
      (prev, unit) => (prev * 31 + unit) & 0x7fffffff,
    );
    return 'local_${hash.toRadixString(16)}';
  }

  /// Attempts to map `'EN'` / `'ENGLISH'` / `'NP'` / `'NE'` / `'NEPALI'` /
  /// `'ने'` / `'नेपाली'` (case-insensitive) into `'EN'` or `'NP'`, returning
  /// `null` if missing or unrecognized.
  static String? tryNormalizeLanguageCode(Object? code) {
    if (code is! String) {
      return null;
    }
    final normalized = code.trim().toUpperCase();
    if (normalized.isEmpty) {
      return null;
    }
    if (normalized == 'NP' ||
        normalized == 'NE' ||
        normalized == 'NEPALI' ||
        normalized == 'ने' ||
        normalized == 'नेपाली') {
      return 'NP';
    }
    if (normalized == 'EN' || normalized == 'ENGLISH') {
      return 'EN';
    }
    return null;
  }

  /// Maps language codes and aliases (`'EN'`, `'ENGLISH'`, `'NP'`, `'NE'`,
  /// `'NEPALI'`, `'ने'`, `'नेपाली'`) into `'EN'` or `'NP'`, defaulting to `'EN'`.
  static String normalizeLanguageCode(String? code) {
    return tryNormalizeLanguageCode(code) ?? 'EN';
  }

  /// Normalizes message sender into `'USER'`, `'ASSISTANT'`, or `'VOICE'`.
  static String normalizeSender(String? sender) {
    final normalized = (sender ?? '').trim().toUpperCase();
    if (normalized == 'ASSISTANT' || normalized == 'VOICE') {
      return normalized;
    }
    return 'USER';
  }

  /// Clamps chat title to `1..200` chars per `firestore.rules`.
  static String clampTitle(String raw, {String language = 'EN'}) {
    final trimmed = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (trimmed.isEmpty) {
      return normalizeLanguageCode(language) == 'NP'
          ? 'नयाँ कानुनी जिज्ञासा'
          : 'New Legal Inquiry';
    }
    return trimmed.length > 200 ? trimmed.substring(0, 200) : trimmed;
  }

  /// Clamps `lastMessage` preview to `0..5000` chars.
  static String clampLastMessage(String raw) {
    final trimmed = raw.trim();
    return trimmed.length > 5000 ? trimmed.substring(0, 5000) : trimmed;
  }

  /// Clamps `ChatMessage.content` to `1..10000` chars.
  static String clampContent(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return 'Legal inquiry';
    }
    return trimmed.length > 10000 ? trimmed.substring(0, 10000) : trimmed;
  }

  /// Clamps `canvasDocId` to `0..128` chars.
  static String clampCanvasDocId(String raw) {
    final trimmed = raw.trim();
    return trimmed.length > 128 ? trimmed.substring(0, 128) : trimmed;
  }

  /// Clamps `citations` to `<= 10` non-empty strings each `<= 200` chars.
  static List<String> clampCitations(List<String>? raw) {
    if (raw == null || raw.isEmpty) {
      return const <String>[];
    }
    final result = <String>[];
    for (final item in raw) {
      final clean = item.trim();
      if (clean.isEmpty) {
        continue;
      }
      result.add(clean.length > 200 ? clean.substring(0, 200) : clean);
      if (result.length >= 10) {
        break;
      }
    }
    return List<String>.unmodifiable(result);
  }

  /// Parses Firestore [Timestamp], [DateTime], ISO-8601 [String], or epoch ms.
  static DateTime parseDateTime(Object? raw) {
    if (raw is Timestamp) {
      return raw.toDate().toUtc();
    }
    if (raw is DateTime) {
      return raw.toUtc();
    }
    if (raw is String && raw.trim().isNotEmpty) {
      return DateTime.tryParse(raw.trim())?.toUtc() ?? DateTime.now().toUtc();
    }
    if (raw is num) {
      return DateTime.fromMillisecondsSinceEpoch(raw.toInt(), isUtc: true);
    }
    return DateTime.now().toUtc();
  }

  static String _generateId(String prefix) {
    final suffix = List<int>.generate(
      6,
      (_) => _random.nextInt(36),
    ).map((n) => n.toRadixString(36)).join();
    return sanitizeId(
      '${prefix}_${DateTime.now().microsecondsSinceEpoch}_$suffix',
      fallback: prefix,
    );
  }

  static String _cacheKeyForUser(String safeUid) => 'wakil.chats.v1.$safeUid';
  static String _languageKeyForUser(String safeUid) =>
      'wakil.prefs.language.$safeUid';
  static String _verifiedCitationsKeyForUser(String safeUid) =>
      'wakil.citations.verified.$safeUid';
  static String _verifiedCitationTimesKeyForUser(String safeUid) =>
      'wakil.citations.verified_times.$safeUid';

  static List<ChatThread> _sortThreads(Iterable<ChatThread> threads) {
    final sorted = threads.toList()
      ..sort((a, b) {
        if (a.pinned != b.pinned) {
          return a.pinned ? -1 : 1;
        }
        final timeCmp = b.updatedAt.compareTo(a.updatedAt);
        if (timeCmp != 0) {
          return timeCmp;
        }
        return a.id.compareTo(b.id);
      });
    return sorted;
  }

  static List<ChatMessage> _sortMessages(Iterable<ChatMessage> messages) {
    final sorted = messages.toList()
      ..sort((a, b) {
        final timeCmp = a.createdAt.compareTo(b.createdAt);
        if (timeCmp != 0) {
          return timeCmp;
        }
        return a.id.compareTo(b.id);
      });
    return sorted;
  }

  Future<_UserChatCache> _readCache(String safeUid) async {
    final existing = _memoryCache[safeUid];
    if (existing != null) {
      return existing;
    }

    final threads = <ChatThread>[];
    final messagesByThread = <String, List<ChatMessage>>{};

    final raw = await _localStore.read(_cacheKeyForUser(safeUid));
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final rawThreads = decoded['threads'];
          if (rawThreads is List) {
            for (final item in rawThreads) {
              if (item is Map<String, dynamic>) {
                threads.add(ChatThread.fromJson(item));
              }
            }
          }
          final rawMessages = decoded['messages'];
          if (rawMessages is Map<String, dynamic>) {
            rawMessages.forEach((chatId, list) {
              if (list is List) {
                final parsed = <ChatMessage>[];
                for (final msg in list) {
                  if (msg is Map<String, dynamic>) {
                    parsed.add(
                      ChatMessage.fromJson(msg, chatIdOverride: chatId),
                    );
                  }
                }
                messagesByThread[chatId] = _sortMessages(parsed);
              }
            });
          }
        }
      } catch (error) {
        debugPrint('Wakil ChatHistoryService cache decode warning: $error');
      }
    }

    final cache = _UserChatCache(
      threads: _sortThreads(threads),
      messagesByThread: messagesByThread,
    );
    _memoryCache[safeUid] = cache;
    return cache;
  }

  Future<void> _writeCache(String safeUid, _UserChatCache cache) async {
    final sortedThreads = _sortThreads(cache.threads);
    final normalizedMessages = <String, List<ChatMessage>>{};
    cache.messagesByThread.forEach((chatId, msgs) {
      normalizedMessages[chatId] = _sortMessages(msgs);
    });

    final updated = _UserChatCache(
      threads: sortedThreads,
      messagesByThread: normalizedMessages,
    );
    _memoryCache[safeUid] = updated;

    final payload = <String, dynamic>{
      'threads': sortedThreads.map((t) => t.toJson()).toList(),
      'messages': normalizedMessages.map(
        (chatId, msgs) =>
            MapEntry(chatId, msgs.map((m) => m.toJson()).toList()),
      ),
    };
    await _localStore.write(_cacheKeyForUser(safeUid), jsonEncode(payload));
  }

  /// Loads all chat threads for [userId], sorted pinned-first then by
  /// `updatedAt` descending.
  Future<List<ChatThread>> loadThreads(String userId) async {
    final safeUid = sanitizeId(userId);
    final cache = await _readCache(safeUid);
    final firestore = _liveFirestore;

    if (firestore != null) {
      try {
        final snapshot = await firestore
            .collection('users')
            .doc(safeUid)
            .collection('chats')
            .get()
            .timeout(_operationTimeout);

        final remoteThreads = <ChatThread>[];
        for (final doc in snapshot.docs) {
          final data = doc.data();
          remoteThreads.add(
            ChatThread.fromJson(<String, dynamic>{
              ...data,
              'userId': data['userId'] ?? safeUid,
            }, idOverride: doc.id),
          );
        }

        if (remoteThreads.isNotEmpty || snapshot.docs.isEmpty) {
          final sortedRemote = _sortThreads(remoteThreads);
          final nextMessages = Map<String, List<ChatMessage>>.from(
            cache.messagesByThread,
          );
          final nextCache = _UserChatCache(
            threads: sortedRemote,
            messagesByThread: nextMessages,
          );
          await _writeCache(safeUid, nextCache);
          return List<ChatThread>.unmodifiable(sortedRemote);
        }
      } catch (error) {
        debugPrint('Wakil ChatHistoryService loadThreads fallback: $error');
      }
    }

    return List<ChatThread>.unmodifiable(_sortThreads(cache.threads));
  }

  /// Loads messages for [threadId] under [userId], ordered chronologically by
  /// `createdAt` ascending, with locally cached citation provenance and
  /// verification state hydrated.
  Future<List<ChatMessage>> loadMessages(String userId, String threadId) async {
    final safeUid = sanitizeId(userId);
    final safeChatId = sanitizeId(threadId, fallback: 'chat_default');
    final cache = await _readCache(safeUid);
    final firestore = _liveFirestore;
    final verifiedTimes = await _loadVerifiedCitationTimes(safeUid);

    if (firestore != null) {
      try {
        final snapshot = await firestore
            .collection('users')
            .doc(safeUid)
            .collection('chats')
            .doc(safeChatId)
            .collection('messages')
            .get()
            .timeout(_operationTimeout);

        final localById = <String, ChatMessage>{
          for (final msg in (cache.messagesByThread[safeChatId] ?? const <ChatMessage>[]))
            msg.id: msg,
        };
        final remoteMessages = <ChatMessage>[];
        for (final doc in snapshot.docs) {
          final data = doc.data();
          final parsed = ChatMessage.fromJson(
            <String, dynamic>{...data, 'userId': data['userId'] ?? safeUid},
            idOverride: doc.id,
            chatIdOverride: safeChatId,
          );
          final local = localById[parsed.id];
          final merged = (local != null && local.groundingChips.isNotEmpty)
              ? parsed.copyWith(
                  groundingChips: _mergeChatGroundingChips(
                    parsed.groundingChips,
                    local.groundingChips,
                    retainExtras: true,
                  ),
                )
              : parsed;
          remoteMessages.add(_applyVerifiedStateToMessage(merged, verifiedTimes));
        }

        final sorted = _sortMessages(remoteMessages);
        final nextMessages = Map<String, List<ChatMessage>>.from(
          cache.messagesByThread,
        )..[safeChatId] = sorted;
        await _writeCache(
          safeUid,
          _UserChatCache(
            threads: cache.threads,
            messagesByThread: nextMessages,
          ),
        );
        return List<ChatMessage>.unmodifiable(sorted);
      } catch (error) {
        debugPrint('Wakil ChatHistoryService loadMessages fallback: $error');
      }
    }

    final local = (cache.messagesByThread[safeChatId] ?? const <ChatMessage>[])
        .map((msg) => _applyVerifiedStateToMessage(msg, verifiedTimes))
        .toList();
    return List<ChatMessage>.unmodifiable(_sortMessages(local));
  }

  /// Marks [label] as verified locally for [userId], updates matching cached
  /// message citation chips with a UTC timestamp, and persists to local storage.
  Future<void> verifyCitationChip(String userId, String label) async {
    final safeUid = sanitizeId(userId);
    final clean = label.trim();
    if (clean.isEmpty) {
      return;
    }
    final now = DateTime.now().toUtc();
    final targetKey = GroundingCitationExtractor.normalizeKey(clean);
    final existing = await loadVerifiedCitationLabels(safeUid);
    if (!existing.any(
      (item) => GroundingCitationExtractor.normalizeKey(item) == targetKey,
    )) {
      await _localStore.write(
        _verifiedCitationsKeyForUser(safeUid),
        jsonEncode(<String>[...existing, clean]),
      );
    }

    final existingTimes = await _loadVerifiedCitationTimes(safeUid);
    if (!existingTimes.containsKey(targetKey)) {
      final nextTimes = <String, String>{
        for (final entry in existingTimes.entries)
          entry.key: entry.value.toIso8601String(),
        targetKey: now.toIso8601String(),
      };
      await _localStore.write(
        _verifiedCitationTimesKeyForUser(safeUid),
        jsonEncode(nextTimes),
      );
    }

    final cache = await _readCache(safeUid);
    var cacheChanged = false;
    final updatedMessages = <String, List<ChatMessage>>{};
    cache.messagesByThread.forEach((chatId, msgs) {
      final nextList = <ChatMessage>[];
      for (final msg in msgs) {
        if (msg.groundingChips.isEmpty) {
          nextList.add(msg);
          continue;
        }
        var msgChanged = false;
        final nextChips = msg.groundingChips.map((chip) {
          if (GroundingCitationExtractor.normalizeKey(chip.label) ==
              targetKey) {
            msgChanged = true;
            return chip.copyWith(
              verified: true,
              verifiedAt: chip.verifiedAt ?? now,
            );
          }
          return chip;
        }).toList();
        if (msgChanged) {
          cacheChanged = true;
          nextList.add(msg.copyWith(groundingChips: nextChips));
        } else {
          nextList.add(msg);
        }
      }
      updatedMessages[chatId] = nextList;
    });
    if (cacheChanged) {
      await _writeCache(
        safeUid,
        _UserChatCache(
          threads: cache.threads,
          messagesByThread: updatedMessages,
        ),
      );
    }
  }

  /// Returns all citation labels verified locally by [userId].
  Future<List<String>> loadVerifiedCitationLabels(String userId) async {
    final safeUid = sanitizeId(userId);
    final raw = await _localStore.read(_verifiedCitationsKeyForUser(safeUid));
    if (raw == null || raw.isEmpty) {
      return const <String>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <String>[];
      }
      final seen = <String>{};
      final labels = <String>[];
      for (final item in decoded) {
        final clean = item?.toString().trim() ?? '';
        if (clean.isEmpty) {
          continue;
        }
        final key = GroundingCitationExtractor.normalizeKey(clean);
        if (seen.add(key)) {
          labels.add(clean);
        }
      }
      return List<String>.unmodifiable(labels);
    } catch (_) {
      return const <String>[];
    }
  }

  PromptDatabaseService _statuteCopyDb(String safeUid) {
    return PromptDatabaseService(
      store: _localStore,
      firestoreProvider: () => null,
      defaultUserId: safeUid,
    );
  }

  /// Formats and persists a statutory copy audit entry (`US-33`) in local
  /// [SecureKeyValueStore] (`wakil.prompt.statute_copies.<safeUid>`).
  ///
  /// Returns `null` when [detail] has no copyable text for the requested
  /// [isNepali] tab. Never alters the 9-field Firestore `ChatMessage` schema.
  Future<StatuteCopyRecord?> recordStatuteCopy({
    required String userId,
    required StatuteCitationDetail detail,
    required bool isNepali,
    String messageId = '',
    bool includeAttribution = true,
  }) async {
    final copiedText = detail.formatVerbatimCopyPayload(
      isNepali: isNepali,
      includeAttribution: includeAttribution,
    );
    if (copiedText.trim().isEmpty) {
      return null;
    }
    final safeUid = sanitizeId(userId);
    final record = StatuteCopyRecord(
      id: _generateId('copy'),
      userId: safeUid,
      messageId: messageId.trim(),
      citationLabel: PromptDatabaseService.resolveStatuteCopyLabel(detail),
      actName: detail.actName.trim(),
      sectionNum: detail.sectionNum.trim(),
      language: isNepali ? 'NP' : 'EN',
      copiedText: copiedText,
      copiedAt: DateTime.now().toUtc(),
    );
    await _statuteCopyDb(safeUid).saveStatuteCopyRecord(
      record,
      userId: safeUid,
    );
    return record;
  }

  /// Loads recent locally persisted [StatuteCopyRecord] entries for [userId].
  Future<List<StatuteCopyRecord>> loadRecentStatuteCopies(
    String userId, {
    int limit = 20,
  }) {
    final safeUid = sanitizeId(userId);
    return _statuteCopyDb(safeUid).loadRecentStatuteCopies(
      userId: safeUid,
      limit: limit,
    );
  }

  /// Returns whether [citationLabel] (optionally filtered by [language]) has
  /// been copied locally by [userId].
  Future<bool> hasCopiedStatute(
    String userId,
    String citationLabel, {
    String? language,
  }) {
    final safeUid = sanitizeId(userId);
    return _statuteCopyDb(safeUid).hasCopiedStatute(
      citationLabel,
      userId: safeUid,
      language: language,
    );
  }

  Future<Map<String, DateTime>> _loadVerifiedCitationTimes(
    String safeUid,
  ) async {
    final result = <String, DateTime>{};
    final rawTimes = await _localStore.read(
      _verifiedCitationTimesKeyForUser(safeUid),
    );
    if (rawTimes != null && rawTimes.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawTimes);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            final cleanKey = key?.toString().trim() ?? '';
            final parsed = DateTime.tryParse(value?.toString() ?? '')?.toUtc();
            if (cleanKey.isNotEmpty && parsed != null) {
              result[cleanKey] = parsed;
            }
          });
        }
      } catch (_) {}
    }
    final labels = await loadVerifiedCitationLabels(safeUid);
    for (final label in labels) {
      result.putIfAbsent(
        GroundingCitationExtractor.normalizeKey(label),
        () => DateTime.now().toUtc(),
      );
    }
    return result;
  }

  ChatMessage _applyVerifiedStateToMessage(
    ChatMessage message,
    Map<String, DateTime> verifiedTimes,
  ) {
    if (verifiedTimes.isEmpty || message.groundingChips.isEmpty) {
      return message;
    }
    var changed = false;
    final nextChips = message.groundingChips.map((chip) {
      final key = GroundingCitationExtractor.normalizeKey(chip.label);
      final verifiedAt = verifiedTimes[key];
      if (verifiedAt != null && (!chip.verified || chip.verifiedAt == null)) {
        changed = true;
        return chip.copyWith(
          verified: true,
          verifiedAt: chip.verifiedAt ?? verifiedAt,
        );
      }
      return chip;
    }).toList();
    return changed ? message.copyWith(groundingChips: nextChips) : message;
  }

  /// Persists user feedback (`'up'`, `'down'`, or `null` to clear) on
  /// [messageId] and mirrors `flagged` (`feedback == 'down'`) to Firestore.
  Future<void> setMessageFeedback(
    String userId,
    String threadId,
    String messageId,
    String? feedback,
  ) async {
    final safeUid = sanitizeId(userId);
    final safeChatId = sanitizeId(threadId, fallback: 'chat_default');
    final safeMsgId = sanitizeId(messageId, fallback: 'msg_default');
    final normalizedFeedback = (feedback == 'up' || feedback == 'down')
        ? feedback
        : null;
    final flagged = normalizedFeedback == 'down';

    final cache = await _readCache(safeUid);
    final existingList = List<ChatMessage>.from(
      cache.messagesByThread[safeChatId] ?? const <ChatMessage>[],
    );
    for (var i = 0; i < existingList.length; i++) {
      if (existingList[i].id == safeMsgId) {
        existingList[i] = existingList[i].copyWith(
          flagged: flagged,
          feedback: normalizedFeedback,
          clearFeedback: normalizedFeedback == null,
        );
        break;
      }
    }
    final nextMessages = Map<String, List<ChatMessage>>.from(
      cache.messagesByThread,
    )..[safeChatId] = existingList;
    await _writeCache(
      safeUid,
      _UserChatCache(threads: cache.threads, messagesByThread: nextMessages),
    );

    final firestore = _liveFirestore;
    if (firestore != null) {
      try {
        await firestore
            .collection('users')
            .doc(safeUid)
            .collection('chats')
            .doc(safeChatId)
            .collection('messages')
            .doc(safeMsgId)
            .update(<String, dynamic>{'flagged': flagged})
            .timeout(_operationTimeout);
      } catch (error) {
        debugPrint(
          'Wakil ChatHistoryService setMessageFeedback fallback: $error',
        );
      }
    }
  }

  /// Creates a new chat thread for [userId].
  Future<ChatThread> createThread(
    String userId, {
    String? title,
    String language = 'EN',
    String? threadId,
  }) async {
    final safeUid = sanitizeId(userId);
    final normalizedLang = normalizeLanguageCode(language);
    final safeChatId = threadId != null && threadId.trim().isNotEmpty
        ? sanitizeId(threadId, fallback: _generateId('chat'))
        : _generateId('chat');
    final now = DateTime.now().toUtc();

    final thread = ChatThread(
      id: safeChatId,
      userId: safeUid,
      title: clampTitle(title ?? '', language: normalizedLang),
      lastMessage: '',
      pinned: false,
      language: normalizedLang,
      createdAt: now,
      updatedAt: now,
    );

    final cache = await _readCache(safeUid);
    final updatedThreads = <ChatThread>[
      thread,
      ...cache.threads.where((t) => t.id != safeChatId),
    ];
    final updatedMessages = Map<String, List<ChatMessage>>.from(
      cache.messagesByThread,
    );
    updatedMessages.putIfAbsent(safeChatId, () => <ChatMessage>[]);

    await _writeCache(
      safeUid,
      _UserChatCache(
        threads: updatedThreads,
        messagesByThread: updatedMessages,
      ),
    );

    final firestore = _liveFirestore;
    if (firestore != null) {
      try {
        await firestore
            .collection('users')
            .doc(safeUid)
            .collection('chats')
            .doc(safeChatId)
            .set(thread.toFirestoreCreate())
            .timeout(_operationTimeout);
      } catch (error) {
        debugPrint('Wakil ChatHistoryService createThread warning: $error');
      }
    }

    return thread;
  }

  /// Submits a user inquiry and records both the user message and Wakil's
  /// assistant response in [threadId] (creating a new thread when [threadId]
  /// is null/empty).
  Future<ChatTurnResult> submitQuery(
    String userId, {
    String? threadId,
    required String query,
    String language = 'EN',
    String sender = 'USER',
  }) {
    return appendTurn(
      userId,
      threadId ?? '',
      query,
      sender: sender,
      language: language,
    );
  }

  /// Appends a user message and assistant response turn to [threadId],
  /// enforcing the Firestore parent-existence gate before writing child
  /// message documents.
  Future<ChatTurnResult> appendTurn(
    String userId,
    String threadId,
    String userMessage, {
    String? assistantResponse,
    List<String>? citations,
    String sender = 'USER',
    String language = 'EN',
  }) async {
    final safeUid = sanitizeId(userId);
    final normalizedLang = normalizeLanguageCode(language);
    final cleanUserContent = clampContent(userMessage);
    final safeSender = normalizeSender(sender);

    final cache = await _readCache(safeUid);
    final firestore = _liveFirestore;

    final safeChatId = threadId.trim().isNotEmpty
        ? sanitizeId(threadId, fallback: _generateId('chat'))
        : _generateId('chat');

    ChatThread? parentThread;
    for (final item in cache.threads) {
      if (item.id == safeChatId) {
        parentThread = item;
        break;
      }
    }

    final now = DateTime.now().toUtc();
    final isNewParent = parentThread == null;
    parentThread ??= ChatThread(
      id: safeChatId,
      userId: safeUid,
      title: clampTitle(cleanUserContent, language: normalizedLang),
      lastMessage: '',
      pinned: false,
      language: normalizedLang,
      createdAt: now,
      updatedAt: now,
    );

    DocumentReference<Map<String, dynamic>>? chatDocRef;
    if (firestore != null) {
      chatDocRef = firestore
          .collection('users')
          .doc(safeUid)
          .collection('chats')
          .doc(safeChatId);

      // Parent Gate (`firestore.rules:171`): parent `chats/{chatId}` must
      // exist in Firestore BEFORE any `messages/{messageId}` write.
      if (isNewParent) {
        try {
          await chatDocRef
              .set(parentThread.toFirestoreCreate())
              .timeout(_operationTimeout);
        } catch (error) {
          debugPrint('Wakil ChatHistoryService parent create warning: $error');
        }
      } else {
        try {
          final existingDoc = await chatDocRef.get().timeout(_operationTimeout);
          if (!existingDoc.exists) {
            await chatDocRef
                .set(parentThread.toFirestoreCreate())
                .timeout(_operationTimeout);
          }
        } catch (error) {
          debugPrint('Wakil ChatHistoryService parent check warning: $error');
        }
      }
    }

    final priorMessages = List<ChatMessage>.from(
      cache.messagesByThread[safeChatId] ?? const <ChatMessage>[],
    );

    final userMsgObj = ChatMessage(
      id: _generateId('msg_u'),
      userId: safeUid,
      chatId: safeChatId,
      sender: safeSender,
      content: cleanUserContent,
      citations: const <String>[],
      hasCanvasDoc: false,
      canvasDocId: '',
      flagged: false,
      createdAt: now,
    );

    if (chatDocRef != null) {
      try {
        await chatDocRef
            .collection('messages')
            .doc(userMsgObj.id)
            .set(userMsgObj.toFirestoreCreate())
            .timeout(_operationTimeout);
      } catch (error) {
        debugPrint('Wakil ChatHistoryService user msg write warning: $error');
      }
    }

    final ({
      String answer,
      List<String> citations,
      String language,
      List<StatutoryTakeaway> takeaways,
      List<StatuteCitationDetail> citationDetails,
      List<GroundingCitationChip> groundingChips,
    }) reply;
    if (assistantResponse != null && assistantResponse.trim().isNotEmpty) {
      final cleanAnswer = assistantResponse.trim();
      final cleanCitations = clampCitations(citations);
      final parsedTakeaways = StatutoryTakeawayParser.parse(
        cleanAnswer,
        citations: cleanCitations,
      );
      reply = (
        answer: cleanAnswer,
        citations: cleanCitations,
        language: normalizedLang,
        takeaways: parsedTakeaways,
        groundingChips: GroundingCitationExtractor.extract(
          content: cleanAnswer,
          citations: cleanCitations,
          takeaways: parsedTakeaways,
          language: normalizedLang,
        ),
        citationDetails: const <StatuteCitationDetail>[],
      );
    } else {
      reply = await _generateAssistantReply(
        query: cleanUserContent,
        history: priorMessages,
        language: normalizedLang,
      );
    }

    final assistantCreatedAt = now.add(const Duration(milliseconds: 1));
    final clampedContent = clampContent(reply.answer);
    final clampedCitations = clampCitations(reply.citations);
    final hydratedTakeaways = reply.takeaways.isNotEmpty
        ? reply.takeaways
        : StatutoryTakeawayParser.parse(
            clampedContent,
            citations: clampedCitations,
          );
    final hydratedChips = reply.groundingChips.isNotEmpty
        ? reply.groundingChips
        : GroundingCitationExtractor.extract(
            content: clampedContent,
            citations: clampedCitations,
            takeaways: hydratedTakeaways,
            language: normalizeLanguageCode(reply.language),
          );
    final verifiedTimes = await _loadVerifiedCitationTimes(safeUid);
    final assistantMsgObj = _applyVerifiedStateToMessage(
      ChatMessage(
        id: _generateId('msg_a'),
        userId: safeUid,
        chatId: safeChatId,
        sender: 'ASSISTANT',
        content: clampedContent,
        citations: clampedCitations,
        hasCanvasDoc: false,
        canvasDocId: '',
        flagged: false,
        createdAt: assistantCreatedAt,
        takeaways: hydratedTakeaways,
        citationDetails: reply.citationDetails,
        groundingChips: hydratedChips,
      ),
      verifiedTimes,
    );

    if (chatDocRef != null) {
      try {
        await chatDocRef
            .collection('messages')
            .doc(assistantMsgObj.id)
            .set(assistantMsgObj.toFirestoreCreate())
            .timeout(_operationTimeout);
      } catch (error) {
        debugPrint(
          'Wakil ChatHistoryService assistant msg write warning: $error',
        );
      }
    }

    final isDefaultTitle =
        parentThread.title == 'New Legal Inquiry' ||
        parentThread.title == 'नयाँ कानुनी जिज्ञासा';
    final resolvedTitle = isDefaultTitle
        ? clampTitle(cleanUserContent, language: normalizedLang)
        : parentThread.title;

    final updatedThread = parentThread.copyWith(
      title: resolvedTitle,
      lastMessage: clampLastMessage(assistantMsgObj.content),
      language: normalizeLanguageCode(reply.language),
      updatedAt: assistantCreatedAt,
    );

    if (chatDocRef != null) {
      try {
        await chatDocRef
            .update(
              updatedThread.toFirestoreUpdate(
                title: updatedThread.title,
                lastMessage: updatedThread.lastMessage,
                language: updatedThread.language,
              ),
            )
            .timeout(_operationTimeout);
      } catch (error) {
        debugPrint('Wakil ChatHistoryService thread update warning: $error');
      }
    }

    final latestCache = await _readCache(safeUid);
    final updatedThreads = <ChatThread>[
      updatedThread,
      ...latestCache.threads.where((t) => t.id != safeChatId),
    ];
    final nextMessages = Map<String, List<ChatMessage>>.from(
      latestCache.messagesByThread,
    );
    nextMessages[safeChatId] = _sortMessages(<ChatMessage>[
      ...priorMessages,
      userMsgObj,
      assistantMsgObj,
    ]);

    await _writeCache(
      safeUid,
      _UserChatCache(threads: updatedThreads, messagesByThread: nextMessages),
    );

    return ChatTurnResult(
      thread: updatedThread,
      userMessage: userMsgObj,
      assistantMessage: assistantMsgObj,
    );
  }

  /// Toggles the `pinned` status of [threadId] for [userId].
  Future<ChatThread?> togglePin(String userId, String threadId) async {
    final safeUid = sanitizeId(userId);
    final safeChatId = sanitizeId(threadId, fallback: 'chat_default');
    final cache = await _readCache(safeUid);

    ChatThread? target;
    for (final thread in cache.threads) {
      if (thread.id == safeChatId) {
        target = thread;
        break;
      }
    }
    if (target == null) {
      return null;
    }

    final updated = target.copyWith(
      pinned: !target.pinned,
      updatedAt: DateTime.now().toUtc(),
    );

    final nextThreads = cache.threads
        .map((t) => t.id == safeChatId ? updated : t)
        .toList();
    await _writeCache(
      safeUid,
      _UserChatCache(
        threads: nextThreads,
        messagesByThread: cache.messagesByThread,
      ),
    );

    final firestore = _liveFirestore;
    if (firestore != null) {
      try {
        await firestore
            .collection('users')
            .doc(safeUid)
            .collection('chats')
            .doc(safeChatId)
            .update(updated.toFirestoreUpdate(pinned: updated.pinned))
            .timeout(_operationTimeout);
      } catch (error) {
        debugPrint('Wakil ChatHistoryService togglePin warning: $error');
      }
    }

    return updated;
  }

  /// Renames [threadId] for [userId] to [newTitle].
  Future<ChatThread?> renameThread(
    String userId,
    String threadId,
    String newTitle,
  ) async {
    final trimmed = newTitle.trim();
    if (trimmed.isEmpty) {
      return null;
    }

    final safeUid = sanitizeId(userId);
    final safeChatId = sanitizeId(threadId, fallback: 'chat_default');
    final cache = await _readCache(safeUid);

    ChatThread? target;
    for (final thread in cache.threads) {
      if (thread.id == safeChatId) {
        target = thread;
        break;
      }
    }
    if (target == null) {
      return null;
    }

    final cleanTitle = clampTitle(trimmed, language: target.language);
    final updated = target.copyWith(
      title: cleanTitle,
      updatedAt: DateTime.now().toUtc(),
    );

    final nextThreads = cache.threads
        .map((t) => t.id == safeChatId ? updated : t)
        .toList();
    await _writeCache(
      safeUid,
      _UserChatCache(
        threads: nextThreads,
        messagesByThread: cache.messagesByThread,
      ),
    );

    final firestore = _liveFirestore;
    if (firestore != null) {
      try {
        await firestore
            .collection('users')
            .doc(safeUid)
            .collection('chats')
            .doc(safeChatId)
            .update(updated.toFirestoreUpdate(title: cleanTitle))
            .timeout(_operationTimeout);
      } catch (error) {
        debugPrint('Wakil ChatHistoryService renameThread warning: $error');
      }
    }

    return updated;
  }

  /// Deletes [threadId] and its child messages for [userId].
  Future<void> deleteThread(String userId, String threadId) async {
    final safeUid = sanitizeId(userId);
    final safeChatId = sanitizeId(threadId, fallback: 'chat_default');
    final cache = await _readCache(safeUid);

    final nextThreads = cache.threads.where((t) => t.id != safeChatId).toList();
    final nextMessages = Map<String, List<ChatMessage>>.from(
      cache.messagesByThread,
    )..remove(safeChatId);

    await _writeCache(
      safeUid,
      _UserChatCache(threads: nextThreads, messagesByThread: nextMessages),
    );

    final firestore = _liveFirestore;
    if (firestore != null) {
      try {
        final chatRef = firestore
            .collection('users')
            .doc(safeUid)
            .collection('chats')
            .doc(safeChatId);

        final msgsSnap = await chatRef
            .collection('messages')
            .get()
            .timeout(_operationTimeout);
        for (final doc in msgsSnap.docs) {
          await doc.reference.delete().timeout(_operationTimeout);
        }
        await chatRef.delete().timeout(_operationTimeout);
      } catch (error) {
        debugPrint('Wakil ChatHistoryService deleteThread warning: $error');
      }
    }
  }

  /// Returns the cached or locally stored language preference (`'EN'` or `'NP'`,
  /// or `null` when unset or unrecognized) without querying Firestore.
  Future<String?> loadLocalPreferredLanguage(String userId) async {
    final safeUid = sanitizeId(userId);
    final cached = _languageCache[safeUid];
    if (cached != null) {
      return cached;
    }

    final stored = await _localStore.read(_languageKeyForUser(safeUid));
    final normalized = tryNormalizeLanguageCode(stored);
    if (normalized != null) {
      _languageCache[safeUid] = normalized;
      return normalized;
    }
    return null;
  }

  /// Loads the persisted language preference (`'EN'` or `'NP'`, or `null` when
  /// unset or unrecognized) for [userId].
  Future<String?> loadPreferredLanguage(String userId) async {
    final safeUid = sanitizeId(userId);
    final cached = _languageCache[safeUid];

    final firestore = _liveFirestore;
    if (firestore != null) {
      try {
        final doc = await firestore
            .collection('users')
            .doc(safeUid)
            .collection('settings')
            .doc('preferences')
            .get()
            .timeout(_operationTimeout);
        if (doc.exists) {
          final remoteLang = tryNormalizeLanguageCode(
            doc.data()?['preferredLanguage'],
          );
          if (remoteLang != null) {
            _languageCache[safeUid] = remoteLang;
            await _localStore.write(_languageKeyForUser(safeUid), remoteLang);
            return remoteLang;
          }
        }
      } catch (error) {
        debugPrint(
          'Wakil ChatHistoryService loadPreferredLanguage warning: $error',
        );
      }
    }

    if (cached != null) {
      return cached;
    }

    final stored = await _localStore.read(_languageKeyForUser(safeUid));
    final normalized = tryNormalizeLanguageCode(stored);
    if (normalized != null) {
      _languageCache[safeUid] = normalized;
      return normalized;
    }
    return null;
  }

  /// Persists the preferred language (`'EN'` or `'NP'`) locally and in
  /// Firestore `/users/{safeUid}/settings/preferences`.
  Future<String> savePreferredLanguage(
    String userId,
    String languageCode, {
    bool disclaimerAccepted = true,
  }) async {
    final safeUid = sanitizeId(userId);
    final normalized = normalizeLanguageCode(languageCode);

    _languageCache[safeUid] = normalized;
    await _localStore.write(_languageKeyForUser(safeUid), normalized);

    final firestore = _liveFirestore;
    if (firestore != null) {
      try {
        final settingsRef = firestore
            .collection('users')
            .doc(safeUid)
            .collection('settings')
            .doc('preferences');

        final existing = await settingsRef.get().timeout(_operationTimeout);
        if (existing.exists) {
          await settingsRef
              .update(<String, dynamic>{
                'preferredLanguage': normalized,
                'updatedAt': FieldValue.serverTimestamp(),
              })
              .timeout(_operationTimeout);
        } else {
          await settingsRef
              .set(<String, dynamic>{
                'userId': safeUid,
                'systemPrompt': _defaultSystemPrompt,
                'foundationModel': _defaultFoundationModel,
                'temperature': _defaultTemperature,
                'maxOutputTokens': _defaultMaxOutputTokens,
                'preferredLanguage': normalized,
                'disclaimerAccepted': disclaimerAccepted,
                'createdAt': FieldValue.serverTimestamp(),
                'updatedAt': FieldValue.serverTimestamp(),
              })
              .timeout(_operationTimeout);
        }
      } catch (error) {
        debugPrint(
          'Wakil ChatHistoryService savePreferredLanguage warning: $error',
        );
      }
    }

    return normalized;
  }

  Future<
    ({
    String answer,
    List<String> citations,
    String language,
    List<StatutoryTakeaway> takeaways,
      List<StatuteCitationDetail> citationDetails,
      List<GroundingCitationChip> groundingChips,
    })
  >
  _generateAssistantReply({
    required String query,
    required List<ChatMessage> history,
    required String language,
  }) async {
    final normalizedLang = normalizeLanguageCode(language);

    if (_queryResponder != null) {
      try {
        final custom = await _queryResponder(
          query: query,
          history: history,
          language: normalizedLang,
        ).timeout(_operationTimeout);
        if (custom.answer.trim().isNotEmpty) {
          final cleanAnswer = custom.answer.trim();
          final cleanCitations = clampCitations(custom.citations);
          final resolvedLang = normalizeLanguageCode(custom.language);
          final parsedTakeaways = StatutoryTakeawayParser.parse(
            cleanAnswer,
            citations: cleanCitations,
          );
          return (
            answer: cleanAnswer,
            citations: cleanCitations,
            language: resolvedLang,
            takeaways: parsedTakeaways,
            groundingChips: GroundingCitationExtractor.extract(
              content: cleanAnswer,
              citations: cleanCitations,
              takeaways: parsedTakeaways,
              language: resolvedLang,
            ),
            citationDetails: const <StatuteCitationDetail>[],
          );
        }
      } catch (error) {
        debugPrint('Wakil ChatHistoryService queryResponder fallback: $error');
      }
    }

    final baseUrl = _backendBaseUrl?.trim();
    if (!_forceLocalFallback && baseUrl != null && baseUrl.isNotEmpty) {
      final remote = await _callBackendChat(
        baseUrl: baseUrl,
        query: query,
        history: history,
        language: normalizedLang,
      );
      if (remote != null) {
        return remote;
      }
    }

    return _buildNepalLawFallbackReply(query: query, language: normalizedLang);
  }

  Future<
    ({
    String answer,
    List<String> citations,
    String language,
    List<StatutoryTakeaway> takeaways,
      List<StatuteCitationDetail> citationDetails,
      List<GroundingCitationChip> groundingChips,
    })?
  >
  _callBackendChat({
    required String baseUrl,
    required String query,
    required List<ChatMessage> history,
    required String language,
  }) async {
    final normalizedBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final uri = Uri.tryParse('$normalizedBase/api/v1/chat');
    if (uri == null || !uri.hasScheme) {
      return null;
    }

    final client =
        (_httpClientFactory != null ? _httpClientFactory() : HttpClient())
          ..connectionTimeout = _operationTimeout;
    try {
      final request = await client.postUrl(uri).timeout(_operationTimeout);
      request.headers.contentType = ContentType.json;
      final historyPayload = history
          .map(
            (msg) => <String, String>{
              'role': msg.sender == 'ASSISTANT' ? 'assistant' : 'user',
              'content': msg.content,
            },
          )
          .toList();

      final payloadJson = jsonEncode(<String, dynamic>{
        'query': query,
        'history': historyPayload,
        'language': normalizeLanguageCode(language),
        'use_rag': true,
        'web_search': 'auto',
      });
      request.encoding = utf8;
      request.add(utf8.encode(payloadJson));

      final response = await request.close().timeout(_operationTimeout);
      if (response.statusCode != HttpStatus.ok) {
        return null;
      }

      final rawBody = await response
          .transform(utf8.decoder)
          .join()
          .timeout(_operationTimeout);
      final decoded = jsonDecode(rawBody);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }

      final answer = (decoded['answer'] as String? ?? '').trim();
      if (answer.isEmpty) {
        return null;
      }

      final responseLang = normalizeLanguageCode(
        decoded['language'] as String? ?? language,
      );
      final citationsRaw = decoded['citations'];
      final extractedCitations = <String>[];
      final seenCitations = <String>{};
      final citationMapChips = <GroundingCitationChip>[];
      if (citationsRaw is List) {
        for (final entry in citationsRaw) {
          String label = '';
          if (entry is Map<String, dynamic>) {
            label =
                (entry['citation_label'] as String? ??
                        entry['citationLabel'] as String? ??
                        entry['act_name'] as String? ??
                        entry['doc_id'] as String? ??
                        '')
                    .trim();
            final chip = GroundingCitationChip.fromJson(entry);
            if (chip.label.isNotEmpty ||
                (chip.url != null && chip.url!.isNotEmpty)) {
              citationMapChips.add(chip);
            }
          } else if (entry is Map) {
            final mapEntry = Map<String, dynamic>.from(entry);
            label =
                (mapEntry['citation_label'] as String? ??
                        mapEntry['citationLabel'] as String? ??
                        mapEntry['act_name'] as String? ??
                        mapEntry['doc_id'] as String? ??
                        '')
                    .trim();
            final chip = GroundingCitationChip.fromJson(mapEntry);
            if (chip.label.isNotEmpty ||
                (chip.url != null && chip.url!.isNotEmpty)) {
              citationMapChips.add(chip);
            }
          } else if (entry is String) {
            label = entry.trim();
          }
          if (label.isNotEmpty && seenCitations.add(label)) {
            extractedCitations.add(label);
          }
        }
      }

      final clampedCitations = clampCitations(extractedCitations);
      final jsonTakeaways = StatutoryTakeawayParser.fromJsonList(
        decoded['takeaways'],
        citations: clampedCitations,
      );
      final inlineTakeaways = StatutoryTakeawayParser.parse(
        answer,
        citations: clampedCitations,
      );
      final resolvedTakeaways = jsonTakeaways.isNotEmpty
          ? jsonTakeaways
          : inlineTakeaways;
      var resolvedAnswer = answer;
      if (jsonTakeaways.isNotEmpty && inlineTakeaways.isEmpty) {
        final split = StatutoryTakeawayParser.splitContent(
          answer,
          citations: clampedCitations,
        );
        resolvedAnswer = StatutoryTakeawayParser.formatWithTakeaways(
          split.leadSummary,
          jsonTakeaways,
          disclaimerNote: split.disclaimerNote,
        );
      }

      final explicitChips = _parseChatChipList(
        decoded['citation_chips'] ??
            decoded['groundingChips'] ??
            decoded['grounding_chips'],
      );
      final chunkChips = _parseChatChipList(decoded['chunks']);
      final webChips = _parseChatChipList(decoded['web_results']);
      final mergedExplicit = _combineBackendChips(
        primary: explicitChips,
        chunks: chunkChips,
        citationMaps: citationMapChips,
        webResults: webChips,
      );
      final resolvedChips = GroundingCitationExtractor.extract(
        content: resolvedAnswer,
        citations: clampedCitations,
        takeaways: resolvedTakeaways,
        explicitChips: mergedExplicit.isEmpty ? null : mergedExplicit,
        language: responseLang,
      );

      return (
        answer: resolvedAnswer,
        citations: clampedCitations,
        language: responseLang,
        takeaways: resolvedTakeaways,
        citationDetails: parseStatuteCitationDetails(citationsRaw),
        groundingChips: resolvedChips,
      );
    } catch (error) {
      debugPrint('Wakil ChatHistoryService backend chat fallback: $error');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static List<GroundingCitationChip> _combineBackendChips({
    required List<GroundingCitationChip> primary,
    required List<GroundingCitationChip> chunks,
    required List<GroundingCitationChip> citationMaps,
    required List<GroundingCitationChip> webResults,
  }) {
    if (primary.isEmpty) {
      return <GroundingCitationChip>[
        ...citationMaps,
        ...chunks,
        ...webResults,
      ];
    }
    final byChunkId = <String, GroundingCitationChip>{};
    for (final c in <GroundingCitationChip>[...chunks, ...citationMaps]) {
      if (c.chunkId != null && c.chunkId!.isNotEmpty) {
        byChunkId[c.chunkId!] = c;
      }
    }
    final enriched = primary.map((chip) {
      final chunk = (chip.chunkId != null && byChunkId.containsKey(chip.chunkId))
          ? byChunkId[chip.chunkId!]
          : null;
      if (chunk == null) {
        return chip;
      }
      final sources = <String>[
        ...chip.retrievalSources,
        for (final s in chunk.retrievalSources)
          if (!chip.retrievalSources.contains(s)) s,
      ];
      return chip.copyWith(
        actName: (chip.actName != null && chip.actName!.isNotEmpty)
            ? chip.actName
            : chunk.actName,
        sectionNum: (chip.sectionNum != null && chip.sectionNum!.isNotEmpty)
            ? chip.sectionNum
            : chunk.sectionNum,
        decisionNumber:
            (chip.decisionNumber != null && chip.decisionNumber!.isNotEmpty)
                ? chip.decisionNumber
                : chunk.decisionNumber,
        docId: (chip.docId != null && chip.docId!.isNotEmpty)
            ? chip.docId
            : chunk.docId,
        snippet: (chip.snippet != null && chip.snippet!.isNotEmpty)
            ? chip.snippet
            : chunk.snippet,
        retrievalSources: sources,
        score: chip.score ?? chunk.score,
        url: (chip.url != null && chip.url!.isNotEmpty) ? chip.url : chunk.url,
      );
    }).toList();
    return <GroundingCitationChip>[
      ...enriched,
      ...chunks,
      ...citationMaps,
      ...webResults,
    ];
  }

  static ({
    String answer,
    List<String> citations,
    String language,
    List<StatutoryTakeaway> takeaways,
    List<StatuteCitationDetail> citationDetails,
    List<GroundingCitationChip> groundingChips,
  })
  _buildNepalLawFallbackReply({
    required String query,
    required String language,
  }) {
    final q = query.toLowerCase();
    final isNp = normalizeLanguageCode(language) == 'NP';

    ({
      String answer,
      List<String> citations,
      String language,
      List<StatutoryTakeaway> takeaways,
      List<StatuteCitationDetail> citationDetails,
      List<GroundingCitationChip> groundingChips,
    })
    buildResult({
      required String answer,
      required List<String> citations,
      required String language,
    }) {
      final takeaways = StatutoryTakeawayParser.parse(
        answer,
        citations: citations,
      );
      return (
        answer: answer,
        citations: citations,
        language: language,
        takeaways: takeaways,
        citationDetails: const <StatuteCitationDetail>[],
        groundingChips: GroundingCitationExtractor.extract(
          content: answer,
          citations: citations,
          takeaways: takeaways,
          language: language,
        ),
      );
    }

    if (q.contains('tenancy') ||
        q.contains('rent') ||
        q.contains('lease') ||
        q.contains('deposit') ||
        q.contains('gharbahal') ||
        q.contains('gharbeti') ||
        q.contains('bhada') ||
        q.contains('घरबहाल') ||
        q.contains('भाडा') ||
        q.contains('धरौटी')) {
      return isNp
          ? buildResult(
              answer:
                  'मुलुकी देवानी संहिता, २०७४ (भाग ४, परिच्छेद ९ — घरबहाल):\n'
                  '०१. **लिखित सम्झौता**: मासिक रु. २०,००० भन्दा बढी भाडामा लिखित सम्झौता अनिवार्य छ [मुलुकी देवानी संहिता, २०७४, दफा ३८६]।\n'
                  '०२. **धरौटी र मर्मत**: घर खाली गरेपछि धरौटी फिर्ता र उचित मर्मत सुनिश्चित गर्नुपर्दछ [मुलुकी देवानी संहिता, २०७४, दफा ३९१]।\n'
                  '०३. **सूचना म्याद**: खाली गराउन ३५ दिनको लिखित सूचना (र बक्यौतामा १५ दिन सुधार म्याद) लागू हुन्छ [मुलुकी देवानी संहिता, २०७४, दफा ३९४]।',
              citations: const <String>[
                'मुलुकी देवानी संहिता, २०७४, भाग ४ परिच्छेद ९ (घरबहाल)',
                'स्थानीय सरकार सञ्चालन ऐन, २०७४',
              ],
              language: 'NP',
            )
          : buildResult(
              answer:
                  'Muluki Dewani Samhita 2074 (Part 4, Ch. 9 — House Rent):\n'
                  '01. **Written Lease**: Required when monthly rent exceeds NPR 20,000 [Muluki Dewani Samhita 2074, Sec. 386].\n'
                  '02. **Deposit Refund**: Refund security deposit upon handover after verified dues [Muluki Dewani Samhita 2074, Sec. 391].\n'
                  '03. **35-Day Notice**: Prior 35-day written notice required to vacate (or 15-day cure window if stipulated) [Muluki Dewani Samhita 2074, Sec. 394].',
              citations: const <String>[
                'Muluki Dewani Samhita 2074, Part 4 Ch. 9 (House Rent)',
                'Local Government Operation Act 2074',
              ],
              language: 'EN',
            );
    }

    if (q.contains('inheritance') ||
        q.contains('partition') ||
        q.contains('property') ||
        q.contains('ansha') ||
        q.contains('sampatti') ||
        q.contains('अंश') ||
        q.contains('उत्तराधिकार')) {
      return isNp
          ? buildResult(
              answer:
                  'मुलुकी देवानी संहिता, २०७४ (भाग ३, परिच्छेद १०–११ — अंशबन्डा):\n'
                  '०१. **समान अंशियार**: पति, पत्नी, बाबु, आमा, छोरा र छोरी समान अंशियार हुन् [मुलुकी देवानी संहिता, २०७४, भाग ३ परिच्छेद १०]।\n'
                  '०२. **समान पैतृक हक**: वैवाहिक स्थितिको भेदभावबिना सन्तानको समान हक रहन्छ [नेपालको संविधान, २०७२, धारा १८ र २५]।\n'
                  '०३. **मालपोत दर्ता**: लिखित अंशबन्डा मालपोत कार्यालयबाट दाखिल खारेज गर्नुपर्छ [मुलुकी देवानी संहिता, २०७४, भाग ३ परिच्छेद १०]।',
              citations: const <String>[
                'मुलुकी देवानी संहिता, २०७४, भाग ३ परिच्छेद १० (अंशबन्डा)',
                'नेपालको संविधान, २०७२, धारा १८ र २५',
              ],
              language: 'NP',
            )
          : buildResult(
              answer:
                  'Muluki Dewani Samhita 2074 (Part 3, Ch. 10–11 — Partition):\n'
                  '01. **Equal Coparceners**: Spouses, parents, sons, and daughters share ancestral property equally [Muluki Dewani Samhita 2074, Part 3 Ch. 10].\n'
                  '02. **Non-Discrimination**: Daughters retain equal inheritance rights regardless of marital status [Constitution of Nepal 2072, Art. 18 & Art. 25].\n'
                  '03. **Malpot Registration**: Partition deeds must be written and registered at the Land Revenue Office [Muluki Dewani Samhita 2074, Part 3 Ch. 10].',
              citations: const <String>[
                'Muluki Dewani Samhita 2074, Part 3 Ch. 10 (Partition)',
                'Constitution of Nepal 2072, Art. 18 & Art. 25',
              ],
              language: 'EN',
            );
    }

    if (q.contains('company') ||
        q.contains('register') ||
        q.contains('kathmandu') ||
        q.contains('ngo') ||
        q.contains('कम्पनी') ||
        q.contains('दर्ता')) {
      return isNp
          ? buildResult(
              answer:
                  'कम्पनी ऐन, २०६३ (दफा ४–६) अन्तर्गत कम्पनी दर्ता प्रक्रिया:\n'
                  '०१. **नाम स्वीकृति**: OCR अनलाइन पोर्टलमार्फत कम्पनीको नाम स्वीकृत गराउनुपर्छ [कम्पनी ऐन, २०६३, दफा ४–६]।\n'
                  '०२. **कागजात पेश**: MOA, AOA, नागरिकता र शुल्क बुझाई दर्ता प्रमाणपत्र लिनुपर्छ [कम्पनी ऐन, २०६३, दफा ४–६]।\n'
                  '०३. **कर र वडा दर्ता**: PAN/VAT तथा स्थानीय वडा व्यवसाय दर्ता अनिवार्य छ [औद्योगिक व्यवसाय ऐन, २०७६]।',
              citations: const <String>[
                'कम्पनी ऐन, २०६३, दफा ४–६',
                'औद्योगिक व्यवसाय ऐन, २०७६',
              ],
              language: 'NP',
            )
          : buildResult(
              answer:
                  'Companies Act 2063 (Sections 4–6) registration steps in Kathmandu:\n'
                  '01. **Name Reservation**: Reserve the company name on the Office of the Company Registrar (OCR) portal [Companies Act 2063, Sections 4–6].\n'
                  '02. **Incorporation Filing**: Submit MOA, AOA, shareholder citizenship IDs, and fees [Companies Act 2063, Sections 4–6].\n'
                  '03. **PAN/VAT & Ward**: Register for PAN/VAT at Inland Revenue and ward-level municipal licensing [Industrial Enterprises Act 2076].',
              citations: const <String>[
                'Companies Act 2063, Sections 4–6',
                'Industrial Enterprises Act 2076',
              ],
              language: 'EN',
            );
    }

    if (q.contains('constitution') ||
        q.contains('fundamental') ||
        q.contains('citizenship') ||
        q.contains('samvidhan') ||
        q.contains('sambidhan') ||
        q.contains('nagarikta') ||
        q.contains('संविधान') ||
        q.contains('मौलिक हक') ||
        q.contains('नागरिकता')) {
      return isNp
          ? buildResult(
              answer:
                  'नेपालको संविधान, २०७२ (नागरिकता र मौलिक हक):\n'
                  '०१. **नागरिकता हक (भाग २)**: धारा १०–१५ ले नागरिकताको अधिकार सुनिश्चित गर्दछ [नेपालको संविधान, २०७२, धारा १०–१५]।\n'
                  '०२. **समानता र न्याय (भाग ३)**: धारा १८ (समानता), २० (न्याय) र २८ (गोपनीयता) सुरक्षित छन् [नेपालको संविधान, २०७२, धारा १८ र २८]।\n'
                  '०३. **संवैधानिक उपचार**: हक हननमा धारा ४६ र १३३ बमोजिम सर्वोच्च अदालतमा रिट लाग्दछ [नेपालको संविधान, २०७२, धारा १८ र २८]।',
              citations: const <String>[
                'नेपालको संविधान, २०७२, धारा १०–१५',
                'नेपालको संविधान, २०७२, धारा १८ र २८',
              ],
              language: 'NP',
            )
          : buildResult(
              answer:
                  'Constitution of Nepal 2072 (Citizenship & Fundamental Rights):\n'
                  '01. **Citizenship (Part 2)**: Articles 10–15 protect every Nepali citizen\'s right to citizenship [Constitution of Nepal 2072, Art. 10–15].\n'
                  '02. **Fundamental Rights (Part 3)**: Guarantees equality (Art. 18), fair justice (Art. 20), and privacy (Art. 28) [Constitution of Nepal 2072, Art. 18 & Art. 28].\n'
                  '03. **Writ Remedies**: Enforce violated rights via petitions to the Supreme or High Courts (Art. 46, 133, 144) [Constitution of Nepal 2072, Art. 18 & Art. 28].',
              citations: const <String>[
                'Constitution of Nepal 2072, Art. 10–15',
                'Constitution of Nepal 2072, Art. 18 & Art. 28',
              ],
              language: 'EN',
            );
    }

    if (q.contains('cyber') ||
        q.contains('bail') ||
        q.contains('electronic') ||
        q.contains('criminal') ||
        q.contains('apradh') ||
        q.contains('धरौटी') ||
        q.contains('साइबर')) {
      return isNp
          ? buildResult(
              answer:
                  'विद्युतीय कारोबार ऐन, २०६३ र मुलुकी फौजदारी कार्यविधि संहिता, २०७४:\n'
                  '०१. **अधिकारक्षेत्र**: अनलाइन मानहानी वा साइबर कसुर मुद्दा अधिकारप्राप्त अदालतमा दायर हुन्छ [विद्युतीय कारोबार ऐन, २०६३, दफा ४७]।\n'
                  '०२. **धरौटी मूल्याङ्कन**: कसुरको गम्भीरता, प्रमाण र फरार जोखिम हेरी धरौटी वा तारेख तय गरिन्छ [मुलुकी फौजदारी कार्यविधि संहिता, २०७४, दफा ६७–६८]।\n'
                  '०३. **कार्यविधि म्याद**: थुनछेक वा धरौटी आदेशउपर प्रचलित म्यादभित्र माथिल्लो अदालतमा समीक्षा हुन्छ [मुलुकी फौजदारी कार्यविधि संहिता, २०७४, दफा ६७–६८]।',
              citations: const <String>[
                'विद्युतीय कारोबार ऐन, २०६३, दफा ४७',
                'मुलुकी फौजदारी कार्यविधि संहिता, २०७४, दफा ६७–६८',
              ],
              language: 'NP',
            )
          : buildResult(
              answer:
                  'Electronic Transactions Act 2063 & Muluki Criminal Procedure Code 2074:\n'
                  '01. **Cyber Offence Forum**: Online defamation and cyber charges are tried by Kathmandu District or designated courts [Electronic Transactions Act 2063, Sec. 47].\n'
                  '02. **Bail Assessment**: Courts weigh sentence severity, prima facie evidence, and flight/tampering risk [Muluki Criminal Procedure Code 2074, Sec. 67–68].\n'
                  '03. **Procedural Review**: Detention and bail orders remain reviewable within statutory criminal procedure deadlines [Muluki Criminal Procedure Code 2074, Sec. 67–68].',
              citations: const <String>[
                'Electronic Transactions Act 2063, Sec. 47',
                'Muluki Criminal Procedure Code 2074, Sec. 67–68',
              ],
              language: 'EN',
            );
    }

    return isNp
        ? buildResult(
            answer:
                'तपाईंको जिज्ञासा ("$query") सम्बन्धित नेपाल कानून समीक्षा:\n'
                '०१. **मूल संहिता**: संविधान २०७२, मुलुकी देवानी संहिता २०७४ र अपराध संहिता २०७४ लागू हुन्छन् [नेपालको संविधान, २०७२]।\n'
                '०२. **प्रमाण र हदम्याद**: लिखित सम्झौता, परिचय र हदम्याद समयमै यकिन गर्नुहोस् [मुलुकी देवानी संहिता, २०७४]।\n'
                '०३. **सक्षम निकाय**: स्थानीय न्यायिक समिति वा जिल्ला अदालतमा निवेदन दिनुहोस् [मुलुकी अपराध संहिता, २०७४]।',
            citations: const <String>[
              'नेपालको संविधान, २०७२',
              'मुलुकी देवानी संहिता, २०७४',
              'मुलुकी अपराध संहिता, २०७४',
            ],
            language: 'NP',
          )
        : buildResult(
            answer:
                'Statutory review for "$query" under Nepalese law:\n'
                '01. **Governing Codes**: Constitution of Nepal 2072, Muluki Dewani Samhita 2074, and Apradh Samhita 2074 [Constitution of Nepal 2072].\n'
                '02. **Records & Limits**: Verify written contracts, IDs, and statutory limitation periods before filing [Muluki Dewani Samhita 2074].\n'
                '03. **Competent Forum**: Approach the municipal Judicial Committee or District Court [Muluki Apradh Samhita 2074].',
            citations: const <String>[
              'Constitution of Nepal 2072',
              'Muluki Dewani Samhita 2074',
              'Muluki Apradh Samhita 2074',
            ],
            language: 'EN',
          );
  }
}
