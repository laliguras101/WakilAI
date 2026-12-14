import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/prompt_models.dart';
import 'session_service.dart';

/// Optional transport override for looking up a statute via FastAPI
/// `GET /api/v1/statutes/lookup?citation=...` (`US-30`).
typedef StatuteLookupTransport = Future<StatuteReference?> Function(
  String citation,
);

/// Offline-first statute provenance cache backed by [SecureKeyValueStore] and
/// [NepalStatuteCatalog] (`US-30`).
class StatuteCacheService {
  static const String _cachePrefix = 'wakil.statute.cache';
  static const Duration defaultTimeout = Duration(seconds: 2);

  final SecureKeyValueStore _store;
  final StatuteLookupTransport? _customTransport;
  final String _baseUrl;
  final Duration requestTimeout;
  final Map<String, StatuteReference> _memoryCache = <String, StatuteReference>{};

  /// Creates a [StatuteCacheService].
  StatuteCacheService({
    SecureKeyValueStore? store,
    StatuteLookupTransport? transport,
    String? baseUrl,
    this.requestTimeout = defaultTimeout,
  })  : _store = store ?? ResilientSecureStorage(),
        _customTransport = transport,
        _baseUrl = (baseUrl ?? _defaultBaseUrl()).replaceAll(RegExp(r'/+$'), '');

  static String _defaultBaseUrl() {
    if (!kIsWeb && Platform.isAndroid) {
      return 'http://10.0.2.2:8000';
    }
    return 'http://127.0.0.1:8000';
  }

  String _cacheKey(String citation) {
    final normalized = StatuteCitationParser.normalizeKey(citation)
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_');
    return '$_cachePrefix.$normalized';
  }

  /// Resolves a citation synchronously against the in-memory cache or offline
  /// [NepalStatuteCatalog] so the bottom sheet can open instantaneously.
  StatuteReference resolveSync(String citation) {
    final key = StatuteCitationParser.normalizeKey(citation);
    final cached = _memoryCache[key];
    if (cached != null) return cached;
    return NepalStatuteCatalog.lookup(citation);
  }

  /// Resolves a citation checking in-memory cache, persisted local cache,
  /// optional FastAPI lookup, and finally [NepalStatuteCatalog].
  Future<StatuteReference> resolve(
    String citation, {
    bool fetchRemote = false,
  }) async {
    final clean = citation.trim();
    if (clean.isEmpty) {
      return StatuteReference.unverifiedFallback('Unknown Citation');
    }

    final memKey = StatuteCitationParser.normalizeKey(clean);
    final memHit = _memoryCache[memKey];
    if (memHit != null && (!fetchRemote || memHit.isVerified)) {
      return memHit;
    }

    final diskHit = await _readFromStore(clean);
    if (diskHit != null && (!fetchRemote || diskHit.isVerified)) {
      _memoryCache[memKey] = diskHit;
      return diskHit;
    }

    if (fetchRemote || _customTransport != null) {
      try {
        final remote = _customTransport != null
            ? await _customTransport(clean)
            : await _fetchFromBackend(clean);
        if (remote != null) {
          await cache(remote);
          return remote;
        }
      } catch (error) {
        debugPrint('Wakil StatuteCacheService remote lookup fallback: $error');
      }
    }

    final local = NepalStatuteCatalog.lookup(clean);
    if (local.isVerified) {
      await cache(local);
    }
    return local;
  }

  /// Persists a resolved [StatuteReference] in memory and [SecureKeyValueStore].
  Future<void> cache(StatuteReference reference) async {
    final key = StatuteCitationParser.normalizeKey(reference.citationLabel);
    _memoryCache[key] = reference;
    await _store.write(_cacheKey(reference.citationLabel), jsonEncode(reference.toJson()));
  }

  Future<StatuteReference?> _readFromStore(String citation) async {
    final raw = await _store.read(_cacheKey(citation));
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return StatuteReference.fromJson(decoded);
      }
      if (decoded is Map) {
        return StatuteReference.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<StatuteReference?> _fetchFromBackend(String citation) async {
    final client = HttpClient()..connectionTimeout = requestTimeout;
    try {
      final uri = Uri.parse('$_baseUrl/api/v1/statutes/lookup').replace(
        queryParameters: <String, String>{'citation': citation},
      );
      final request = await client.getUrl(uri).timeout(requestTimeout);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(requestTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final body =
          await response.transform(utf8.decoder).join().timeout(requestTimeout);
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        return StatuteReference.fromJson(decoded);
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
