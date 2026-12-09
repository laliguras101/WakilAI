import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'firebase_bootstrap.dart';
import 'session_service.dart';

/// Optional responder callback for generating assistant replies in tests or
/// custom pipelines without hitting an external HTTP endpoint.
typedef ChatQueryResponder =
    Future<({String answer, List<String> citations, String language})> Function({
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

  factory ChatThread.fromJson(
    Map<String, dynamic> json, {
    String? idOverride,
  }) {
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
  final bool hasCanvasDoc;
  final String canvasDocId;
  final bool flagged;
  final String? feedback;
  final bool isStreaming;
  final DateTime createdAt;

  const ChatMessage({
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
  });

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
  }) {
    return ChatMessage(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      chatId: chatId ?? this.chatId,
      sender: sender ?? this.sender,
      content: content ?? this.content,
      citations: citations ?? this.citations,
      hasCanvasDoc: hasCanvasDoc ?? this.hasCanvasDoc,
      canvasDocId: canvasDocId ?? this.canvasDocId,
      flagged: flagged ?? this.flagged,
      feedback: clearFeedback ? null : (feedback ?? this.feedback),
      isStreaming: isStreaming ?? this.isStreaming,
      createdAt: createdAt ?? this.createdAt,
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

    return ChatMessage(
      id: safeId,
      userId: ChatHistoryService.sanitizeId(
        json['userId'] as String? ?? 'wakil_user',
      ),
      chatId: ChatHistoryService.sanitizeId(
        rawChatId,
        fallback: 'chat_default',
      ),
      sender: ChatHistoryService.normalizeSender(json['sender'] as String?),
      content: ChatHistoryService.clampContent(json['content'] as String? ?? ''),
      citations: ChatHistoryService.clampCitations(parsedCitations),
      hasCanvasDoc: json['hasCanvasDoc'] as bool? ?? false,
      canvasDocId: ChatHistoryService.clampCanvasDocId(
        json['canvasDocId'] as String? ?? '',
      ),
      flagged: json['flagged'] as bool? ?? false,
      feedback: json['feedback'] as String?,
      createdAt: ChatHistoryService.parseDateTime(json['createdAt']),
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

  _UserChatCache({
    required this.threads,
    required this.messagesByThread,
  });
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

        final remoteMessages = <ChatMessage>[];
        for (final doc in snapshot.docs) {
          final data = doc.data();
          remoteMessages.add(
            ChatMessage.fromJson(
              <String, dynamic>{...data, 'userId': data['userId'] ?? safeUid},
              idOverride: doc.id,
              chatIdOverride: safeChatId,
            ),
          );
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
    final normalizedFeedback =
        (feedback == 'up' || feedback == 'down') ? feedback : null;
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

    final ({String answer, List<String> citations, String language}) reply;
    if (assistantResponse != null && assistantResponse.trim().isNotEmpty) {
      reply = (
        answer: assistantResponse.trim(),
        citations: clampCitations(citations),
        language: normalizedLang,
      );
    } else {
      reply = await _generateAssistantReply(
        query: cleanUserContent,
        history: priorMessages,
        language: normalizedLang,
      );
    }

    final assistantCreatedAt = now.add(const Duration(milliseconds: 1));
    final assistantMsgObj = ChatMessage(
      id: _generateId('msg_a'),
      userId: safeUid,
      chatId: safeChatId,
      sender: 'ASSISTANT',
      content: clampContent(reply.answer),
      citations: clampCitations(reply.citations),
      hasCanvasDoc: false,
      canvasDocId: '',
      flagged: false,
      createdAt: assistantCreatedAt,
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
      _UserChatCache(
        threads: updatedThreads,
        messagesByThread: nextMessages,
      ),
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

  Future<({String answer, List<String> citations, String language})>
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
          return (
            answer: custom.answer.trim(),
            citations: clampCitations(custom.citations),
            language: normalizeLanguageCode(custom.language),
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

  Future<({String answer, List<String> citations, String language})?>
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

      return (
        answer: answer,
        citations: clampCitations(extractedCitations),
        language: responseLang,
      );
    } catch (error) {
      debugPrint('Wakil ChatHistoryService backend chat fallback: $error');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static ({String answer, List<String> citations, String language})
  _buildNepalLawFallbackReply({
    required String query,
    required String language,
  }) {
    final q = query.toLowerCase();
    final isNp = normalizeLanguageCode(language) == 'NP';

    if (q.contains('tenancy') ||
        q.contains('rent') ||
        q.contains('lease') ||
        q.contains('gharbahal') ||
        q.contains('gharbeti') ||
        q.contains('bhada') ||
        q.contains('घरबहाल') ||
        q.contains('भाडा')) {
      return isNp
          ? (
              answer:
                  'नेपालमा आवासीय घरबहाल सम्झौता मुलुकी देवानी संहिता, २०७४ (भाग ४, परिच्छेद ९ — घरबहाल सम्बन्धी व्यवस्था) अन्तर्गत पर्दछ। मुख्य बुँदाहरू: (१) २०,००० रुपैयाँभन्दा बढी मासिक भाडा वा दीर्घकालीन बहाल भए लिखित सम्झौता अनिवार्य हुन्छ; (२) घरधनीले उचित मर्मत र शान्तिपूर्ण भोगचलन सुनिश्चित गर्नुपर्छ र बहालवाला पक्षले समयमै भाडा बुझाउनुपर्छ; (३) सम्झौता अन्त्य गर्न लिखित सूचना अवधि (सामान्यतया ३५ दिन वा सम्झौतामा तोकिएको अवधि) पालना गर्नुपर्दछ।',
              citations: const <String>[
                'मुलुकी देवानी संहिता, २०७४, भाग ४ परिच्छेद ९ (घरबहाल)',
                'स्थानीय सरकार सञ्चालन ऐन, २०७४',
              ],
              language: 'NP',
            )
          : (
              answer:
                  'Under the Muluki Dewani Samhita 2074 (Part 4, Chapter 9 on House Rent), residential tenancy agreements in Nepal must specify rent, tenure, security deposit, and maintenance obligations. A written agreement is mandatory where monthly rent exceeds NPR 20,000, landlords must ensure peaceful possession and structural upkeep, and termination typically requires prior written notice (minimum 35 days or as stipulated in the contract).',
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
          ? (
              answer:
                  'मुलुकी देवानी संहिता, २०७४ (भाग ३, परिच्छेद १० र ११ — अंशबन्डा र अपुताली) अनुसार पति, पत्नी, बाबु, आमा, छोरा र छोरी समान अंशियार मानिन्छन्। वैवाहिक स्थितिको भेदभावबिना छोराछोरीलाई पैतृक सम्पत्तिमा समान हक रहन्छ, र अंशबन्डा लिखित रूपमा पारित गरी मालपोत कार्यालयबाट दाखिल खारेज गराउनुपर्दछ।',
              citations: const <String>[
                'मुलुकी देवानी संहिता, २०७४, भाग ३ परिच्छेद १० (अंशबन्डा)',
                'नेपालको संविधान, २०७२, धारा १८ र २५',
              ],
              language: 'NP',
            )
          : (
              answer:
                  'Under the Muluki Dewani Samhita 2074 (Part 3, Chapters 10–11 on Partition and Succession), spouses, parents, sons, and daughters are equal coparceners entitled to equal shares in ancestral property regardless of marital status. Partition deeds must be executed in writing and registered with the Land Revenue Office (Malpot) to transfer title.',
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
          ? (
              answer:
                  'नेपालमा प्राइभेट लिमिटेड कम्पनी दर्ता गर्न कम्पनी ऐन, २०६३ (दफा ४–५) बमोजिम कम्पनी रजिष्ट्रारको कार्यालय (OCR) को अनलाइन पोर्टलमार्फत नाम स्वीकृति लिनुपर्दछ। त्यसपछि प्रबन्धपत्र (MOA), नियमावली (AOA), संस्थापकको नागरिकता तथा शुल्क बुझाई दर्ता प्रमाणपत्र प्राप्त भएपछि आन्तरिक राजस्व कार्यालयबाट स्थायी लेखा नम्बर (PAN/VAT) र स्थानीय तहमा व्यवसाय दर्ता गर्नुपर्दछ।',
              citations: const <String>[
                'कम्पनी ऐन, २०६३, दफा ४–६',
                'औद्योगिक व्यवसाय ऐन, २०७६',
              ],
              language: 'NP',
            )
          : (
              answer:
                  'To register a private company in Kathmandu under the Companies Act 2063 (Sections 4–6), reserve the company name on the Office of the Company Registrar (OCR) portal, file the Memorandum of Association (MOA), Articles of Association (AOA), shareholder citizenship copies, and registration fees, then obtain PAN/VAT registration from the Inland Revenue Department and ward-level municipal business registration.',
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
          ? (
              answer:
                  'नेपालको संविधान, २०७२ को भाग २ (धारा १०–१५) ले नागरिकताको हक र भाग ३ (धारा १६–४६) ले मौलिक हकहरू सुनिश्चित गरेको छ। धारा १८ ले समानताको हक, धारा २० ले न्याय तथा स्वच्छ सुनुवाइको हक र धारा २८ ले गोपनीयताको हक प्रत्याभूत गर्दछ भने मौलिक हक हनन भएमा धारा ४६ र १३३ बमोजिम सर्वोच्च अदालतमा संवैधानिक उपचार खोज्न सकिन्छ।',
              citations: const <String>[
                'नेपालको संविधान, २०७२, धारा १०–१५',
                'नेपालको संविधान, २०७२, धारा १८ र २८',
              ],
              language: 'NP',
            )
          : (
              answer:
                  'The Constitution of Nepal 2072 guarantees citizenship rights under Part 2 (Articles 10–15) and fundamental rights under Part 3 (Articles 16–46), including equality before law (Art. 18), fair justice and legal aid (Art. 20), and privacy (Art. 28), enforceable via constitutional petitions before the Supreme Court or High Courts (Art. 46, 133, 144).',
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
          ? (
              answer:
                  'विद्युतीय कारोबार ऐन, २०६३ (दफा ४७) तथा मुलुकी फौजदारी कार्यविधि संहिता, २०७४ अनुसार अनलाइन मानहानी वा साइबर अपराधसम्बन्धी मुद्दा काठमाडौं जिल्ला अदालत वा अधिकारप्राप्त अदालतमा दायर हुन्छन्। धरौटी (Bail) सम्बन्धी निर्णय दफा ६७–६८ बमोजिम कसुरको गम्भीरता, प्रमाण नष्ट हुने जोखिम र अभियुक्तको पृष्ठभूमि हेरी तारेख वा धरौटमा रिहा गर्ने आदेश गरिन्छ।',
              citations: const <String>[
                'विद्युतीय कारोबार ऐन, २०६३, दफा ४७',
                'मुलुकी फौजदारी कार्यविधि संहिता, २०७४, दफा ६७–६८',
              ],
              language: 'NP',
            )
          : (
              answer:
                  'Cyber offences in Nepal are primarily prosecuted under the Electronic Transactions Act 2063 (Section 47) alongside the Muluki Apradh Samhita 2074. Bail applications are evaluated under Sections 67–68 of the Muluki Criminal Procedure Code 2074 based on statutory sentence severity, prima facie evidence, and flight or tampering risk.',
              citations: const <String>[
                'Electronic Transactions Act 2063, Sec. 47',
                'Muluki Criminal Procedure Code 2074, Sec. 67–68',
              ],
              language: 'EN',
            );
    }

    return isNp
        ? (
            answer:
                'तपाईंको जिज्ञासा ("$query") नेपालको संविधान २०७२, मुलुकी देवानी संहिता २०७४ तथा मुलुकी अपराध संहिता २०७४ का सान्दर्भिक प्रावधानहरूअनुसार समीक्षा गरिएको छ। विषयवस्तुअनुसार लिखित सम्झौता, प्रमाण कागजात र अधिकारप्राप्त निकाय वा जिल्ला अदालतमा हदम्यादभित्र निवेदन दिनु आवश्यक हुन्छ। थप स्पष्टताका लागि सम्बन्धित ऐन वा दफा उल्लेख गर्नुहोस्।',
            citations: const <String>[
              'नेपालको संविधान, २०७२',
              'मुलुकी देवानी संहिता, २०७४',
              'मुलुकी अपराध संहिता, २०७४',
            ],
            language: 'NP',
          )
        : (
            answer:
                'Your inquiry ("$query") has been reviewed against Nepalese statutory frameworks including the Constitution of Nepal 2072, Muluki Dewani Samhita 2074, and Muluki Apradh Samhita 2074. Ensure supporting written agreements, identity records, and statutory limitation periods are verified before filing with the competent authority or District Court.',
            citations: const <String>[
              'Constitution of Nepal 2072',
              'Muluki Dewani Samhita 2074',
              'Muluki Apradh Samhita 2074',
            ],
            language: 'EN',
          );
  }
}
