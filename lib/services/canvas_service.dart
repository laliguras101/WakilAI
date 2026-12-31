import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/canvas_document.dart';
import 'backend_auth_headers.dart';
import 'backend_discovery.dart';
import 'session_service.dart';
import 'wakil_http_client.dart';

/// Persists Gemini Canvas documents locally and calls `/api/v1/canvas/*` and
/// `/api/v1/documents/extract` on the Wakil backend.
class CanvasService {
  CanvasService({SecureKeyValueStore? localStore})
    : _store = localStore ?? ResilientSecureStorage();

  final SecureKeyValueStore _store;
  final Map<String, List<CanvasDocument>> _cache =
      <String, List<CanvasDocument>>{};

  static String _keyFor(String userId) =>
      'wakil.canvas.docs.v1.${userId.trim()}';

  Future<String> _resolveBaseUrl() async {
    final existing = BackendDiscovery.active;
    if (existing != null &&
        existing.trim().isNotEmpty &&
        !BackendDiscovery.isCoolingDown(existing)) {
      return existing.trim().replaceAll(RegExp(r'/+$'), '');
    }
    final discovered = await BackendDiscovery.discover(
      timeout: BackendDiscovery.defaultRemoteTimeout,
      scanLocalNetwork: false,
    );
    return (discovered ?? BackendDiscovery.bestImmediateUrl()).replaceAll(
      RegExp(r'/+$'),
      '',
    );
  }

  Future<Map<String, dynamic>> _postJsonOnce(
    String base,
    String path,
    Map<String, dynamic> body, {
    required Duration timeout,
  }) async {
    final uri = Uri.parse('$base$path');
    final client = WakilHttpClient.instance(
      connectionTimeout: BackendDiscovery.defaultRemoteTimeout,
    );
    try {
      final req = await client.postUrl(uri).timeout(BackendDiscovery.defaultRemoteTimeout);
      req.headers.contentType = ContentType.json;
      await BackendAuthHeaders.applyTo(req.headers);
      req.add(utf8.encode(jsonEncode(body)));
      final resp = await req.close().timeout(timeout);
      final raw = await resp.transform(utf8.decoder).join();
      dynamic decoded;
      if (raw.trim().isNotEmpty) {
        try {
          decoded = jsonDecode(raw);
        } catch (_) {
          decoded = null;
        }
      } else {
        decoded = <String, dynamic>{};
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final detail = decoded is Map
            ? (decoded['detail'] ?? 'Request failed (${resp.statusCode})')
            : (raw.trim().isNotEmpty
                  ? raw.trim().split('\n').first
                  : 'Request failed (${resp.statusCode})');
        throw HttpException('HTTP ${resp.statusCode}: $detail');
      }
      if (decoded is! Map) {
        throw Exception('Unexpected server response (${resp.statusCode}).');
      }
      return decoded is Map<String, dynamic>
          ? decoded
          : Map<String, dynamic>.from(decoded);
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  Future<Map<String, dynamic>> _postJson(
    String path,
    Map<String, dynamic> body, {
    Duration timeout = const Duration(seconds: 120),
  }) async {
    final base = await _resolveBaseUrl();
    try {
      return await _postJsonOnce(base, path, body, timeout: timeout);
    } catch (e) {
      if (!BackendDiscovery.isFailoverWorthyError(e)) rethrow;
      final nextBase = await BackendDiscovery.failoverFrom(
        base,
        timeout: BackendDiscovery.defaultRemoteTimeout,
        scanLocalNetwork: false,
        cause: e,
      );
      if (nextBase == null || nextBase == base) rethrow;
      return _postJsonOnce(nextBase, path, body, timeout: timeout);
    }
  }

  Future<List<CanvasDocument>> loadDocuments(String userId) async {
    final cached = _cache[userId];
    if (cached != null) return List<CanvasDocument>.unmodifiable(cached);
    try {
      final raw = await _store.read(_keyFor(userId));
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw);
        if (list is List) {
          final parsed = list
              .whereType<Map>()
              .map((m) => CanvasDocument.fromJson(Map<String, dynamic>.from(m)))
              .toList();
          _cache[userId] = parsed;
          return List<CanvasDocument>.unmodifiable(parsed);
        }
      }
    } catch (e) {
      debugPrint('CanvasService load error: $e');
    }
    _cache[userId] = <CanvasDocument>[];
    return const <CanvasDocument>[];
  }

  Future<CanvasDocument?> getDocument(String userId, String docId) async {
    final docs = await loadDocuments(userId);
    for (final doc in docs) {
      if (doc.id == docId) return doc;
    }
    return null;
  }

  Future<void> saveDocument(String userId, CanvasDocument doc) async {
    final current = List<CanvasDocument>.from(await loadDocuments(userId));
    current.removeWhere((d) => d.id == doc.id);
    current.insert(0, doc);
    if (current.length > 60) {
      current.removeRange(60, current.length);
    }
    _cache[userId] = current;
    await _store.write(
      _keyFor(userId),
      jsonEncode(current.map((d) => d.toJson()).toList()),
    );
    unawaited(_syncToBackend(userId, doc));
  }

  Future<void> _syncToBackend(String userId, CanvasDocument doc) async {
    try {
      await _postJson('/api/v1/canvas/sync', <String, dynamic>{
        'doc_id': doc.id,
        'user_id': userId,
        'title': doc.title,
        'doc_type': doc.docType,
        'language': doc.language,
        'content_markdown': doc.contentMarkdown,
        'summary': doc.summary,
        'citations': doc.citations,
        'chat_id': doc.chatId,
        'updated_at': doc.updatedAt.toUtc().toIso8601String(),
      });
    } catch (_) {
      // Best-effort Admin SDK mirror; local save already succeeded.
    }
  }

  Future<CanvasDocument> generateDocument({
    required String userId,
    required String prompt,
    String docType = 'document',
    String language = 'auto',
    String chatId = '',
  }) async {
    final data = await _postJson('/api/v1/canvas/generate', <String, dynamic>{
      'prompt': prompt,
      'doc_type': docType,
      'language': language,
    });
    final now = DateTime.now().toUtc();
    final content = (data['content_markdown'] ?? '').toString();
    final title = (data['title'] ?? 'Untitled Document').toString();
    final doc = CanvasDocument(
      id: (data['doc_id'] ?? 'doc_${now.microsecondsSinceEpoch}').toString(),
      title: title,
      docType: (data['doc_type'] ?? docType).toString(),
      language: (data['language'] ?? 'EN').toString(),
      contentMarkdown: content,
      summary: (data['summary'] ?? '').toString(),
      citations: (data['citations'] is List)
          ? (data['citations'] as List).map((e) => e.toString()).toList()
          : const <String>[],
      versions: <CanvasVersion>[
        CanvasVersion(
          version: 1,
          title: title,
          contentMarkdown: content,
          note: 'Initial draft',
          createdAt: now,
        ),
      ],
      chatId: chatId,
      updatedAt: now,
    );
    await saveDocument(userId, doc);
    return doc;
  }

  Future<({CanvasDocument doc, String changeSummary})> editDocument({
    required String userId,
    required CanvasDocument current,
    String instruction = '',
    String? quickAction,
    String? selectedText,
  }) async {
    final body = <String, dynamic>{
      'title': current.title,
      'content_markdown': current.contentMarkdown,
      'instruction': instruction,
      if (quickAction != null && quickAction.isNotEmpty)
        'quick_action': quickAction,
      if (selectedText != null && selectedText.trim().isNotEmpty)
        'selected_text': selectedText.trim(),
      'language': current.language == 'NP' ? 'NP' : 'EN',
    };
    final data = await _postJson('/api/v1/canvas/edit', body);
    final now = DateTime.now().toUtc();
    final nextTitle = (data['title'] ?? current.title).toString().trim();
    final nextContent = (data['content_markdown'] ?? current.contentMarkdown)
        .toString();
    final changeSummary = (data['change_summary'] ?? 'Updated document.')
        .toString();
    final newCitations = <String>{
      ...current.citations,
      if (data['citations'] is List)
        ...(data['citations'] as List).map((e) => e.toString()),
    }.toList(growable: false);
    final nextVersionNum = current.versions.isEmpty
        ? 1
        : current.versions.last.version + 1;
    final nextDoc = current.copyWith(
      title: nextTitle.isNotEmpty ? nextTitle : current.title,
      contentMarkdown: nextContent,
      citations: newCitations,
      versions: <CanvasVersion>[
        ...current.versions,
        CanvasVersion(
          version: nextVersionNum,
          title: nextTitle.isNotEmpty ? nextTitle : current.title,
          contentMarkdown: nextContent,
          note: changeSummary,
          createdAt: now,
        ),
      ],
      updatedAt: now,
    );
    await saveDocument(userId, nextDoc);
    return (doc: nextDoc, changeSummary: changeSummary);
  }

  Future<DocumentExtractionResult> extractDocument({
    required String name,
    required String mimeType,
    required String base64Data,
    String? instruction,
    String language = 'auto',
  }) async {
    final data = await _postJson('/api/v1/documents/extract', <String, dynamic>{
      'attachment': <String, dynamic>{
        'name': name,
        'mime_type': mimeType,
        'data': base64Data,
      },
      if (instruction != null && instruction.trim().isNotEmpty)
        'instruction': instruction.trim(),
      'language': language,
    });
    return DocumentExtractionResult.fromJson(data);
  }

  Future<List<Map<String, dynamic>>> listTemplates({
    String? docType,
    String? language,
  }) async {
    final base = await _resolveBaseUrl();
    final params = <String, String>{
      if (docType != null && docType.trim().isNotEmpty && docType != 'all')
        'doc_type': docType.trim(),
      if (language != null && (language == 'EN' || language == 'NP'))
        'language': language,
    };
    final uri = Uri.parse('$base/api/v1/templates').replace(
      queryParameters: params.isEmpty ? null : params,
    );
    final client = WakilHttpClient.instance(
      connectionTimeout: const Duration(seconds: 8),
    );
    try {
      final req = await client.getUrl(uri);
      await BackendAuthHeaders.applyTo(req.headers);
      final resp = await req.close().timeout(const Duration(seconds: 15));
      final raw = await resp.transform(utf8.decoder).join();
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return const <Map<String, dynamic>>[];
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['templates'] is List) {
        return (decoded['templates'] as List)
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList(growable: false);
      }
      return const <Map<String, dynamic>>[];
    } catch (_) {
      return const <Map<String, dynamic>>[];
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  Future<({
    List<Map<String, dynamic>> localTemplates,
    List<Map<String, dynamic>> webResults,
  })> searchTemplates({
    required String query,
    String? docType,
    String language = 'auto',
    bool autoDownloadTop = false,
  }) async {
    final data = await _postJson('/api/v1/templates/search', <String, dynamic>{
      'query': query,
      if (docType != null && docType.trim().isNotEmpty) 'doc_type': docType,
      'language': language,
      'include_web': true,
      'auto_download_top': autoDownloadTop,
    }, timeout: const Duration(seconds: 30));
    final local = data['local_templates'] is List
        ? (data['local_templates'] as List)
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList(growable: false)
        : const <Map<String, dynamic>>[];
    final web = data['official_web_results'] is List
        ? (data['official_web_results'] as List)
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList(growable: false)
        : const <Map<String, dynamic>>[];
    return (localTemplates: local, webResults: web);
  }

  Future<Map<String, dynamic>> downloadOfficialTemplate({
    required String url,
    String title = '',
    String docType = 'document',
    String language = 'auto',
    String authority = '',
  }) async {
    final data = await _postJson('/api/v1/templates/download', <String, dynamic>{
      'url': url,
      'title': title,
      'doc_type': docType,
      'language': language,
      'authority': authority,
    }, timeout: const Duration(seconds: 35));
    return data['template'] is Map
        ? Map<String, dynamic>.from(data['template'] as Map)
        : <String, dynamic>{};
  }
}
