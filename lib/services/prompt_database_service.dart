import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/prompt_models.dart';
import 'firebase_bootstrap.dart';
import 'session_service.dart';

/// Offline-first persistence layer for `US-17` floating prompt drafts, prompt
/// history, chat sessions, and conversation turns.
///
/// Mirrors records to Cloud Firestore under `/users/{userId}/chats/{chatId}`
/// and `/users/{userId}/chats/{chatId}/messages/{messageId}` when
/// [FirebaseBootstrap.firestoreOrNull] is live, while maintaining full offline
/// durability via [SecureKeyValueStore] (`ResilientSecureStorage` in production,
/// injectable [InMemoryKeyValueStore] for hermetic tests).
class PromptDatabaseService {
  /// Default maximum number of saved prompt history queries per user.
  static const int defaultMaxHistoryEntries = 25;

  /// Default timeout applied to optional Firestore network sync calls.
  static const Duration defaultFirestoreTimeout = Duration(seconds: 3);

  static const String _draftPrefix = 'wakil.prompt.draft';
  static const String _historyPrefix = 'wakil.prompt.history';
  static const String _sessionsPrefix = 'wakil.prompt.sessions';
  static const String _messagesPrefix = 'wakil.prompt.messages';

  final SecureKeyValueStore _store;
  final FirebaseFirestore? Function() _firestoreProvider;
  final String _defaultUserId;

  /// Timeout applied to optional Firestore network sync calls.
  final Duration firestoreTimeout;

  /// Creates a [PromptDatabaseService].
  PromptDatabaseService({
    SecureKeyValueStore? store,
    FirebaseFirestore? Function()? firestoreProvider,
    String defaultUserId = 'local_citizen_user',
    this.firestoreTimeout = defaultFirestoreTimeout,
  })  : _store = store ?? ResilientSecureStorage(),
        _firestoreProvider =
            firestoreProvider ?? (() => FirebaseBootstrap.firestoreOrNull()),
        _defaultUserId =
            defaultUserId.trim().isEmpty ? 'local_citizen_user' : defaultUserId;

  /// Whether secure storage fell back to in-memory persistence (e.g. tests).
  bool get isUsingMemoryFallback =>
      _store is ResilientSecureStorage && _store.isUsingMemoryFallback;

  /// Whether a live Firestore instance is currently available for sync.
  bool get isFirestoreLive => _safeFirestore() != null;

  String _resolveUserId(String? userId) {
    final trimmed = (userId ?? '').trim();
    return trimmed.isEmpty ? _defaultUserId : trimmed;
  }

  String _draftKey(String userId) => '$_draftPrefix.$userId';

  String _historyKey(String userId) => '$_historyPrefix.$userId';

  String _sessionsKey(String userId) => '$_sessionsPrefix.$userId';

  String _messagesKey(String userId, String chatId) =>
      '$_messagesPrefix.$userId.$chatId';

  FirebaseFirestore? _safeFirestore() {
    try {
      return _firestoreProvider();
    } catch (error) {
      debugPrint(
        'Wakil PromptDatabaseService Firestore lookup unavailable: $error',
      );
      return null;
    }
  }

  /// Persists the active prompt bar [draft] for [userId].
  ///
  /// When [draft] is empty, clears any stored draft so subsequent reloads do
  /// not restore blank strings.
  Future<void> saveDraft(String draft, {String? userId}) async {
    final uid = _resolveUserId(userId);
    if (draft.isEmpty) {
      await _store.delete(_draftKey(uid));
      return;
    }
    await _store.write(_draftKey(uid), draft);
  }

  /// Restores the last persisted prompt bar draft for [userId], or `null` if
  /// none is stored.
  Future<String?> loadDraft({String? userId}) async {
    final uid = _resolveUserId(userId);
    final raw = await _store.read(_draftKey(uid));
    if (raw == null || raw.isEmpty) {
      return null;
    }
    return raw;
  }

  /// Clears any saved prompt bar draft for [userId].
  Future<void> clearDraft({String? userId}) async {
    final uid = _resolveUserId(userId);
    await _store.delete(_draftKey(uid));
  }

  /// Persists the ordered list of recent [prompts] for [userId].
  Future<void> savePromptHistory(
    List<String> prompts, {
    String? userId,
    int maxEntries = defaultMaxHistoryEntries,
  }) async {
    final uid = _resolveUserId(userId);
    final seen = <String>{};
    final normalized = <String>[];
    for (final entry in prompts) {
      final clean = entry.trim();
      if (clean.isEmpty || !seen.add(clean)) {
        continue;
      }
      normalized.add(clean);
      if (normalized.length >= maxEntries) {
        break;
      }
    }
    await _store.write(_historyKey(uid), jsonEncode(normalized));
  }

  /// Prepends [prompt] to the user's prompt history, deduplicating and capping
  /// at [maxEntries].
  Future<void> addPromptToHistory(
    String prompt, {
    String? userId,
    int maxEntries = defaultMaxHistoryEntries,
  }) async {
    final clean = prompt.trim();
    if (clean.isEmpty) {
      return;
    }
    final existing = await loadPromptHistory(userId: userId);
    final updated = <String>[clean, ...existing.where((item) => item != clean)];
    await savePromptHistory(
      updated,
      userId: userId,
      maxEntries: maxEntries,
    );
  }

  /// Restores the recent prompt history list for [userId].
  Future<List<String>> loadPromptHistory({String? userId}) async {
    final uid = _resolveUserId(userId);
    final raw = await _store.read(_historyKey(uid));
    if (raw == null || raw.isEmpty) {
      return const <String>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <String>[];
      }
      return List<String>.unmodifiable(
        decoded
            .whereType<String>()
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty),
      );
    } catch (_) {
      return const <String>[];
    }
  }

  /// Creates or updates a [PromptChatSessionRecord] locally and mirrors it to
  /// Firestore `/users/{userId}/chats/{chatId}` when live.
  Future<void> upsertSession(PromptChatSessionRecord session) async {
    final uid = _resolveUserId(session.userId);
    final normalizedSession = session.userId == uid
        ? session
        : session.copyWith(userId: uid);

    final sessions = List<PromptChatSessionRecord>.from(
      await _readLocalSessions(uid),
    );
    final existingIndex =
        sessions.indexWhere((item) => item.id == normalizedSession.id);
    if (existingIndex >= 0) {
      sessions[existingIndex] = normalizedSession;
    } else {
      sessions.add(normalizedSession);
    }
    _sortSessionsDescending(sessions);
    await _writeLocalSessions(uid, sessions);

    final firestore = _safeFirestore();
    if (firestore != null && normalizedSession.id.isNotEmpty) {
      try {
        await firestore
            .collection('users')
            .doc(uid)
            .collection('chats')
            .doc(normalizedSession.id)
            .set(normalizedSession.toFirestoreMap(), SetOptions(merge: true))
            .timeout(firestoreTimeout);
      } catch (error) {
        debugPrint(
          'Wakil PromptDatabaseService Firestore upsertSession fallback: $error',
        );
      }
    }
  }

  /// Returns all persisted chat sessions for [userId], ordered newest first.
  Future<List<PromptChatSessionRecord>> getSessions({String? userId}) async {
    final uid = _resolveUserId(userId);
    final byId = <String, PromptChatSessionRecord>{
      for (final session in await _readLocalSessions(uid)) session.id: session,
    };

    final firestore = _safeFirestore();
    if (firestore != null) {
      try {
        final snapshot = await firestore
            .collection('users')
            .doc(uid)
            .collection('chats')
            .get()
            .timeout(firestoreTimeout);
        for (final doc in snapshot.docs) {
          final remote = PromptChatSessionRecord.fromJson(
            _normalizeFirestoreMap(doc.data()),
            id: doc.id,
          );
          final local = byId[remote.id];
          if (local == null || remote.updatedAt.isAfter(local.updatedAt)) {
            byId[remote.id] = remote;
          }
        }
        final merged = byId.values.toList();
        _sortSessionsDescending(merged);
        await _writeLocalSessions(uid, merged);
        return List<PromptChatSessionRecord>.unmodifiable(merged);
      } catch (error) {
        debugPrint(
          'Wakil PromptDatabaseService Firestore getSessions fallback: $error',
        );
      }
    }

    final result = byId.values.toList();
    _sortSessionsDescending(result);
    return List<PromptChatSessionRecord>.unmodifiable(result);
  }

  /// Deletes a chat session and its locally cached messages for [userId].
  Future<void> deleteSession(String chatId, {String? userId}) async {
    final uid = _resolveUserId(userId);
    final sessions = List<PromptChatSessionRecord>.from(
      await _readLocalSessions(uid),
    )..removeWhere((item) => item.id == chatId);
    await _writeLocalSessions(uid, sessions);
    await _store.delete(_messagesKey(uid, chatId));

    final firestore = _safeFirestore();
    if (firestore != null && chatId.isNotEmpty) {
      try {
        await firestore
            .collection('users')
            .doc(uid)
            .collection('chats')
            .doc(chatId)
            .delete()
            .timeout(firestoreTimeout);
      } catch (error) {
        debugPrint(
          'Wakil PromptDatabaseService Firestore deleteSession fallback: $error',
        );
      }
    }
  }

  /// Updates user feedback (`'up'`, `'down'`, or `null`) on [messageId] and
  /// mirrors `flagged` (`feedback == 'down'`) to Firestore when live.
  Future<void> updateMessageFeedback(
    String chatId,
    String messageId,
    String? feedback, {
    String? userId,
  }) async {
    final uid = _resolveUserId(userId);
    final normalizedFeedback =
        (feedback == 'up' || feedback == 'down') ? feedback : null;
    final flagged = normalizedFeedback == 'down';

    final messages = List<PromptMessageRecord>.from(
      await _readLocalMessages(uid, chatId),
    );
    for (var i = 0; i < messages.length; i++) {
      if (messages[i].id == messageId) {
        messages[i] = messages[i].copyWith(
          flagged: flagged,
          feedback: normalizedFeedback,
          clearFeedback: normalizedFeedback == null,
        );
        break;
      }
    }
    await _writeLocalMessages(uid, chatId, messages);

    final firestore = _safeFirestore();
    if (firestore != null && chatId.isNotEmpty && messageId.isNotEmpty) {
      try {
        await firestore
            .collection('users')
            .doc(uid)
            .collection('chats')
            .doc(chatId)
            .collection('messages')
            .doc(messageId)
            .update(<String, dynamic>{'flagged': flagged})
            .timeout(firestoreTimeout);
      } catch (error) {
        debugPrint(
          'Wakil PromptDatabaseService Firestore updateMessageFeedback fallback: $error',
        );
      }
    }
  }

  /// Links an assistant [messageId] to a Drafting Canvas [canvasDocId] locally
  /// and mirrors `hasCanvasDoc` / `canvasDocId` to Firestore when live (`US-34`).
  Future<void> linkMessageToCanvasDoc(
    String chatId,
    String messageId,
    String canvasDocId, {
    String? userId,
  }) async {
    final uid = _resolveUserId(userId);
    final cleanDocId = canvasDocId.trim();
    final hasDoc = cleanDocId.isNotEmpty;

    final messages = List<PromptMessageRecord>.from(
      await _readLocalMessages(uid, chatId),
    );
    for (var i = 0; i < messages.length; i++) {
      if (messages[i].id == messageId) {
        messages[i] = messages[i].copyWith(
          hasCanvasDoc: hasDoc,
          canvasDocId: cleanDocId,
        );
        break;
      }
    }
    await _writeLocalMessages(uid, chatId, messages);

    final firestore = _safeFirestore();
    if (firestore != null && chatId.isNotEmpty && messageId.isNotEmpty) {
      try {
        await firestore
            .collection('users')
            .doc(uid)
            .collection('chats')
            .doc(chatId)
            .collection('messages')
            .doc(messageId)
            .update(<String, dynamic>{
              'hasCanvasDoc': hasDoc,
              'canvasDocId': cleanDocId,
            })
            .timeout(firestoreTimeout);
      } catch (error) {
        debugPrint(
          'Wakil PromptDatabaseService Firestore linkMessageToCanvasDoc fallback: $error',
        );
      }
    }
  }

  /// Persists a [PromptMessageRecord] locally and mirrors it to Firestore
  /// `/users/{userId}/chats/{chatId}/messages/{messageId}` when live.
  Future<void> insertMessage(PromptMessageRecord message) async {
    final uid = _resolveUserId(message.userId);
    final normalized =
        message.userId == uid ? message : message.copyWith(userId: uid);

    final messages = List<PromptMessageRecord>.from(
      await _readLocalMessages(uid, normalized.chatId),
    );
    final existingIndex =
        messages.indexWhere((item) => item.id == normalized.id);
    if (existingIndex >= 0) {
      messages[existingIndex] = normalized;
    } else {
      messages.add(normalized);
    }
    final sorted = _sortMessagesChronological(messages);
    await _writeLocalMessages(uid, normalized.chatId, sorted);

    final firestore = _safeFirestore();
    if (firestore != null &&
        normalized.chatId.isNotEmpty &&
        normalized.id.isNotEmpty) {
      try {
        await firestore
            .collection('users')
            .doc(uid)
            .collection('chats')
            .doc(normalized.chatId)
            .collection('messages')
            .doc(normalized.id)
            .set(normalized.toFirestoreMap(), SetOptions(merge: true))
            .timeout(firestoreTimeout);
      } catch (error) {
        debugPrint(
          'Wakil PromptDatabaseService Firestore insertMessage fallback: $error',
        );
      }
    }
  }

  /// Returns all messages in [chatId] for [userId], ordered chronologically.
  Future<List<PromptMessageRecord>> getMessages(
    String chatId, {
    String? userId,
  }) async {
    final uid = _resolveUserId(userId);
    final localList = await _readLocalMessages(uid, chatId);
    final byId = <String, PromptMessageRecord>{
      for (final msg in localList) msg.id: msg,
    };

    final firestore = _safeFirestore();
    if (firestore != null && chatId.isNotEmpty) {
      try {
        final snapshot = await firestore
            .collection('users')
            .doc(uid)
            .collection('chats')
            .doc(chatId)
            .collection('messages')
            .get()
            .timeout(firestoreTimeout);
        for (final doc in snapshot.docs) {
          final remote = PromptMessageRecord.fromJson(
            _normalizeFirestoreMap(doc.data()),
            id: doc.id,
          );
          byId[remote.id] = remote;
        }
        final merged = _sortMessagesChronological(byId.values.toList());
        await _writeLocalMessages(uid, chatId, merged);
        return List<PromptMessageRecord>.unmodifiable(merged);
      } catch (error) {
        debugPrint(
          'Wakil PromptDatabaseService Firestore getMessages fallback: $error',
        );
      }
    }

    return List<PromptMessageRecord>.unmodifiable(localList);
  }

  Future<List<PromptChatSessionRecord>> _readLocalSessions(String uid) async {
    final raw = await _store.read(_sessionsKey(uid));
    if (raw == null || raw.isEmpty) {
      return const <PromptChatSessionRecord>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <PromptChatSessionRecord>[];
      }
      final parsed = <PromptChatSessionRecord>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          parsed.add(PromptChatSessionRecord.fromJson(item));
        } else if (item is Map) {
          parsed.add(
            PromptChatSessionRecord.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
      _sortSessionsDescending(parsed);
      return parsed;
    } catch (_) {
      return const <PromptChatSessionRecord>[];
    }
  }

  Future<void> _writeLocalSessions(
    String uid,
    List<PromptChatSessionRecord> sessions,
  ) async {
    final encoded = jsonEncode(sessions.map((s) => s.toJson()).toList());
    await _store.write(_sessionsKey(uid), encoded);
  }

  Future<List<PromptMessageRecord>> _readLocalMessages(
    String uid,
    String chatId,
  ) async {
    final raw = await _store.read(_messagesKey(uid, chatId));
    if (raw == null || raw.isEmpty) {
      return const <PromptMessageRecord>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <PromptMessageRecord>[];
      }
      final parsed = <PromptMessageRecord>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          parsed.add(PromptMessageRecord.fromJson(item));
        } else if (item is Map) {
          parsed.add(
            PromptMessageRecord.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
      return _sortMessagesChronological(parsed);
    } catch (_) {
      return const <PromptMessageRecord>[];
    }
  }

  Future<void> _writeLocalMessages(
    String uid,
    String chatId,
    List<PromptMessageRecord> messages,
  ) async {
    final encoded = jsonEncode(messages.map((m) => m.toJson()).toList());
    await _store.write(_messagesKey(uid, chatId), encoded);
  }

  static void _sortSessionsDescending(List<PromptChatSessionRecord> sessions) {
    sessions.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  static List<PromptMessageRecord> _sortMessagesChronological(
    List<PromptMessageRecord> messages,
  ) {
    // Preserve original insertion order when timestamps match within the same
    // clock tick (common in fast unit tests).
    final indexed = <({int index, PromptMessageRecord record})>[
      for (int i = 0; i < messages.length; i++)
        (index: i, record: messages[i]),
    ];
    indexed.sort((a, b) {
      final cmp = a.record.createdAt.compareTo(b.record.createdAt);
      return cmp != 0 ? cmp : a.index.compareTo(b.index);
    });
    return indexed.map((entry) => entry.record).toList();
  }

  static Map<String, dynamic> _normalizeFirestoreMap(
    Map<String, dynamic> raw,
  ) {
    final normalized = <String, dynamic>{};
    for (final entry in raw.entries) {
      final value = entry.value;
      if (value is Timestamp) {
        normalized[entry.key] = value.toDate().toUtc().toIso8601String();
      } else {
        normalized[entry.key] = value;
      }
    }
    return normalized;
  }
}
