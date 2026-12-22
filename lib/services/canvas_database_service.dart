import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/prompt_models.dart';
import 'firebase_bootstrap.dart';
import 'session_service.dart';

/// Offline-first persistence layer for Drafting Canvas documents (`US-34`),
/// mirroring records to Cloud Firestore `/users/{userId}/documents/{docId}` when
/// available.
class CanvasDatabaseService {
  static const String _documentsPrefix = 'wakil.canvas.documents';
  static const String _activeDocPrefix = 'wakil.canvas.active_doc';
  static const Duration defaultFirestoreTimeout = Duration(seconds: 3);

  final SecureKeyValueStore _store;
  final FirebaseFirestore? Function() _firestoreProvider;
  final String _defaultUserId;
  final Duration firestoreTimeout;

  /// Creates a [CanvasDatabaseService].
  CanvasDatabaseService({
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

  String _docsKey(String uid) => '$_documentsPrefix.$uid';
  String _activeKey(String uid) => '$_activeDocPrefix.$uid';

  FirebaseFirestore? _safeFirestore() {
    try {
      return _firestoreProvider();
    } catch (error) {
      debugPrint('Wakil CanvasDatabaseService Firestore unavailable: $error');
      return null;
    }
  }

  /// Returns all persisted Canvas documents for [userId], newest first.
  Future<List<DraftingCanvasDocument>> getDocuments({String? userId}) async {
    final uid = _resolveUserId(userId);
    final byId = <String, DraftingCanvasDocument>{
      for (final doc in await _readLocal(uid)) doc.id: doc,
    };

    final firestore = _safeFirestore();
    if (firestore != null) {
      try {
        final snapshot = await firestore
            .collection('users')
            .doc(uid)
            .collection('documents')
            .get()
            .timeout(firestoreTimeout);
        for (final remoteDoc in snapshot.docs) {
          final remote = DraftingCanvasDocument.fromJson(
            _normalizeFirestoreMap(remoteDoc.data()),
            id: remoteDoc.id,
          );
          final local = byId[remote.id];
          if (local == null || remote.updatedAt.isAfter(local.updatedAt)) {
            byId[remote.id] = remote;
          }
        }
        final merged = byId.values.toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        await _writeLocal(uid, merged);
        return List<DraftingCanvasDocument>.unmodifiable(merged);
      } catch (error) {
        debugPrint('Wakil CanvasDatabaseService Firestore getDocuments fallback: $error');
      }
    }

    final result = byId.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return List<DraftingCanvasDocument>.unmodifiable(result);
  }

  /// Returns the active Canvas document for [userId], creating a starter draft
  /// if none exists yet.
  Future<DraftingCanvasDocument> getOrCreateActiveDocument({
    String? userId,
    String? preferredDocId,
  }) async {
    final uid = _resolveUserId(userId);
    final docs = await getDocuments(userId: uid);

    if (preferredDocId != null && preferredDocId.trim().isNotEmpty) {
      for (final doc in docs) {
        if (doc.id == preferredDocId.trim()) {
          await _store.write(_activeKey(uid), doc.id);
          return doc;
        }
      }
    }

    final activeId = await _store.read(_activeKey(uid));
    if (activeId != null && activeId.isNotEmpty) {
      for (final doc in docs) {
        if (doc.id == activeId) return doc;
      }
    }

    if (docs.isNotEmpty) {
      await _store.write(_activeKey(uid), docs.first.id);
      return docs.first;
    }

    final starter = DraftingCanvasDocument.starter(
      id: 'canvas_${DateTime.now().microsecondsSinceEpoch}',
      userId: uid,
    );
    await upsertDocument(starter);
    await _store.write(_activeKey(uid), starter.id);
    return starter;
  }

  /// Inserts or updates a [DraftingCanvasDocument] locally and mirrors to
  /// Firestore when live.
  Future<void> upsertDocument(DraftingCanvasDocument document) async {
    final uid = _resolveUserId(document.userId);
    final normalized =
        document.userId == uid ? document : document.copyWith(userId: uid);

    final docs = List<DraftingCanvasDocument>.from(await _readLocal(uid));
    final idx = docs.indexWhere((d) => d.id == normalized.id);
    if (idx >= 0) {
      docs[idx] = normalized;
    } else {
      docs.add(normalized);
    }
    docs.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    await _writeLocal(uid, docs);
    await _store.write(_activeKey(uid), normalized.id);

    final firestore = _safeFirestore();
    if (firestore != null && normalized.id.isNotEmpty) {
      try {
        await firestore
            .collection('users')
            .doc(uid)
            .collection('documents')
            .doc(normalized.id)
            .set(normalized.toFirestoreMap(), SetOptions(merge: true))
            .timeout(firestoreTimeout);
      } catch (error) {
        debugPrint('Wakil CanvasDatabaseService Firestore upsert fallback: $error');
      }
    }
  }

  /// Appends a verified [statute] quote to the user's active Canvas document
  /// (`US-34`). Returns the updated document and whether new text was inserted.
  Future<({DraftingCanvasDocument document, bool inserted})>
      insertCitationQuote(
    StatuteReference statute, {
    StatuteLanguageTab languageTab = StatuteLanguageTab.english,
    String? userId,
    String? docId,
  }) async {
    final active = await getOrCreateActiveDocument(
      userId: userId,
      preferredDocId: docId,
    );
    final result = CanvasCitationFormatter.appendCitationQuote(
      active,
      statute,
      languageTab: languageTab,
    );
    if (result.inserted) {
      await upsertDocument(result.document);
    }
    return result;
  }

  Future<List<DraftingCanvasDocument>> _readLocal(String uid) async {
    final raw = await _store.read(_docsKey(uid));
    if (raw == null || raw.isEmpty) return const <DraftingCanvasDocument>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <DraftingCanvasDocument>[];
      final parsed = <DraftingCanvasDocument>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          parsed.add(DraftingCanvasDocument.fromJson(item));
        } else if (item is Map) {
          parsed.add(
            DraftingCanvasDocument.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
      return parsed;
    } catch (_) {
      return const <DraftingCanvasDocument>[];
    }
  }

  Future<void> _writeLocal(
    String uid,
    List<DraftingCanvasDocument> documents,
  ) async {
    await _store.write(
      _docsKey(uid),
      jsonEncode(documents.map((d) => d.toJson()).toList()),
    );
  }

  static Map<String, dynamic> _normalizeFirestoreMap(Map<String, dynamic> raw) {
    final out = <String, dynamic>{};
    for (final entry in raw.entries) {
      final val = entry.value;
      if (val is Timestamp) {
        out[entry.key] = val.toDate().toUtc().toIso8601String();
      } else {
        out[entry.key] = val;
      }
    }
    return out;
  }
}
