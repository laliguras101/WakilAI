import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/canvas_document.dart';
import 'firebase_bootstrap.dart';
import 'session_service.dart';

/// Offline-first persistence & revision history service for `US-37` Canvas Header.
///
/// Mirrors core 14-field `LegalDocument` records to Cloud Firestore under
/// `/users/{userId}/legal_documents/{docId}` when Firestore is live, while
/// keeping full undo/redo revision history and header action audit events in
/// [SecureKeyValueStore] so the Canvas Header works seamlessly offline.
class CanvasDocumentService {
  static const int defaultMaxAuditEvents = 100;
  static const Duration defaultFirestoreTimeout = Duration(seconds: 3);

  static const String _docsPrefix = 'wakil.canvas.docs';
  static const String _auditPrefix = 'wakil.canvas.header_events';

  final SecureKeyValueStore _store;
  final FirebaseFirestore? Function() _firestoreProvider;
  final String _defaultUserId;
  final Duration firestoreTimeout;

  CanvasDocumentService({
    SecureKeyValueStore? store,
    FirebaseFirestore? Function()? firestoreProvider,
    String defaultUserId = 'local_citizen_user',
    this.firestoreTimeout = defaultFirestoreTimeout,
  })  : _store = store ?? ResilientSecureStorage(),
        _firestoreProvider =
            firestoreProvider ?? (() => FirebaseBootstrap.firestoreOrNull()),
        _defaultUserId =
            defaultUserId.trim().isEmpty ? 'local_citizen_user' : defaultUserId;

  String _resolveUserId(String? userId) {
    final trimmed = (userId ?? '').trim();
    return trimmed.isEmpty ? _defaultUserId : trimmed;
  }

  String _docsKey(String userId) => '$_docsPrefix.$userId';
  String _auditKey(String userId) => '$_auditPrefix.$userId';

  FirebaseFirestore? _safeFirestore() {
    try {
      return _firestoreProvider();
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, CanvasDocumentRecord>> _readDocsMap(String userId) async {
    final raw = await _store.read(_docsKey(userId));
    if (raw == null || raw.trim().isEmpty) {
      return <String, CanvasDocumentRecord>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return <String, CanvasDocumentRecord>{};
      }
      final result = <String, CanvasDocumentRecord>{};
      decoded.forEach((key, value) {
        if (value is Map<String, dynamic>) {
          result[key] = CanvasDocumentRecord.fromJson(value);
        }
      });
      return result;
    } catch (_) {
      return <String, CanvasDocumentRecord>{};
    }
  }

  Future<void> _writeDocsMap(
    String userId,
    Map<String, CanvasDocumentRecord> docs,
  ) async {
    final payload = docs.map((k, v) => MapEntry(k, v.toJson()));
    await _store.write(_docsKey(userId), jsonEncode(payload));
  }

  /// Persists [document] locally and best-effort mirrors the 14-field
  /// `LegalDocument` payload to Firestore when available.
  Future<CanvasDocumentRecord> saveDocument(
    CanvasDocumentRecord document, {
    String? userId,
  }) async {
    final uid = _resolveUserId(userId ?? document.userId);
    final docs = await _readDocsMap(uid);
    final firestore = _safeFirestore();
    var resolvedStatus = document.saveStatus;

    if (firestore != null) {
      try {
        await firestore
            .collection('users')
            .doc(uid)
            .collection('legal_documents')
            .doc(document.docId)
            .set(document.toFirestoreMap(), SetOptions(merge: true))
            .timeout(firestoreTimeout);
        resolvedStatus = CanvasSaveStatus.saved;
      } catch (_) {
        resolvedStatus = CanvasSaveStatus.offline;
      }
    } else if (resolvedStatus == CanvasSaveStatus.saving ||
        resolvedStatus == CanvasSaveStatus.unsaved) {
      resolvedStatus = CanvasSaveStatus.saved;
    }

    final stored = document.copyWith(saveStatus: resolvedStatus);
    docs[stored.docId] = stored;
    await _writeDocsMap(uid, docs);
    return stored;
  }

  /// Loads a single Canvas document by [docId] from local cache.
  Future<CanvasDocumentRecord?> loadDocument(
    String docId, {
    String? userId,
  }) async {
    final uid = _resolveUserId(userId);
    final docs = await _readDocsMap(uid);
    return docs[docId.trim()];
  }

  /// Lists all locally cached Canvas documents sorted by `updatedAt` descending.
  Future<List<CanvasDocumentRecord>> listDocuments({String? userId}) async {
    final uid = _resolveUserId(userId);
    final docs = await _readDocsMap(uid);
    final list = docs.values.toList(growable: false)
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  /// Appends a new version snapshot, persists it, and clears the redo stack.
  Future<CanvasDocumentRecord> pushRevision(
    CanvasDocumentRecord document, {
    required String title,
    required String content,
    String summary = '',
    DateTime? now,
    String? userId,
  }) async {
    final ts = (now ?? DateTime.now()).toUtc();
    final safeTitle = title.trim().isEmpty ? document.title : title.trim();
    final nextHistory = document.history.pushRevision(
      title: safeTitle,
      content: content,
      savedAt: ts,
      summary: summary,
    );
    final updated = document.copyWith(
      title: safeTitle,
      body: content,
      updatedAt: ts,
      saveStatus: CanvasSaveStatus.saving,
      history: nextHistory,
    );
    return saveDocument(updated, userId: userId);
  }

  /// Steps one version backward, persists the restored state, and logs an audit event.
  Future<CanvasDocumentRecord> undo(
    CanvasDocumentRecord document, {
    DateTime? now,
    String? userId,
  }) async {
    if (!document.canUndo) return document;
    final ts = (now ?? DateTime.now()).toUtc();
    final nextHistory = document.history.undo();
    final snap = nextHistory.current;
    final restored = document.copyWith(
      title: snap.title,
      body: snap.content,
      updatedAt: ts,
      saveStatus: CanvasSaveStatus.saving,
      history: nextHistory,
    );
    final saved = await saveDocument(restored, userId: userId);
    await recordHeaderAction(
      docId: saved.docId,
      action: CanvasHeaderAction.undo,
      version: saved.version,
      detail: 'Undo to v${saved.version}',
      timestamp: ts,
      userId: userId,
    );
    return saved;
  }

  /// Steps one version forward, persists the restored state, and logs an audit event.
  Future<CanvasDocumentRecord> redo(
    CanvasDocumentRecord document, {
    DateTime? now,
    String? userId,
  }) async {
    if (!document.canRedo) return document;
    final ts = (now ?? DateTime.now()).toUtc();
    final nextHistory = document.history.redo();
    final snap = nextHistory.current;
    final restored = document.copyWith(
      title: snap.title,
      body: snap.content,
      updatedAt: ts,
      saveStatus: CanvasSaveStatus.saving,
      history: nextHistory,
    );
    final saved = await saveDocument(restored, userId: userId);
    await recordHeaderAction(
      docId: saved.docId,
      action: CanvasHeaderAction.redo,
      version: saved.version,
      detail: 'Redo to v${saved.version}',
      timestamp: ts,
      userId: userId,
    );
    return saved;
  }

  /// Records a header control action (export, share, view toggle, fullscreen, close).
  Future<void> recordHeaderAction({
    required String docId,
    required CanvasHeaderAction action,
    required int version,
    String detail = '',
    DateTime? timestamp,
    String? userId,
  }) async {
    final uid = _resolveUserId(userId);
    final existing = await listHeaderActions(userId: uid);
    final event = CanvasHeaderActionEvent(
      docId: docId,
      action: action,
      version: version,
      timestamp: (timestamp ?? DateTime.now()).toUtc(),
      detail: detail,
    );
    final updated = <CanvasHeaderActionEvent>[event, ...existing];
    final bounded = updated.length > defaultMaxAuditEvents
        ? updated.sublist(0, defaultMaxAuditEvents)
        : updated;
    await _store.write(
      _auditKey(uid),
      jsonEncode(bounded.map((e) => e.toJson()).toList(growable: false)),
    );
  }

  /// Returns locally recorded header action audit events (newest first).
  Future<List<CanvasHeaderActionEvent>> listHeaderActions({
    String? userId,
  }) async {
    final uid = _resolveUserId(userId);
    final raw = await _store.read(_auditKey(uid));
    if (raw == null || raw.trim().isEmpty) {
      return const <CanvasHeaderActionEvent>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List<dynamic>) {
        return const <CanvasHeaderActionEvent>[];
      }
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(CanvasHeaderActionEvent.fromJson)
          .toList(growable: false);
    } catch (_) {
      return const <CanvasHeaderActionEvent>[];
    }
  }

  /// Removes a cached Canvas document by [docId].
  Future<void> deleteDocument(String docId, {String? userId}) async {
    final uid = _resolveUserId(userId);
    final docs = await _readDocsMap(uid);
    docs.remove(docId.trim());
    await _writeDocsMap(uid, docs);
  }

  /// Clears all locally cached Canvas documents and audit logs for [userId].
  Future<void> clearLocalCache({String? userId}) async {
    final uid = _resolveUserId(userId);
    await _store.delete(_docsKey(uid));
    await _store.delete(_auditKey(uid));
  }
}

/// Optional HTTP client connecting `US-37` Canvas Header actions to FastAPI
/// `/api/v1/canvas/*` endpoints with graceful offline fallback.
class CanvasHeaderBackendClient {
  CanvasHeaderBackendClient({
    required this.baseUrl,
    this.timeout = const Duration(seconds: 4),
    String? bearerToken,
  }) : _bearerToken = bearerToken;

  final String baseUrl;
  final Duration timeout;
  final String? _bearerToken;

  Uri _endpoint(String path) {
    final cleanBase = baseUrl.replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$cleanBase$path');
  }

  Future<Map<String, dynamic>?> _postJson(
    String path,
    Map<String, dynamic> body,
  ) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.postUrl(_endpoint(path)).timeout(timeout);
      request.headers.contentType = ContentType.json;
      if (_bearerToken != null && _bearerToken.trim().isNotEmpty) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${_bearerToken.trim()}',
        );
      }
      request.write(jsonEncode(body));
      final response = await request.close().timeout(timeout);
      final raw = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Sends an auto-save snapshot to `POST /api/v1/canvas/autosave`.
  Future<Map<String, dynamic>?> autosave(CanvasDocumentRecord doc) {
    return _postJson('/api/v1/canvas/autosave', <String, dynamic>{
      'doc_id': doc.docId,
      'title': doc.title,
      'nepali_title': doc.nepaliTitle,
      'statute_badge': doc.statuteBadge,
      'content': doc.body,
      'version': doc.version,
    });
  }

  /// Validates an export payload via `POST /api/v1/canvas/export`.
  Future<Map<String, dynamic>?> exportDocument(
    CanvasDocumentRecord doc, {
    String format = 'markdown',
  }) {
    return _postJson('/api/v1/canvas/export', <String, dynamic>{
      'doc_id': doc.docId,
      'title': doc.title,
      'content': doc.body,
      'format': format,
      'version': doc.version,
    });
  }
}
