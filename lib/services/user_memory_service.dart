import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'backend_auth_headers.dart';
import 'backend_discovery.dart';
import 'firebase_bootstrap.dart';
import 'session_service.dart';
import 'wakil_http_client.dart';

/// A single bounded Hermes-style memory entry (`user` profile or `memory` fact).
@immutable
class MemoryEntry {
  final String id;
  final String bucket; // 'user' | 'memory'
  final String content;
  final bool pinned;
  final String source; // 'auto' | 'manual'
  final String eventDate;
  final bool isPast;
  final String displayDate;
  final DateTime updatedAt;

  const MemoryEntry({
    required this.id,
    required this.bucket,
    required this.content,
    required this.pinned,
    required this.source,
    this.eventDate = '',
    this.isPast = false,
    this.displayDate = '',
    required this.updatedAt,
  });

  factory MemoryEntry.fromJson(Map<String, dynamic> json) {
    final ev = (json['event_date'] ?? json['eventDate'] ?? '').toString().trim();
    final updated =
        DateTime.tryParse((json['updated_at'] ?? json['updatedAt'] ?? '').toString()) ??
        DateTime.now().toUtc();
    return MemoryEntry(
      id: (json['id'] ?? '').toString(),
      bucket: (json['bucket'] ?? 'memory').toString() == 'user'
          ? 'user'
          : 'memory',
      content: (json['content'] ?? '').toString(),
      pinned: json['pinned'] == true,
      source: (json['source'] ?? 'auto').toString() == 'manual'
          ? 'manual'
          : 'auto',
      eventDate: ev,
      isPast: json['is_past'] == true,
      displayDate: (json['display_date'] ?? json['displayDate'] ?? '').toString().trim(),
      updatedAt: updated,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'bucket': bucket,
    'content': content,
    'pinned': pinned,
    'source': source,
    if (eventDate.isNotEmpty) 'event_date': eventDate,
    'is_past': isPast,
    if (displayDate.isNotEmpty) 'display_date': displayDate,
    'updated_at': updatedAt.toUtc().toIso8601String(),
  };
}

/// User-scoped personalization preferences mirrored across backend, Firestore, and local cache.
@immutable
class PersonalizationPrefs {
  final bool memoryPaused;
  final bool hideSuggestedTopics;
  final List<String> dismissedTopicKeys;
  final String preferredScript; // auto | EN | NP | NEPGLISH
  final String responseStyle; // concise | balanced | detailed

  const PersonalizationPrefs({
    this.memoryPaused = false,
    this.hideSuggestedTopics = false,
    this.dismissedTopicKeys = const <String>[],
    this.preferredScript = 'auto',
    this.responseStyle = 'balanced',
  });

  PersonalizationPrefs copyWith({
    bool? memoryPaused,
    bool? hideSuggestedTopics,
    List<String>? dismissedTopicKeys,
    String? preferredScript,
    String? responseStyle,
  }) {
    return PersonalizationPrefs(
      memoryPaused: memoryPaused ?? this.memoryPaused,
      hideSuggestedTopics: hideSuggestedTopics ?? this.hideSuggestedTopics,
      dismissedTopicKeys: dismissedTopicKeys ?? this.dismissedTopicKeys,
      preferredScript: preferredScript ?? this.preferredScript,
      responseStyle: responseStyle ?? this.responseStyle,
    );
  }

  factory PersonalizationPrefs.fromJson(Map<String, dynamic> json) {
    final rawDismissed =
        json['dismissed_topic_keys'] ?? json['dismissedTopicKeys'];
    final dismissed = rawDismissed is List
        ? rawDismissed
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList(growable: false)
        : const <String>[];
    return PersonalizationPrefs(
      memoryPaused:
          json['memory_paused'] == true || json['memoryPaused'] == true,
      hideSuggestedTopics:
          json['hide_suggested_topics'] == true ||
          json['hideSuggestedTopics'] == true,
      dismissedTopicKeys: dismissed,
      preferredScript:
          (json['preferred_script'] ?? json['preferredScript'] ?? 'auto')
              .toString(),
      responseStyle:
          (json['response_style'] ?? json['responseStyle'] ?? 'balanced')
              .toString(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'memory_paused': memoryPaused,
    'hide_suggested_topics': hideSuggestedTopics,
    'dismissed_topic_keys': dismissedTopicKeys,
    'preferred_script': preferredScript,
    'response_style': responseStyle,
  };
}

/// A personalized, removable suggested topic derived from user memory/history.
@immutable
class SuggestedTopic {
  final String key;
  final String prompt;
  final String source;

  const SuggestedTopic({
    required this.key,
    required this.prompt,
    this.source = 'memory',
  });

  factory SuggestedTopic.fromJson(Map<String, dynamic> json) {
    return SuggestedTopic(
      key: (json['key'] ?? '').toString(),
      prompt: (json['prompt'] ?? '').toString(),
      source: (json['source'] ?? 'memory').toString(),
    );
  }
}

/// Undoable memory change event emitted by text chat or inline Gemini Live.
@immutable
class MemoryUpdateEvent {
  final String eventId;
  final String entryId;
  final String bucket;
  final String action; // add | replace | remove
  final String content;

  const MemoryUpdateEvent({
    required this.eventId,
    required this.entryId,
    required this.bucket,
    required this.action,
    required this.content,
  });

  factory MemoryUpdateEvent.fromJson(Map<String, dynamic> json) {
    return MemoryUpdateEvent(
      eventId: (json['event_id'] ?? '').toString(),
      entryId: (json['entry_id'] ?? '').toString(),
      bucket: (json['bucket'] ?? 'memory').toString(),
      action: (json['action'] ?? 'add').toString(),
      content: (json['content'] ?? '').toString(),
    );
  }
}

/// Coordinates Hermes-style backend memory, Firestore mirroring, local cache,
/// personalized removable suggested topics, and one-tap Undo events.
class UserMemoryService extends ChangeNotifier {
  UserMemoryService({
    required String userId,
    SecureKeyValueStore? localStore,
    FirebaseFirestore? Function()? firestoreProvider,
  }) : _userId = userId.trim().isEmpty ? 'anonymous' : userId.trim(),
       _store = localStore ?? ResilientSecureStorage(),
       _firestoreProvider = firestoreProvider ?? _defaultFirestore;

  static FirebaseFirestore? _defaultFirestore() {
    return FirebaseBootstrap.firestoreOrNull();
  }

  final String _userId;
  final SecureKeyValueStore _store;
  final FirebaseFirestore? Function() _firestoreProvider;

  List<MemoryEntry> _entries = const <MemoryEntry>[];
  List<SuggestedTopic> _suggestions = const <SuggestedTopic>[];
  PersonalizationPrefs _prefs = const PersonalizationPrefs();
  MemoryUpdateEvent? _lastEvent;
  bool _loading = false;
  String? _error;

  String get userId => _userId;
  List<MemoryEntry> get userEntries =>
      _entries.where((e) => e.bucket == 'user').toList(growable: false);
  List<MemoryEntry> get memoryEntries =>
      _entries.where((e) => e.bucket == 'memory').toList(growable: false);
  List<SuggestedTopic> get suggestions =>
      _prefs.hideSuggestedTopics ? const <SuggestedTopic>[] : _suggestions;
  PersonalizationPrefs get prefs => _prefs;
  MemoryUpdateEvent? get lastEvent => _lastEvent;
  bool get isLoading => _loading;
  String? get lastError => _error;

  String get _cacheKey => 'wakil_memory_prefs_$_userId';

  Future<String?> _baseUrl() async {
    final active = BackendDiscovery.active;
    if (active != null &&
        active.trim().isNotEmpty &&
        !BackendDiscovery.isCoolingDown(active)) {
      return active.trim().replaceAll(RegExp(r'/+$'), '');
    }
    final discovered = await BackendDiscovery.discover(
      timeout: BackendDiscovery.defaultRemoteTimeout,
      scanLocalNetwork: false,
    );
    return discovered ?? BackendDiscovery.bestImmediateUrl();
  }

  Future<Map<String, dynamic>?> _requestOnce(
    String base,
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    var raw = base.trim();
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'http://$raw';
    }
    final uri = Uri.parse(raw).replace(
      path: path,
      queryParameters: query == null || query.isEmpty ? null : query,
    );
    final client = WakilHttpClient.instance(
      connectionTimeout: BackendDiscovery.defaultRemoteTimeout,
    );
    try {
      final req = await client
          .openUrl(method, uri)
          .timeout(BackendDiscovery.defaultRemoteTimeout);
      req.headers.contentType = ContentType.json;
      await BackendAuthHeaders.applyTo(req.headers);
      if (body != null) {
        req.write(jsonEncode(body));
      }
      final resp = await req.close().timeout(const Duration(seconds: 6));
      final text = await resp.transform(utf8.decoder).join();
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(text);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
        return <String, dynamic>{};
      }
      if (resp.statusCode >= 502 && resp.statusCode <= 504) {
        throw HttpException('HTTP ${resp.statusCode}');
      }
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map && decoded['detail'] != null) {
          _error = decoded['detail'].toString();
        }
      } catch (_) {}
      return null;
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  Future<Map<String, dynamic>?> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    final base = await _baseUrl();
    if (base == null) return null;
    try {
      return await _requestOnce(base, method, path, body: body, query: query);
    } catch (e) {
      if (BackendDiscovery.isFailoverWorthyError(e)) {
        final nextBase = await BackendDiscovery.failoverFrom(
          base,
          timeout: BackendDiscovery.defaultRemoteTimeout,
          scanLocalNetwork: false,
          cause: e,
        );
        if (nextBase != null && nextBase != base) {
          try {
            return await _requestOnce(
              nextBase,
              method,
              path,
              body: body,
              query: query,
            );
          } catch (_) {}
        }
      }
      return null;
    }
  }

  Future<void> hydrate({String language = 'EN'}) async {
    _loading = true;
    notifyListeners();
    try {
      // Load local cached prefs immediately for zero-flicker starter state.
      final raw = await _store.read(_cacheKey);
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _prefs = PersonalizationPrefs.fromJson(
            Map<String, dynamic>.from(decoded),
          );
          notifyListeners();
        }
      }
    } catch (_) {}

    await Future.wait<void>(<Future<void>>[
      refreshMemory(),
      refreshSuggestions(language: language),
    ]);
    _loading = false;
    notifyListeners();
  }

  Future<void> refreshMemory() async {
    final data = await _request(
      'GET',
      '/api/v1/memory',
      query: {'user_id': _userId},
    );
    if (data == null) return;
    final list = <MemoryEntry>[];
    for (final bucket in <String>['user_entries', 'memory_entries']) {
      final rawList = data[bucket];
      if (rawList is List) {
        for (final item in rawList) {
          if (item is Map) {
            list.add(MemoryEntry.fromJson(Map<String, dynamic>.from(item)));
          }
        }
      }
    }
    _entries = list;
    if (data['prefs'] is Map) {
      _prefs = PersonalizationPrefs.fromJson(
        Map<String, dynamic>.from(data['prefs'] as Map),
      );
      unawaited(_persistLocalPrefs());
    }
    notifyListeners();
  }

  Future<void> refreshSuggestions({String language = 'EN'}) async {
    if (_prefs.hideSuggestedTopics) {
      _suggestions = const <SuggestedTopic>[];
      notifyListeners();
      return;
    }
    final data = await _request(
      'GET',
      '/api/v1/memory/suggestions',
      query: {
        'user_id': _userId,
        'language': language,
        'limit': '3',
      },
    );
    if (data == null) return;
    final raw = data['suggestions'];
    if (raw is List) {
      _suggestions = raw
          .whereType<Map>()
          .map((m) => SuggestedTopic.fromJson(Map<String, dynamic>.from(m)))
          .where((s) => s.prompt.trim().isNotEmpty)
          .toList(growable: false);
      notifyListeners();
    }
  }

  Future<bool> addEntry(
    String bucket,
    String content, {
    bool pinned = false,
  }) async {
    _error = null;
    final res = await _request(
      'POST',
      '/api/v1/memory/entries',
      body: {
        'user_id': _userId,
        'bucket': bucket,
        'content': content.trim(),
        'pinned': pinned,
      },
    );
    if (res == null || res['entry'] is! Map) {
      notifyListeners();
      return false;
    }
    final entry = MemoryEntry.fromJson(
      Map<String, dynamic>.from(res['entry'] as Map),
    );
    await refreshMemory();
    unawaited(_mirrorEntryToFirestore(entry));
    return true;
  }

  Future<void> togglePin(MemoryEntry entry) async {
    final res = await _request(
      'PATCH',
      '/api/v1/memory/entries/${entry.id}',
      body: {'user_id': _userId, 'pinned': !entry.pinned},
    );
    if (res != null && res['entry'] is Map) {
      final updated = MemoryEntry.fromJson(
        Map<String, dynamic>.from(res['entry'] as Map),
      );
      await refreshMemory();
      unawaited(_mirrorEntryToFirestore(updated));
    }
  }

  Future<void> deleteEntry(String entryId) async {
    final res = await _request(
      'DELETE',
      '/api/v1/memory/entries/$entryId',
      query: {'user_id': _userId},
    );
    if (res != null) {
      _entries = _entries.where((e) => e.id != entryId).toList(growable: false);
      notifyListeners();
      unawaited(_deleteEntryFromFirestore(entryId));
    }
  }

  Future<void> clearAll() async {
    final res = await _request(
      'DELETE',
      '/api/v1/memory',
      query: {'user_id': _userId},
    );
    if (res != null) {
      final oldIds = _entries.map((e) => e.id).toList();
      _entries = const <MemoryEntry>[];
      _suggestions = const <SuggestedTopic>[];
      _lastEvent = null;
      notifyListeners();
      for (final id in oldIds) {
        unawaited(_deleteEntryFromFirestore(id));
      }
    }
  }

  void recordExternalMemoryEvent(Map<String, dynamic> rawEvent) {
    final ev = MemoryUpdateEvent.fromJson(rawEvent);
    if (ev.eventId.isEmpty) return;
    _lastEvent = ev;
    notifyListeners();
    unawaited(refreshMemory());
  }

  void dismissLastEvent() {
    if (_lastEvent == null) return;
    _lastEvent = null;
    notifyListeners();
  }

  Future<void> undoLastEvent() async {
    final ev = _lastEvent;
    if (ev == null) return;
    _lastEvent = null;
    notifyListeners();
    await _request(
      'POST',
      '/api/v1/memory/undo/${ev.eventId}',
      query: {'user_id': _userId},
    );
    await refreshMemory();
  }

  Future<void> dismissSuggestion(String key, {String language = 'EN'}) async {
    final updatedKeys = <String>{
      ..._prefs.dismissedTopicKeys,
      key,
    }.toList(growable: false);
    _suggestions = _suggestions
        .where((s) => s.key != key)
        .toList(growable: false);
    await updatePrefs(
      _prefs.copyWith(dismissedTopicKeys: updatedKeys),
      language: language,
    );
  }

  Future<void> setHideSuggestedTopics(
    bool hidden, {
    String language = 'EN',
  }) async {
    await updatePrefs(
      _prefs.copyWith(hideSuggestedTopics: hidden),
      language: language,
    );
  }

  Future<void> restoreDismissedTopics({String language = 'EN'}) async {
    await updatePrefs(
      _prefs.copyWith(
        hideSuggestedTopics: false,
        dismissedTopicKeys: const <String>[],
      ),
      language: language,
    );
  }

  Future<void> updatePrefs(
    PersonalizationPrefs next, {
    String language = 'EN',
  }) async {
    _prefs = next;
    notifyListeners();
    unawaited(_persistLocalPrefs());
    unawaited(_mirrorPrefsToFirestore(next));
    await _request(
      'PATCH',
      '/api/v1/memory/prefs',
      body: {'user_id': _userId, ...next.toJson()},
    );
    unawaited(refreshSuggestions(language: language));
  }

  Future<void> _persistLocalPrefs() async {
    try {
      await _store.write(_cacheKey, jsonEncode(_prefs.toJson()));
    } catch (_) {}
  }

  Future<void> _mirrorEntryToFirestore(MemoryEntry entry) async {
    final db = _firestoreProvider();
    if (db == null) return;
    try {
      await db
          .collection('users')
          .doc(_userId)
          .collection('memory')
          .doc(entry.id)
          .set(<String, dynamic>{
            'userId': _userId,
            'bucket': entry.bucket,
            'content': entry.content,
            'pinned': entry.pinned,
            'source': entry.source,
            'createdAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          });
    } catch (_) {}
  }

  Future<void> _deleteEntryFromFirestore(String entryId) async {
    final db = _firestoreProvider();
    if (db == null) return;
    try {
      await db
          .collection('users')
          .doc(_userId)
          .collection('memory')
          .doc(entryId)
          .delete();
    } catch (_) {}
  }

  Future<void> _mirrorPrefsToFirestore(PersonalizationPrefs prefs) async {
    final db = _firestoreProvider();
    if (db == null) return;
    try {
      final ref = db
          .collection('users')
          .doc(_userId)
          .collection('personalization')
          .doc('prefs');
      final existing = await ref.get();
      if (existing.exists) {
        await ref.update(<String, dynamic>{
          'memoryPaused': prefs.memoryPaused,
          'hideSuggestedTopics': prefs.hideSuggestedTopics,
          'dismissedTopicKeys': prefs.dismissedTopicKeys,
          'preferredScript': prefs.preferredScript,
          'responseStyle': prefs.responseStyle,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        await ref.set(<String, dynamic>{
          'userId': _userId,
          'memoryPaused': prefs.memoryPaused,
          'hideSuggestedTopics': prefs.hideSuggestedTopics,
          'dismissedTopicKeys': prefs.dismissedTopicKeys,
          'preferredScript': prefs.preferredScript,
          'responseStyle': prefs.responseStyle,
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    } catch (_) {}
  }
}
