import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/prompt_models.dart';
import '../models/statute_citation.dart';
import 'firebase_bootstrap.dart';
import 'session_service.dart';

export '../models/statute_citation.dart' show StatuteCopyRecord;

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

  /// Default maximum number of locally retained statutory copy audit records.
  static const int defaultMaxStatuteCopyEntries = 100;

  /// Default timeout applied to optional Firestore network sync calls.
  static const Duration defaultFirestoreTimeout = Duration(seconds: 3);

  static const String _draftPrefix = 'wakil.prompt.draft';
  static const String _historyPrefix = 'wakil.prompt.history';
  static const String _sessionsPrefix = 'wakil.prompt.sessions';
  static const String _messagesPrefix = 'wakil.prompt.messages';
  static const String _citationMetaPrefix = 'wakil.prompt.citation_meta';
  static const String _verifiedCitationsPrefix = 'wakil.citations.verified';
  static const String _verifiedCitationTimesPrefix =
      'wakil.citations.verified_times';
  static const String _statuteCopiesPrefix = 'wakil.prompt.statute_copies';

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

  /// Sanitizes [raw] into a storage-safe user identifier matching
  /// `ChatHistoryService.sanitizeId` (`[a-zA-Z0-9_-]`, 1..128 chars).
  static String sanitizeUserId(
    String? raw, {
    String fallback = 'local_citizen_user',
  }) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty) {
      return fallback;
    }
    final replaced = trimmed.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    if (replaced.isEmpty) {
      return fallback;
    }
    return replaced.length > 128 ? replaced.substring(0, 128) : replaced;
  }

  String _safeUserId(String? userId) {
    final resolved = _resolveUserId(userId);
    return sanitizeUserId(
      resolved,
      fallback: sanitizeUserId(_defaultUserId),
    );
  }

  String _draftKey(String userId) => '$_draftPrefix.$userId';

  String _historyKey(String userId) => '$_historyPrefix.$userId';

  String _sessionsKey(String userId) => '$_sessionsPrefix.$userId';

  String _messagesKey(String userId, String chatId) =>
      '$_messagesPrefix.$userId.$chatId';

  String _citationMetaKey(String userId, String chatId, String messageId) =>
      '$_citationMetaPrefix.$userId.$chatId.$messageId';

  String _citationMetaIndexKey(String userId, String chatId) =>
      '$_citationMetaPrefix.index.$userId.$chatId';

  String _verifiedCitationsKey(String userId) =>
      '$_verifiedCitationsPrefix.$userId';

  String _verifiedCitationTimesKey(String userId) =>
      '$_verifiedCitationTimesPrefix.$userId';

  String _statuteCopiesKey(String safeUid) => '$_statuteCopiesPrefix.$safeUid';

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

    final indexedIds = await _readCitationMetaIndex(uid, chatId);
    final localMsgs = await _readLocalMessages(uid, chatId);
    final allMessageIds = <String>{
      ...indexedIds,
      for (final msg in localMsgs) msg.id,
    };
    for (final msgId in allMessageIds) {
      if (msgId.isNotEmpty) {
        await _store.delete(_citationMetaKey(uid, chatId, msgId));
      }
    }
    await _store.delete(_citationMetaIndexKey(uid, chatId));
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
    if (normalized.groundingChips.isNotEmpty) {
      await saveCitationMetadata(
        normalized.chatId,
        normalized.id,
        normalized.groundingChips,
        userId: uid,
      );
    }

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

  /// Returns all messages in [chatId] for [userId], ordered chronologically
  /// and hydrated with locally cached citation provenance and verification state.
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
        final hydrated = await _hydrateMessagesCitations(uid, chatId, merged);
        await _writeLocalMessages(uid, chatId, hydrated);
        return List<PromptMessageRecord>.unmodifiable(hydrated);
      } catch (error) {
        debugPrint(
          'Wakil PromptDatabaseService Firestore getMessages fallback: $error',
        );
      }
    }

    final hydratedLocal = await _hydrateMessagesCitations(uid, chatId, localList);
    return List<PromptMessageRecord>.unmodifiable(hydratedLocal);
  }

  /// Persists rich [GroundingCitationChip] provenance for [messageId] inside
  /// local [SecureKeyValueStore] without adding extra Firestore `ChatMessage` keys.
  Future<void> saveCitationMetadata(
    String chatId,
    String messageId,
    List<GroundingCitationChip> chips, {
    String? userId,
  }) async {
    final uid = _resolveUserId(userId);
    final cleanChatId = chatId.trim();
    final cleanMessageId = messageId.trim();
    if (cleanChatId.isEmpty || cleanMessageId.isEmpty) {
      return;
    }
    if (chips.isEmpty) {
      await _store.delete(_citationMetaKey(uid, cleanChatId, cleanMessageId));
      return;
    }
    await _store.write(
      _citationMetaKey(uid, cleanChatId, cleanMessageId),
      jsonEncode(chips.map((chip) => chip.toJson()).toList()),
    );
    await _addCitationMetaIndexEntry(uid, cleanChatId, cleanMessageId);
  }

  /// Restores locally cached [GroundingCitationChip] metadata for [messageId],
  /// enriched with local citation verification state, or returns an empty list
  /// if none is cached.
  Future<List<GroundingCitationChip>> loadCitationMetadata(
    String chatId,
    String messageId, {
    String? userId,
  }) async {
    final uid = _resolveUserId(userId);
    final chips = await _readRawCitationMetadata(uid, chatId, messageId);
    if (chips.isEmpty) {
      return chips;
    }
    final verifiedTimes = await _loadVerifiedCitationTimes(uid);
    if (verifiedTimes.isEmpty) {
      return chips;
    }
    return List<GroundingCitationChip>.unmodifiable(
      chips.map((chip) => _applyVerificationState(chip, verifiedTimes)),
    );
  }

  Future<List<GroundingCitationChip>> _readRawCitationMetadata(
    String uid,
    String chatId,
    String messageId,
  ) async {
    final cleanChatId = chatId.trim();
    final cleanMessageId = messageId.trim();
    if (cleanChatId.isEmpty || cleanMessageId.isEmpty) {
      return const <GroundingCitationChip>[];
    }
    final raw = await _store.read(
      _citationMetaKey(uid, cleanChatId, cleanMessageId),
    );
    if (raw == null || raw.isEmpty) {
      return const <GroundingCitationChip>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <GroundingCitationChip>[];
      }
      final parsed = <GroundingCitationChip>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          parsed.add(GroundingCitationChip.fromJson(item));
        } else if (item is Map) {
          parsed.add(
            GroundingCitationChip.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
      return List<GroundingCitationChip>.unmodifiable(parsed);
    } catch (_) {
      return const <GroundingCitationChip>[];
    }
  }

  /// Records local verification for [chipLabel] under [userId] and marks
  /// matching cached citation chips as verified with a UTC timestamp.
  Future<void> recordCitationVerification(
    String userId,
    String chipLabel,
  ) async {
    final uid = _resolveUserId(userId);
    final clean = chipLabel.trim();
    if (clean.isEmpty) {
      return;
    }
    final now = DateTime.now().toUtc();
    final targetKey = GroundingCitationExtractor.normalizeKey(clean);
    final existing = await loadVerifiedCitationLabels(uid);
    final alreadyPresent = existing.any(
      (label) => GroundingCitationExtractor.normalizeKey(label) == targetKey,
    );
    if (!alreadyPresent) {
      final updated = <String>[...existing, clean];
      await _store.write(_verifiedCitationsKey(uid), jsonEncode(updated));
    }

    final existingTimes = await _loadVerifiedCitationTimes(uid);
    if (!existingTimes.containsKey(targetKey)) {
      final nextTimes = <String, String>{
        for (final entry in existingTimes.entries)
          entry.key: entry.value.toIso8601String(),
        targetKey: now.toIso8601String(),
      };
      await _store.write(
        _verifiedCitationTimesKey(uid),
        jsonEncode(nextTimes),
      );
    }

    final sessions = await _readLocalSessions(uid);
    for (final session in sessions) {
      if (session.id.isEmpty) {
        continue;
      }
      final messages = List<PromptMessageRecord>.from(
        await _readLocalMessages(uid, session.id),
      );
      var changedMessages = false;
      for (var i = 0; i < messages.length; i++) {
        final msg = messages[i];
        if (msg.groundingChips.isEmpty) {
          continue;
        }
        var changedChips = false;
        final nextChips = msg.groundingChips.map((chip) {
          if (GroundingCitationExtractor.normalizeKey(chip.label) ==
              targetKey) {
            changedChips = true;
            return chip.copyWith(
              verified: true,
              verifiedAt: chip.verifiedAt ?? now,
            );
          }
          return chip;
        }).toList();
        if (changedChips) {
          changedMessages = true;
          messages[i] = msg.copyWith(groundingChips: nextChips);
          await saveCitationMetadata(
            session.id,
            msg.id,
            nextChips,
            userId: uid,
          );
        }
      }
      if (changedMessages) {
        await _writeLocalMessages(uid, session.id, messages);
      }
    }
  }

  /// Returns all citation labels verified locally by [userId].
  Future<List<String>> loadVerifiedCitationLabels(String userId) async {
    final uid = _resolveUserId(userId);
    final raw = await _store.read(_verifiedCitationsKey(uid));
    if (raw == null || raw.isEmpty) {
      return const <String>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <String>[];
      }
      final seenKeys = <String>{};
      final labels = <String>[];
      for (final entry in decoded) {
        final clean = entry?.toString().trim() ?? '';
        if (clean.isEmpty) {
          continue;
        }
        final key = GroundingCitationExtractor.normalizeKey(clean);
        if (seenKeys.add(key)) {
          labels.add(clean);
        }
      }
      return List<String>.unmodifiable(labels);
    } catch (_) {
      return const <String>[];
    }
  }

  /// Resolves a non-empty display citation label from [detail].
  static String resolveStatuteCopyLabel(StatuteCitationDetail detail) {
    final label = detail.citationLabel.trim();
    if (label.isNotEmpty) {
      return label;
    }
    final act = detail.actName.trim();
    final sec = detail.sectionNum.trim();
    if (act.isNotEmpty && sec.isNotEmpty) {
      return '$act, Sec. $sec';
    }
    return act;
  }

  /// Persists a [StatuteCopyRecord] audit entry locally in [SecureKeyValueStore]
  /// (`wakil.prompt.statute_copies.<safeUid>`), never modifying Firestore's
  /// 9-field `ChatMessage` contract.
  Future<void> saveStatuteCopyRecord(
    StatuteCopyRecord record, {
    String? userId,
  }) async {
    if (record.copiedText.trim().isEmpty) {
      return;
    }
    final requestedUid =
        (userId ?? '').trim().isNotEmpty ? userId : record.userId;
    final uid = _safeUserId(requestedUid);
    final resolvedId = record.id.trim().isNotEmpty
        ? record.id.trim()
        : 'copy_${record.copiedAt.microsecondsSinceEpoch}';
    final normalized = record.copyWith(id: resolvedId, userId: uid);

    final existing = await _readLocalStatuteCopies(uid);
    final merged = <StatuteCopyRecord>[
      normalized,
      for (final item in existing)
        if (item.id != normalized.id) item,
    ];
    final sorted = _sortStatuteCopiesDescending(merged);
    final capped = sorted.length > defaultMaxStatuteCopyEntries
        ? sorted.sublist(0, defaultMaxStatuteCopyEntries)
        : sorted;
    await _store.write(
      _statuteCopiesKey(uid),
      jsonEncode(capped.map((entry) => entry.toJson()).toList()),
    );
  }

  /// Loads recent locally persisted [StatuteCopyRecord] entries for [userId],
  /// ordered newest first and capped at [limit].
  Future<List<StatuteCopyRecord>> loadRecentStatuteCopies({
    String? userId,
    int limit = 20,
  }) async {
    if (limit <= 0) {
      return const <StatuteCopyRecord>[];
    }
    final uid = _safeUserId(userId);
    final records = await _readLocalStatuteCopies(uid);
    if (records.length <= limit) {
      return List<StatuteCopyRecord>.unmodifiable(records);
    }
    return List<StatuteCopyRecord>.unmodifiable(records.sublist(0, limit));
  }

  /// Returns `true` if [citationLabel] (optionally filtered by [language]) has
  /// been copied locally by [userId].
  Future<bool> hasCopiedStatute(
    String citationLabel, {
    String? userId,
    String? language,
  }) async {
    final cleanLabel = citationLabel.trim();
    if (cleanLabel.isEmpty) {
      return false;
    }
    final targetKey = GroundingCitationExtractor.normalizeKey(cleanLabel);
    final normalizedLang = (language != null && language.trim().isNotEmpty)
        ? StatuteCopyRecord.normalizeLanguage(language)
        : null;
    final uid = _safeUserId(userId);
    final records = await _readLocalStatuteCopies(uid);
    return records.any((record) {
      if (normalizedLang != null && record.language != normalizedLang) {
        return false;
      }
      return GroundingCitationExtractor.normalizeKey(record.citationLabel) ==
          targetKey;
    });
  }

  Future<List<StatuteCopyRecord>> _readLocalStatuteCopies(String uid) async {
    final raw = await _store.read(_statuteCopiesKey(uid));
    if (raw == null || raw.isEmpty) {
      return const <StatuteCopyRecord>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <StatuteCopyRecord>[];
      }
      final parsed = <StatuteCopyRecord>[];
      for (final item in decoded) {
        if (item is Map) {
          final record = StatuteCopyRecord.fromJson(item);
          if (record.copiedText.trim().isNotEmpty ||
              record.citationLabel.trim().isNotEmpty) {
            parsed.add(record);
          }
        }
      }
      return _sortStatuteCopiesDescending(parsed);
    } catch (_) {
      return const <StatuteCopyRecord>[];
    }
  }

  static List<StatuteCopyRecord> _sortStatuteCopiesDescending(
    List<StatuteCopyRecord> records,
  ) {
    final indexed = <({int index, StatuteCopyRecord record})>[
      for (var i = 0; i < records.length; i++)
        (index: i, record: records[i]),
    ];
    indexed.sort((a, b) {
      final cmp = b.record.copiedAt.compareTo(a.record.copiedAt);
      return cmp != 0 ? cmp : a.index.compareTo(b.index);
    });
    return indexed.map((entry) => entry.record).toList();
  }

  Future<Map<String, DateTime>> _loadVerifiedCitationTimes(String uid) async {
    final result = <String, DateTime>{};
    final rawTimes = await _store.read(_verifiedCitationTimesKey(uid));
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
    final labels = await loadVerifiedCitationLabels(uid);
    for (final label in labels) {
      final key = GroundingCitationExtractor.normalizeKey(label);
      result.putIfAbsent(key, () => DateTime.now().toUtc());
    }
    return result;
  }

  GroundingCitationChip _applyVerificationState(
    GroundingCitationChip chip,
    Map<String, DateTime> verifiedTimes,
  ) {
    final key = GroundingCitationExtractor.normalizeKey(chip.label);
    final verifiedAt = verifiedTimes[key];
    if (verifiedAt == null) {
      return chip;
    }
    if (chip.verified && chip.verifiedAt != null) {
      return chip;
    }
    return chip.copyWith(
      verified: true,
      verifiedAt: chip.verifiedAt ?? verifiedAt,
    );
  }

  Future<List<PromptMessageRecord>> _hydrateMessagesCitations(
    String uid,
    String chatId,
    List<PromptMessageRecord> messages,
  ) async {
    if (messages.isEmpty) {
      return messages;
    }
    final verifiedTimes = await _loadVerifiedCitationTimes(uid);
    final hydrated = <PromptMessageRecord>[];
    for (final msg in messages) {
      final cachedChips = await _readRawCitationMetadata(uid, chatId, msg.id);
      if (cachedChips.isEmpty && verifiedTimes.isEmpty) {
        hydrated.add(msg);
        continue;
      }
      final mergedChips = cachedChips.isNotEmpty
          ? GroundingCitationExtractor.extract(
              content: msg.content,
              citations: msg.citations,
              takeaways: msg.takeaways,
              explicitChips: <GroundingCitationChip>[
                ...cachedChips,
                ...msg.groundingChips,
              ],
            )
          : msg.groundingChips;
      final appliedChips = verifiedTimes.isEmpty
          ? mergedChips
          : mergedChips
                .map((chip) => _applyVerificationState(chip, verifiedTimes))
                .toList();
      hydrated.add(
        listEquals(appliedChips, msg.groundingChips)
            ? msg
            : msg.copyWith(groundingChips: appliedChips),
      );
    }
    return hydrated;
  }

  Future<List<String>> _readCitationMetaIndex(String uid, String chatId) async {
    final raw = await _store.read(_citationMetaIndexKey(uid, chatId));
    if (raw == null || raw.isEmpty) {
      return const <String>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <String>[];
      }
      return decoded
          .map((e) => e?.toString().trim() ?? '')
          .where((e) => e.isNotEmpty)
          .toList();
    } catch (_) {
      return const <String>[];
    }
  }

  Future<void> _addCitationMetaIndexEntry(
    String uid,
    String chatId,
    String messageId,
  ) async {
    final existing = await _readCitationMetaIndex(uid, chatId);
    if (existing.contains(messageId)) {
      return;
    }
    await _store.write(
      _citationMetaIndexKey(uid, chatId),
      jsonEncode(<String>[...existing, messageId]),
    );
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
