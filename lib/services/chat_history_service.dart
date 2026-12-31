import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/prompt_models.dart' show NkpPrecedentItem, parseNkpPrecedents;
import '../models/statute_citation.dart';
import '../models/statutory_takeaway.dart';
import 'backend_auth_headers.dart';
import 'backend_discovery.dart';
import 'firebase_bootstrap.dart';
import 'prompt_backend_service.dart';
import 'wakil_http_client.dart';
import 'session_service.dart';

/// Thrown when no legal backend is reachable to answer a chat query.
class LegalBackendUnavailableException implements Exception {
  const LegalBackendUnavailableException([
    this.message = 'Unable to reach the Wakil legal backend.',
  ]);

  final String message;

  @override
  String toString() => 'LegalBackendUnavailableException: $message';
}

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

  /// Transient real Gemini reasoning, tool steps, grounding flags, and NKP precedents.
  final String thinking;
  final List<String> toolSteps;
  final bool usedRag;
  final bool usedNkp;
  final List<NkpPrecedentItem> nkpPrecedents;

  final bool hasCanvasDoc;
  final String canvasDocId;
  final bool flagged;
  final String? feedback;
  final bool isStreaming;
  final DateTime createdAt;

  /// Immutable list of numbered statutory takeaways parsed from [content] (or
  /// hydrated from backend/cache metadata).
  final List<StatutoryTakeaway> takeaways;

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
    this.thinking = '',
    List<String> toolSteps = const <String>[],
    this.usedRag = false,
    this.usedNkp = false,
    List<NkpPrecedentItem> nkpPrecedents = const <NkpPrecedentItem>[],
  }) : citationDetails = List<StatuteCitationDetail>.unmodifiable(
         citationDetails,
       ),
       toolSteps = List<String>.unmodifiable(toolSteps),
       nkpPrecedents = List<NkpPrecedentItem>.unmodifiable(nkpPrecedents),
       takeaways = List<StatutoryTakeaway>.unmodifiable(
          takeaways ??
              (ChatHistoryService.normalizeSender(sender) == 'ASSISTANT'
                 ? StatutoryTakeawayParser.parse(content, citations: citations)
                  : const <StatutoryTakeaway>[]),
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
    String? thinking,
    List<String>? toolSteps,
    bool? usedRag,
    bool? usedNkp,
    List<NkpPrecedentItem>? nkpPrecedents,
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
      thinking: thinking ?? this.thinking,
      toolSteps: toolSteps ?? this.toolSteps,
      usedRag: usedRag ?? this.usedRag,
      usedNkp: usedNkp ?? this.usedNkp,
      nkpPrecedents: nkpPrecedents ?? this.nkpPrecedents,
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
      if (thinking.isNotEmpty) 'thinking': thinking,
      if (toolSteps.isNotEmpty) 'toolSteps': toolSteps,
      if (usedRag) 'usedRag': true,
      if (usedNkp) 'usedNkp': true,
      if (nkpPrecedents.isNotEmpty)
        'nkpPrecedents': nkpPrecedents.map((item) => item.toJson()).toList(),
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
      thinking: (json['thinking'] as String?) ?? '',
      toolSteps: (json['toolSteps'] is List)
          ? (json['toolSteps'] as List).map((e) => e.toString()).toList()
          : const <String>[],
      usedRag: json['usedRag'] == true,
      usedNkp: json['usedNkp'] == true,
      nkpPrecedents: parseNkpPrecedents(json['nkpPrecedents']),
    );
  }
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
  /// Optional hook notified when `/api/v1/chat` emits Hermes memory audit events.
  void Function(List<Map<String, dynamic>> events)? onMemoryEvents;

  /// Optional hook notified when the `draft_canvas_document` tool produces a Canvas doc.
  void Function(Map<String, dynamic> doc)? onCanvasDoc;

  /// Optional per-turn user/chat metadata passed to `/api/v1/chat`.
  String? activeMemoryUserId;
  String? activeMemoryChatId;
  bool activeTemporaryChat = false;
  List<Map<String, String>> pendingAttachments = const <Map<String, String>>[];

  static const String _defaultSystemPrompt =
      'You are Wakil, an AI legal intelligence assistant grounded exclusively in the Constitution of Nepal and Muluki Codes.';
  static const String _defaultFoundationModel = 'gemini-2.5-flash';
  static const double _defaultTemperature = 0.2;
  static const int _defaultMaxOutputTokens = 2048;

  static final Random _random = Random.secure();

  final FirebaseFirestore? _firestoreOverride;
  final SecureKeyValueStore _localStore;
  final ChatQueryResponder? _queryResponder;
  final String? _explicitBackendBaseUrl;
  final HttpClientFactory? _httpClientFactory;
  final bool _forceLocalFallback;
  final Duration _operationTimeout;

  /// Generous timeout for grounded `/api/v1/chat` replies, since the backend
  /// waits on retrieval plus the LLM (often 10–60 s). Kept separate from the
  /// short [_operationTimeout] used for optional Firestore sync.
  final Duration _backendRequestTimeout;

  /// Short timeout for establishing the TCP/HTTP connection to the backend.
  final Duration _backendConnectTimeout;

  static const Duration defaultBackendRequestTimeout = Duration(seconds: 120);
  static const Duration defaultBackendConnectTimeout = Duration(seconds: 3);

  final Map<String, _UserChatCache> _memoryCache = <String, _UserChatCache>{};
  final Map<String, String> _languageCache = <String, String>{};
  final Set<String> _pendingLocalThreadIds = <String>{};

  ChatHistoryService({
    this._firestoreOverride,
    SecureKeyValueStore? localStore,
    this._queryResponder,
    String? backendBaseUrl,
    this._httpClientFactory,
    this._forceLocalFallback = false,
    this._operationTimeout = const Duration(seconds: 3),
    this._backendRequestTimeout = defaultBackendRequestTimeout,
    this._backendConnectTimeout = defaultBackendConnectTimeout,
  }) : _explicitBackendBaseUrl = backendBaseUrl,
       _localStore = localStore ?? ResilientSecureStorage();

  /// True when live SSE streaming from `/api/v1/chat/stream` is available
  /// (i.e. not in local-fallback or custom `queryResponder` test mode).
  bool get canStreamFromBackend {
    final baseUrl = _backendBaseUrl?.trim();
    return !_forceLocalFallback &&
        _queryResponder == null &&
        _httpClientFactory == null &&
        baseUrl != null &&
        baseUrl.isNotEmpty;
  }

  /// Streams grounded SSE events (`meta`, `thinking`, `nkp`, `token`, `done`)
  /// from FastAPI `/api/v1/chat/stream`, retrying once after
  /// [BackendDiscovery.refresh] if connecting to the cached URL fails before
  /// emitting any event.
  Stream<PromptStreamEvent> streamBackendChat({
    required String query,
    required List<ChatMessage> history,
    required String language,
  }) async* {
    if (_explicitBackendBaseUrl?.trim().isNotEmpty != true &&
        !_forceLocalFallback &&
        (BackendDiscovery.active == null ||
            BackendDiscovery.isCoolingDown(BackendDiscovery.active!))) {
      await BackendDiscovery.discover(
        timeout: BackendDiscovery.defaultRemoteTimeout,
        scanLocalNetwork: false,
      );
    }
    final baseUrl = _backendBaseUrl?.trim();
    if (_forceLocalFallback || baseUrl == null || baseUrl.isEmpty) {
      throw LegalBackendUnavailableException(
        normalizeLanguageCode(language) == 'NP'
            ? 'वाकिल कानुनी सेवासँग सम्पर्क हुन सकेन।'
            : 'Unable to reach the Wakil legal backend.',
      );
    }
    final payload = <String, dynamic>{
      'query': query,
      'history': history
          .map(
            (msg) => <String, String>{
              'role': msg.sender == 'ASSISTANT' ? 'assistant' : 'user',
              'content': msg.content,
            },
          )
          .toList(),
      'language': normalizeLanguageCode(language),
      'use_rag': true,
      'web_search': 'auto',
      if (activeMemoryUserId != null && activeMemoryUserId!.trim().isNotEmpty)
        'user_id': activeMemoryUserId!.trim(),
      if (activeMemoryChatId != null && activeMemoryChatId!.trim().isNotEmpty)
        'chat_id': activeMemoryChatId!.trim(),
      if (activeTemporaryChat) 'temporary_chat': true,
      if (pendingAttachments.isNotEmpty) 'attachments': pendingAttachments,
    };

    var currentBase = baseUrl;
    final tried = <String>{};
    for (var attempt = 0; attempt < 3; attempt++) {
      tried.add(currentBase);
      var emittedAny = false;
      try {
        await for (final event in PromptBackendService.streamSseChat(
          baseUrl: currentBase,
          payload: payload,
          connectTimeout: _backendConnectTimeout,
          requestTimeout: _backendRequestTimeout,
          onMemoryEvents: onMemoryEvents,
          onCanvasDoc: onCanvasDoc,
        )) {
          emittedAny = true;
          yield event;
        }
        return;
      } catch (error) {
        if (emittedAny ||
            _explicitBackendBaseUrl?.trim().isNotEmpty == true ||
            !BackendDiscovery.isFailoverWorthyError(error)) {
          rethrow;
        }
        final nextBase = await BackendDiscovery.failoverFrom(
          currentBase,
          exclude: tried,
          cause: error,
        );
        if (nextBase == null || tried.contains(nextBase)) {
          rethrow;
        }
        debugPrint(
          'Wakil ChatHistoryService failing over stream $currentBase -> $nextBase ($error)',
        );
        currentBase = nextBase;
      }
    }
  }

  /// Effective backend URL: explicit override, otherwise the runtime-discovered
  /// endpoint (null in force-local-fallback/test mode).
  String? get _backendBaseUrl {
    final explicit = _explicitBackendBaseUrl?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return explicit;
    }
    if (_forceLocalFallback) {
      return null;
    }
    return PromptBackendService.defaultBackendBaseUrl();
  }

  /// Pure in-memory constructor for tests: supply [queryResponder] (or a
  /// [backendBaseUrl] on the regular constructor) to produce assistant replies.
  factory ChatHistoryService.localFallback({
    SecureKeyValueStore? localStore,
    ChatQueryResponder? queryResponder,
    String? backendBaseUrl,
    Duration operationTimeout = const Duration(seconds: 3),
    Duration backendRequestTimeout = defaultBackendRequestTimeout,
  }) {
    return ChatHistoryService(
      localStore: localStore ?? InMemoryKeyValueStore(),
      queryResponder: queryResponder,
      backendBaseUrl: backendBaseUrl,
      forceLocalFallback: true,
      operationTimeout: operationTimeout,
      backendRequestTimeout: backendRequestTimeout,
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
          final remoteIds = remoteThreads.map((t) => t.id).toSet();
          final pendingLocal = cache.threads.where(
            (t) => _pendingLocalThreadIds.contains(t.id) && !remoteIds.contains(t.id),
          );
          final sortedRemote = _sortThreads(<ChatThread>[
            ...pendingLocal,
            ...remoteThreads,
          ]);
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
  /// `createdAt` ascending.
  Future<List<ChatMessage>> loadMessages(String userId, String threadId) async {
    final safeUid = sanitizeId(userId);
    final safeChatId = sanitizeId(threadId, fallback: 'chat_default');
    final cache = await _readCache(safeUid);
    final firestore = _liveFirestore;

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
          for (final existing
              in cache.messagesByThread[safeChatId] ?? const <ChatMessage>[])
            existing.id: existing,
        };
        final remoteMessages = <ChatMessage>[];
        for (final doc in snapshot.docs) {
          final data = doc.data();
          final remote = ChatMessage.fromJson(
            <String, dynamic>{...data, 'userId': data['userId'] ?? safeUid},
            idOverride: doc.id,
            chatIdOverride: safeChatId,
          );
          final local = localById[doc.id];
          if (local == null) {
            remoteMessages.add(remote);
          } else {
            // Firestore only persists the 9 schema-locked fields per
            // firestore.rules; preserve rich local metadata so citations,
            // verbatim statute details, NKP precedents, thinking, and tool
            // steps are never wiped on reload or right after appendTurn().
            final mergedCitationDetails = remote.citationDetails.isNotEmpty
                ? remote.citationDetails
                : local.citationDetails;
            final mergedNkp = remote.nkpPrecedents.isNotEmpty
                ? remote.nkpPrecedents
                : local.nkpPrecedents;
            final mergedCitations = remote.citations.isNotEmpty
                ? remote.citations
                : local.citations;
            remoteMessages.add(
              remote.copyWith(
                citations: mergedCitations,
                takeaways: remote.takeaways.isNotEmpty
                    ? remote.takeaways
                    : local.takeaways,
                citationDetails: mergedCitationDetails,
                thinking: remote.thinking.isNotEmpty
                    ? remote.thinking
                    : local.thinking,
                toolSteps: remote.toolSteps.isNotEmpty
                    ? remote.toolSteps
                    : local.toolSteps,
                usedRag:
                    remote.usedRag ||
                    (local.usedRag && mergedCitations.isNotEmpty),
                usedNkp:
                    remote.usedNkp || (local.usedNkp && mergedNkp.isNotEmpty),
                nkpPrecedents: mergedNkp,
                feedback: remote.feedback ?? local.feedback,
              ),
            );
          }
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

    final local = cache.messagesByThread[safeChatId] ?? const <ChatMessage>[];
    return List<ChatMessage>.unmodifiable(_sortMessages(local));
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

  /// Appends a completed turn directly (e.g. from Gemini Live voice/video or
  /// Canvas extraction) without calling `/api/v1/chat`, preserving Firestore
  /// parent-existence gating and local encrypted caching.
  Future<ChatTurnResult> recordCompletedTurn(
    String userId,
    String threadId, {
    required String userText,
    required String assistantText,
    String sender = 'VOICE',
    String language = 'EN',
    List<String> citations = const <String>[],
    List<StatuteCitationDetail> citationDetails =
        const <StatuteCitationDetail>[],
    List<String> toolSteps = const <String>[],
    bool usedRag = false,
    bool usedNkp = false,
    List<NkpPrecedentItem> nkpPrecedents = const <NkpPrecedentItem>[],
    bool hasCanvasDoc = false,
    String canvasDocId = '',
  }) async {
    final safeUid = sanitizeId(userId);
    final normalizedLang = normalizeLanguageCode(language);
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
    final fallbackTitle = userText.trim().isNotEmpty
        ? userText.trim()
        : assistantText.trim();
    parentThread ??= ChatThread(
      id: safeChatId,
      userId: safeUid,
      title: clampTitle(fallbackTitle, language: normalizedLang),
      lastMessage: '',
      pinned: false,
      language: normalizedLang,
      createdAt: now,
      updatedAt: now,
    );

    final priorMessages = List<ChatMessage>.from(
      cache.messagesByThread[safeChatId] ?? const <ChatMessage>[],
    );

    DocumentReference<Map<String, dynamic>>? chatDocRef;
    if (firestore != null) {
      chatDocRef = firestore
          .collection('users')
          .doc(safeUid)
          .collection('chats')
          .doc(safeChatId);
      try {
        if (isNewParent) {
          await chatDocRef
              .set(parentThread.toFirestoreCreate())
              .timeout(_operationTimeout);
        } else {
          final existingDoc = await chatDocRef.get().timeout(_operationTimeout);
          if (!existingDoc.exists) {
            await chatDocRef
                .set(parentThread.toFirestoreCreate())
                .timeout(_operationTimeout);
          }
        }
      } catch (error) {
        debugPrint('Wakil recordCompletedTurn parent warning: $error');
      }
    }

    final cleanUser = userText.trim();
    final cleanAssistant = assistantText.trim();
    final userMsgObj = ChatMessage(
      id: _generateId('msg_u'),
      userId: safeUid,
      chatId: safeChatId,
      sender: safeSender,
      content: clampContent(cleanUser.isNotEmpty ? cleanUser : 'Voice inquiry'),
      citations: const <String>[],
      hasCanvasDoc: false,
      canvasDocId: '',
      flagged: false,
      createdAt: now,
    );
    final assistantCreatedAt = now.add(const Duration(milliseconds: 1));
    final clampedCitations = clampCitations(citations);
    final assistantMsgObj = ChatMessage(
      id: _generateId('msg_a'),
      userId: safeUid,
      chatId: safeChatId,
      sender: 'ASSISTANT',
      content: clampContent(
        cleanAssistant.isNotEmpty ? cleanAssistant : 'Completed.',
      ),
      citations: clampedCitations,
      citationDetails: citationDetails,
      toolSteps: toolSteps,
      usedRag: usedRag,
      usedNkp: usedNkp,
      nkpPrecedents: nkpPrecedents,
      hasCanvasDoc: hasCanvasDoc,
      canvasDocId: hasCanvasDoc ? clampCanvasDocId(canvasDocId) : '',
      flagged: false,
      createdAt: assistantCreatedAt,
    );

    if (chatDocRef != null) {
      try {
        if (cleanUser.isNotEmpty) {
          await chatDocRef
              .collection('messages')
              .doc(userMsgObj.id)
              .set(userMsgObj.toFirestoreCreate())
              .timeout(_operationTimeout);
        }
        if (cleanAssistant.isNotEmpty) {
          await chatDocRef
              .collection('messages')
              .doc(assistantMsgObj.id)
              .set(assistantMsgObj.toFirestoreCreate())
              .timeout(_operationTimeout);
        }
      } catch (error) {
        debugPrint('Wakil recordCompletedTurn message warning: $error');
      }
    }

    final isDefaultTitle =
        parentThread.title == 'New Legal Inquiry' ||
        parentThread.title == 'नयाँ कानुनी जिज्ञासा';
    final updatedThread = parentThread.copyWith(
      title: isDefaultTitle
          ? clampTitle(fallbackTitle, language: normalizedLang)
          : parentThread.title,
      lastMessage: clampLastMessage(
        cleanAssistant.isNotEmpty ? cleanAssistant : cleanUser,
      ),
      language: normalizedLang,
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
        debugPrint('Wakil recordCompletedTurn thread update warning: $error');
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
      if (cleanUser.isNotEmpty) userMsgObj,
      if (cleanAssistant.isNotEmpty) assistantMsgObj,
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

  /// Appends a user message and assistant response turn to [threadId],
  /// enforcing the Firestore parent-existence gate before writing child
  /// message documents.
  Future<ChatTurnResult> appendTurn(
    String userId,
    String threadId,
    String userMessage, {
    String? assistantResponse,
    List<String>? citations,
    List<StatutoryTakeaway>? takeaways,
    List<StatuteCitationDetail> citationDetails =
        const <StatuteCitationDetail>[],
    String thinking = '',
    List<String> toolSteps = const <String>[],
    bool usedRag = false,
    bool usedNkp = false,
    List<NkpPrecedentItem> nkpPrecedents = const <NkpPrecedentItem>[],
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

    final priorMessages = List<ChatMessage>.from(
      cache.messagesByThread[safeChatId] ?? const <ChatMessage>[],
    );

    // Resolve the assistant reply BEFORE persisting any messages so that a
    // failed backend request never leaves an orphaned user turn on disk.
    final ({
      String answer,
      List<String> citations,
      String language,
      List<StatutoryTakeaway> takeaways,
      List<StatuteCitationDetail> citationDetails,
      String thinking,
      List<String> toolSteps,
      bool usedRag,
      bool usedNkp,
      List<NkpPrecedentItem> nkpPrecedents,
    })
    reply;
    if (assistantResponse != null && assistantResponse.trim().isNotEmpty) {
      final cleanAnswer = assistantResponse.trim();
      final cleanCitations = clampCitations(citations);
      final hasCanvasTag =
          cleanAnswer.toLowerCase().contains('<canvas-doc') ||
          cleanAnswer.toLowerCase().contains('</canvas-doc');
      final resolvedTakeaways = hasCanvasTag
          ? const <StatutoryTakeaway>[]
          : (takeaways != null && takeaways.isNotEmpty
                ? takeaways
                : StatutoryTakeawayParser.parse(
                    cleanAnswer,
                    citations: cleanCitations,
                  ));
      reply = (
        answer: cleanAnswer,
        citations: cleanCitations,
        language: normalizedLang,
        takeaways: resolvedTakeaways,
        citationDetails: citationDetails,
        thinking: thinking.trim(),
        toolSteps: toolSteps,
        usedRag: usedRag && cleanCitations.isNotEmpty,
        usedNkp: usedNkp && nkpPrecedents.isNotEmpty,
        nkpPrecedents: nkpPrecedents,
      );
    } else {
      reply = await _generateAssistantReply(
        query: cleanUserContent,
        history: priorMessages,
        language: normalizedLang,
      );
    }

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
        debugPrint('Wakil ChatHistoryService user message write warning: $error');
      }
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
    final assistantMsgObj = ChatMessage(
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
      thinking: reply.thinking,
      toolSteps: reply.toolSteps,
      usedRag: reply.usedRag,
      usedNkp: reply.usedNkp,
      nkpPrecedents: reply.nkpPrecedents,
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
    _pendingLocalThreadIds.remove(safeChatId);

    return ChatTurnResult(
      thread: updatedThread,
      userMessage: userMsgObj,
      assistantMessage: assistantMsgObj,
    );
  }

  /// Generates a stable unique chat thread identifier for instant optimistic
  /// creation before the first backend reply completes.
  String generateChatId() => _generateId('chat');

  /// Immediately ensures [threadId] exists in the local encrypted cache so a
  /// newly submitted conversation appears in Recent right away (title starts
  /// as the user's prompt and can be renamed or refined later).
  Future<ChatThread> ensureThread(
    String userId, {
    required String threadId,
    required String initialTitle,
    String lastMessage = '',
    String language = 'EN',
  }) async {
    final safeUid = sanitizeId(userId);
    final safeChatId = sanitizeId(threadId, fallback: _generateId('chat'));
    final normalizedLang = normalizeLanguageCode(language);
    final cache = await _readCache(safeUid);
    for (final existing in cache.threads) {
      if (existing.id == safeChatId) {
        return existing;
      }
    }
    final now = DateTime.now().toUtc();
    final thread = ChatThread(
      id: safeChatId,
      userId: safeUid,
      title: clampTitle(initialTitle, language: normalizedLang),
      lastMessage: clampLastMessage(lastMessage),
      pinned: false,
      language: normalizedLang,
      createdAt: now,
      updatedAt: now,
    );
    _pendingLocalThreadIds.add(safeChatId);
    final updatedThreads = <ChatThread>[
      thread,
      ...cache.threads.where((t) => t.id != safeChatId),
    ];
    await _writeCache(
      safeUid,
      _UserChatCache(
        threads: updatedThreads,
        messagesByThread: Map<String, List<ChatMessage>>.from(
          cache.messagesByThread,
        ),
      ),
    );
    final firestore = _liveFirestore;
    if (firestore != null) {
      unawaited(
        firestore
            .collection('users')
            .doc(safeUid)
            .collection('chats')
            .doc(safeChatId)
            .set(thread.toFirestoreCreate())
            .timeout(_operationTimeout)
            .then((_) => _pendingLocalThreadIds.remove(safeChatId))
            .catchError((Object error) {
              debugPrint('Wakil ensureThread parent warning: $error');
              return false;
            }),
      );
    }
    return thread;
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
      String thinking,
      List<String> toolSteps,
      bool usedRag,
      bool usedNkp,
      List<NkpPrecedentItem> nkpPrecedents,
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
        final cleanAnswer = custom.answer.trim();
        if (cleanAnswer.isNotEmpty) {
          final cleanCitations = clampCitations(custom.citations);
          return (
            answer: cleanAnswer,
            citations: cleanCitations,
            language: normalizeLanguageCode(custom.language),
            takeaways: StatutoryTakeawayParser.parse(
              cleanAnswer,
              citations: cleanCitations,
            ),
            citationDetails: const <StatuteCitationDetail>[],
            thinking: '',
            toolSteps: const <String>[],
            usedRag: false,
            usedNkp: false,
            nkpPrecedents: const <NkpPrecedentItem>[],
          );
        }
      } catch (error) {
        debugPrint('Wakil ChatHistoryService queryResponder failed: $error');
      }
      throw const LegalBackendUnavailableException(
        'The configured legal query responder did not return an answer.',
      );
    }

    final baseUrl = _backendBaseUrl?.trim();
    if (!_forceLocalFallback && baseUrl != null && baseUrl.isNotEmpty) {
      var currentBase = baseUrl;
      final tried = <String>{};
      for (var attempt = 0; attempt < 3; attempt++) {
        tried.add(currentBase);
        final remote = await _callBackendChat(
          baseUrl: currentBase,
          query: query,
          history: history,
          language: normalizedLang,
        );
        if (remote != null) {
          return remote;
        }
        if (_explicitBackendBaseUrl?.trim().isNotEmpty == true) {
          break;
        }
        final nextBase = await BackendDiscovery.failoverFrom(
          currentBase,
          exclude: tried,
        );
        if (nextBase == null || tried.contains(nextBase)) {
          break;
        }
        debugPrint(
          'Wakil ChatHistoryService failing over $currentBase -> $nextBase',
        );
        currentBase = nextBase;
      }
    }

    throw LegalBackendUnavailableException(
      normalizedLang == 'NP'
          ? 'वाकिल कानुनी सेवासँग सम्पर्क हुन सकेन।'
          : 'Unable to reach the Wakil legal backend at ${baseUrl ?? 'no configured endpoint'}.',
    );
  }

  Future<
    ({
      String answer,
      List<String> citations,
      String language,
      List<StatutoryTakeaway> takeaways,
      List<StatuteCitationDetail> citationDetails,
      String thinking,
      List<String> toolSteps,
      bool usedRag,
      bool usedNkp,
      List<NkpPrecedentItem> nkpPrecedents,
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
        (_httpClientFactory != null
            ? (_httpClientFactory()..connectionTimeout = _backendConnectTimeout)
            : WakilHttpClient.instance(connectionTimeout: _backendConnectTimeout));
    try {
      final request = await client
          .postUrl(uri)
          .timeout(_backendConnectTimeout);
      request.headers.contentType = ContentType.json;
      await BackendAuthHeaders.applyTo(request.headers);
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
        if (activeMemoryUserId != null && activeMemoryUserId!.trim().isNotEmpty)
          'user_id': activeMemoryUserId!.trim(),
        if (activeMemoryChatId != null && activeMemoryChatId!.trim().isNotEmpty)
          'chat_id': activeMemoryChatId!.trim(),
        if (activeTemporaryChat) 'temporary_chat': true,
        if (pendingAttachments.isNotEmpty) 'attachments': pendingAttachments,
      });
      // `request.headers.contentType` is already set above; assigning
      // `request.encoding` here throws "IOSink encoding is not mutable" and
      // would make every chat turn fail before reaching the backend.
      request.add(utf8.encode(payloadJson));

      final response = await request.close().timeout(_backendRequestTimeout);
      if (response.statusCode != HttpStatus.ok) {
        debugPrint(
          'Wakil ChatHistoryService backend chat HTTP ${response.statusCode} '
          'from $uri',
        );
        return null;
      }

      final rawBody = await response
          .transform(utf8.decoder)
          .join()
          .timeout(_backendRequestTimeout);
      final decoded = jsonDecode(rawBody);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }

      final answer = (decoded['answer'] as String? ?? '').trim();
      if (answer.isEmpty) {
        return null;
      }

      final memEventsRaw = decoded['memory_events'];
      if (memEventsRaw is List && memEventsRaw.isNotEmpty) {
        final events = memEventsRaw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(growable: false);
        if (events.isNotEmpty) {
          onMemoryEvents?.call(events);
        }
      }

      final responseLang = normalizeLanguageCode(
        decoded['language'] as String? ?? language,
      );
      final citationsRaw = decoded['citations'];
      final extractedCitations = <String>[];
      final seenCitations = <String>{};
      if (citationsRaw is List) {
        for (final entry in citationsRaw) {
          String label = '';
          if (entry is Map<String, dynamic>) {
            label =
                (entry['citation_label'] as String? ??
                        entry['act_name'] as String? ??
                        entry['doc_id'] as String? ??
                        '')
                    .trim();
          } else if (entry is String) {
            label = entry.trim();
          }
          if (label.isNotEmpty && seenCitations.add(label)) {
            extractedCitations.add(label);
          }
        }
      }

      final clampedCitations = clampCitations(extractedCitations);
      final hasCanvasTag =
          answer.toLowerCase().contains('<canvas-doc') ||
          answer.toLowerCase().contains('</canvas-doc');
      final jsonTakeaways = hasCanvasTag
          ? const <StatutoryTakeaway>[]
          : StatutoryTakeawayParser.fromJsonList(
              decoded['takeaways'],
              citations: clampedCitations,
            );
      final inlineTakeaways = hasCanvasTag
          ? const <StatutoryTakeaway>[]
          : StatutoryTakeawayParser.parse(
              answer,
              citations: clampedCitations,
            );
      final resolvedTakeaways = hasCanvasTag
          ? const <StatutoryTakeaway>[]
          : (jsonTakeaways.isNotEmpty ? jsonTakeaways : inlineTakeaways);
      var resolvedAnswer = answer;
      if (!hasCanvasTag &&
          jsonTakeaways.isNotEmpty &&
          inlineTakeaways.isEmpty) {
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

      final parsedNkp = parseNkpPrecedents(decoded['nkp_precedents']);
      final parsedSteps = (decoded['tool_steps'] is List)
          ? (decoded['tool_steps'] as List).map((e) => e.toString()).toList()
          : const <String>[];
      return (
        answer: resolvedAnswer,
        citations: clampedCitations,
        language: responseLang,
        takeaways: resolvedTakeaways,
        citationDetails: parseStatuteCitationDetails(citationsRaw),
        thinking: ((decoded['thinking'] as String?) ?? '').trim(),
        toolSteps: parsedSteps,
        usedRag: decoded['used_rag'] == true && clampedCitations.isNotEmpty,
        usedNkp: decoded['used_nkp'] == true && parsedNkp.isNotEmpty,
        nkpPrecedents: parsedNkp,
      );
    } catch (error) {
      debugPrint(
        'Wakil ChatHistoryService backend chat request failed ($uri): $error',
      );
      return null;
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }
}
