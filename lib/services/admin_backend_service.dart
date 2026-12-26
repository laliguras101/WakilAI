import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'backend_auth_headers.dart';
import 'backend_discovery.dart';

/// Live subsystem telemetry snapshot fetched from FastAPI `GET /health`
/// (`US-53`).
@immutable
class AdminTelemetrySnapshot {
  final String status;
  final bool qdrantConnected;
  final String qdrantMode;
  final String qdrantCollection;
  final int qdrantPoints;
  final int bm25Docs;
  final int corpusDocuments;
  final String embeddingProvider;
  final String embeddingModel;
  final int embeddingDim;
  final String llmDefaultProvider;
  final String llmDefaultModel;
  final bool tavilyConfigured;
  final bool geminiConfigured;
  final bool kiloConfigured;
  final bool openaiConfigured;
  final int healthLatencyMs;
  final DateTime checkedAt;

  const AdminTelemetrySnapshot({
    required this.status,
    required this.qdrantConnected,
    required this.qdrantMode,
    required this.qdrantCollection,
    required this.qdrantPoints,
    required this.bm25Docs,
    required this.corpusDocuments,
    required this.embeddingProvider,
    required this.embeddingModel,
    required this.embeddingDim,
    required this.llmDefaultProvider,
    required this.llmDefaultModel,
    required this.tavilyConfigured,
    required this.geminiConfigured,
    required this.kiloConfigured,
    required this.openaiConfigured,
    required this.healthLatencyMs,
    required this.checkedAt,
  });

  bool get isOperational =>
      status.toLowerCase() == 'ok' && qdrantConnected;

  bool get isIndexSynced =>
      qdrantConnected && qdrantPoints > 0 && qdrantPoints == bm25Docs;

  int get activeProvidersCount {
    var count = 0;
    if (geminiConfigured) count += 1;
    if (kiloConfigured) count += 1;
    if (openaiConfigured) count += 1;
    return count;
  }

  factory AdminTelemetrySnapshot.fromJson(
    Map<String, dynamic> json, {
    required int healthLatencyMs,
    DateTime? checkedAt,
  }) {
    int readInt(String key) {
      final raw = json[key];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      return int.tryParse(raw?.toString() ?? '') ?? 0;
    }

    bool readBool(String key) {
      final raw = json[key];
      if (raw is bool) return raw;
      return raw?.toString().toLowerCase() == 'true';
    }

    String readStr(String key, [String fallback = '']) {
      final raw = json[key]?.toString().trim() ?? '';
      return raw.isEmpty ? fallback : raw;
    }

    return AdminTelemetrySnapshot(
      status: readStr('status', 'degraded'),
      qdrantConnected: readBool('qdrant_connected'),
      qdrantMode: readStr('qdrant_mode', 'embedded'),
      qdrantCollection: readStr('qdrant_collection'),
      qdrantPoints: readInt('qdrant_points'),
      bm25Docs: readInt('bm25_docs'),
      corpusDocuments: readInt('corpus_documents'),
      embeddingProvider: readStr('embedding_provider', 'unknown'),
      embeddingModel: readStr('embedding_model', 'unknown'),
      embeddingDim: readInt('embedding_dim'),
      llmDefaultProvider: readStr('llm_default_provider', 'gemini'),
      llmDefaultModel: readStr('llm_default_model', 'unknown'),
      tavilyConfigured: readBool('tavily_configured'),
      geminiConfigured: readBool('gemini_configured'),
      kiloConfigured: readBool('kilo_configured'),
      openaiConfigured: readBool('openai_configured'),
      healthLatencyMs: healthLatencyMs,
      checkedAt: checkedAt ?? DateTime.now(),
    );
  }
}

/// Metadata entry returned by FastAPI `GET /api/v1/corpus` (`US-54`).
@immutable
class AdminCorpusDocument {
  final String docId;
  final String title;
  final String? actName;
  final String category;
  final String language;
  final String? fileName;
  final int fileSizeBytes;
  final int pageCount;
  final int chunksCount;
  final String status;

  const AdminCorpusDocument({
    required this.docId,
    required this.title,
    this.actName,
    required this.category,
    required this.language,
    this.fileName,
    required this.fileSizeBytes,
    required this.pageCount,
    required this.chunksCount,
    required this.status,
  });

  factory AdminCorpusDocument.fromJson(Map<String, dynamic> json) {
    int readInt(String key) {
      final raw = json[key];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      return int.tryParse(raw?.toString() ?? '') ?? 0;
    }

    return AdminCorpusDocument(
      docId: (json['doc_id'] ?? '').toString(),
      title: (json['title'] ?? 'Untitled Document').toString(),
      actName: json['act_name']?.toString(),
      category: (json['category'] ?? 'OTHER').toString(),
      language: (json['language'] ?? 'EN').toString(),
      fileName: json['file_name']?.toString(),
      fileSizeBytes: readInt('file_size_bytes'),
      pageCount: readInt('page_count'),
      chunksCount: readInt('chunks_count'),
      status: (json['status'] ?? 'INDEXED').toString(),
    );
  }
}

/// Response returned by `/api/v1/ingest/file` and `/api/v1/ingest/reindex`
/// (`US-54`).
@immutable
class AdminIngestResult {
  final String status;
  final String? docId;
  final String? title;
  final int chunksIndexed;
  final bool deduplicated;
  final String message;
  final List<String> errors;

  const AdminIngestResult({
    required this.status,
    this.docId,
    this.title,
    required this.chunksIndexed,
    required this.deduplicated,
    required this.message,
    this.errors = const <String>[],
  });

  bool get isSuccess =>
      status.toLowerCase() != 'error' && errors.isEmpty;

  factory AdminIngestResult.fromJson(Map<String, dynamic> json) {
    int readInt(String key) {
      final raw = json[key];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      return int.tryParse(raw?.toString() ?? '') ?? 0;
    }

    final rawErrors = json['errors'];
    final errors = rawErrors is List
        ? rawErrors.map((e) => e.toString()).toList(growable: false)
        : const <String>[];

    return AdminIngestResult(
      status: (json['status'] ?? 'ok').toString(),
      docId: json['doc_id']?.toString(),
      title: json['title']?.toString(),
      chunksIndexed: readInt('chunks_indexed'),
      deduplicated: json['deduplicated'] == true,
      message: (json['message'] ?? '').toString(),
      errors: errors,
    );
  }
}

/// Client for Admin telemetry (`US-53`) and RAG corpus management (`US-54`).
///
/// Resolves the live FastAPI endpoint using [BackendDiscovery] and attaches
/// Firebase ID tokens via [BackendAuthHeaders] for authenticated routes.
class AdminBackendService {
  final String? _explicitBaseUrl;
  final Future<AdminTelemetrySnapshot> Function()? _healthFetcher;
  final Future<List<AdminCorpusDocument>> Function()? _corpusFetcher;
  final Future<AdminIngestResult> Function()? _reindexRunner;
  final Future<AdminIngestResult> Function({
    required String fileName,
    required List<int> bytes,
    required String category,
    String? actName,
    String? language,
    bool forceReindex,
  })? _fileUploader;
  final Future<bool> Function(String docId)? _documentDeleter;

  AdminBackendService({
    String? baseUrl,
    this._healthFetcher,
    this._corpusFetcher,
    this._reindexRunner,
    this._fileUploader,
    this._documentDeleter,
  }) : _explicitBaseUrl = baseUrl?.trim().isNotEmpty == true
            ? baseUrl!.trim().replaceAll(RegExp(r'/+$'), '')
            : null;

  String get _baseUrl =>
      _explicitBaseUrl ??
      BackendDiscovery.active ??
      BackendDiscovery.configuredOverride ??
      BackendDiscovery.platformFallback;

  /// Measures `GET /health` latency and parses live subsystem telemetry.
  Future<AdminTelemetrySnapshot> fetchHealth({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final override = _healthFetcher;
    if (override != null) {
      return override();
    }
    Future<AdminTelemetrySnapshot> request(String baseUrl) async {
      final client = HttpClient()..connectionTimeout = timeout;
      final sw = Stopwatch()..start();
      try {
        final req = await client
            .getUrl(Uri.parse('$baseUrl/health'))
            .timeout(timeout);
        final res = await req.close().timeout(timeout);
        final body = await res.transform(utf8.decoder).join().timeout(timeout);
        sw.stop();
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw HttpException('Health probe returned HTTP ${res.statusCode}');
        }
        final decoded = jsonDecode(body);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('Unexpected /health payload.');
        }
        return AdminTelemetrySnapshot.fromJson(
          decoded,
          healthLatencyMs: sw.elapsedMilliseconds,
        );
      } finally {
        client.close(force: true);
      }
    }

    try {
      return await request(_baseUrl);
    } catch (_) {
      if (_explicitBaseUrl != null) rethrow;
      final refreshed = await BackendDiscovery.refresh(timeout: timeout);
      if (refreshed == null) rethrow;
      return request(refreshed);
    }
  }

  /// Lists indexed documents via authenticated `GET /api/v1/corpus`.
  Future<List<AdminCorpusDocument>> listCorpus({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final override = _corpusFetcher;
    if (override != null) {
      return override();
    }
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client
          .getUrl(Uri.parse('$_baseUrl/api/v1/corpus'))
          .timeout(timeout);
      await BackendAuthHeaders.applyTo(req.headers);
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      final list = (decoded is Map<String, dynamic>) ? decoded['documents'] : null;
      if (list is! List) {
        return const <AdminCorpusDocument>[];
      }
      return list
          .whereType<Map<String, dynamic>>()
          .map(AdminCorpusDocument.fromJson)
          .toList(growable: false);
    } finally {
      client.close(force: true);
    }
  }

  /// Triggers `POST /api/v1/ingest/reindex` to rebuild Qdrant + BM25.
  Future<AdminIngestResult> reindexCorpus({
    Duration timeout = const Duration(seconds: 180),
  }) async {
    final override = _reindexRunner;
    if (override != null) {
      return override();
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client
          .postUrl(Uri.parse('$_baseUrl/api/v1/ingest/reindex'))
          .timeout(const Duration(seconds: 8));
      await BackendAuthHeaders.applyTo(req.headers);
      req.headers.set('content-type', 'application/json');
      req.add(utf8.encode('{}'));
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Unexpected reindex response.');
      }
      return AdminIngestResult.fromJson(decoded);
    } finally {
      client.close(force: true);
    }
  }

  /// Uploads and indexes a legal file via multipart `POST /api/v1/ingest/file`.
  Future<AdminIngestResult> uploadCorpusFile({
    required String fileName,
    required List<int> bytes,
    String category = 'CODES',
    String? actName,
    String? language,
    bool forceReindex = false,
    Duration timeout = const Duration(seconds: 180),
  }) async {
    final override = _fileUploader;
    if (override != null) {
      return override(
        fileName: fileName,
        bytes: bytes,
        category: category,
        actName: actName,
        language: language,
        forceReindex: forceReindex,
      );
    }

    final boundary = '----WakilAdmin${DateTime.now().microsecondsSinceEpoch}';
    final payload = BytesBuilder(copy: false);

    void addField(String name, String value) {
      payload.add(
        utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="$name"\r\n\r\n'
          '$value\r\n',
        ),
      );
    }

    final safeName = fileName.replaceAll(RegExp(r'["\r\n\\/]'), '_');
    addField('category', category);
    if (actName != null && actName.trim().isNotEmpty) {
      addField('act_name', actName.trim());
    }
    if (language != null && language.trim().isNotEmpty) {
      addField('language', language.trim());
    }
    addField('force_reindex', forceReindex ? 'true' : 'false');

    payload.add(
      utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="file"; filename="$safeName"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n',
      ),
    );
    payload.add(bytes);
    payload.add(utf8.encode('\r\n--$boundary--\r\n'));

    final bodyBytes = payload.takeBytes();
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client
          .postUrl(Uri.parse('$_baseUrl/api/v1/ingest/file'))
          .timeout(const Duration(seconds: 10));
      await BackendAuthHeaders.applyTo(req.headers);
      req.headers.set(
        'content-type',
        'multipart/form-data; boundary=$boundary',
      );
      req.contentLength = bodyBytes.length;
      req.add(bodyBytes);

      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Unexpected upload response.');
      }
      return AdminIngestResult.fromJson(decoded);
    } finally {
      client.close(force: true);
    }
  }

  /// Removes a document from Qdrant, BM25, and manifest via
  /// `DELETE /api/v1/corpus/{docId}`.
  Future<bool> deleteCorpusDocument(
    String docId, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final override = _documentDeleter;
    if (override != null) {
      return override(docId);
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final encodedId = Uri.encodeComponent(docId);
      final req = await client
          .deleteUrl(Uri.parse('$_baseUrl/api/v1/corpus/$encodedId'))
          .timeout(const Duration(seconds: 8));
      await BackendAuthHeaders.applyTo(req.headers);
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(_extractError(body, res.statusCode));
      }
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> && decoded['deleted'] == true;
    } finally {
      client.close(force: true);
    }
  }

  static String _extractError(String body, int statusCode) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic> && decoded['detail'] != null) {
        return 'HTTP $statusCode: ${decoded['detail']}';
      }
    } catch (_) {
      // Fallback to status code.
    }
    return 'Request failed with HTTP $statusCode';
  }
}
