import 'dart:io';

import 'package:flutter/foundation.dart';

/// Shared keep-alive [HttpClient] pool for Wakil backend REST and SSE calls.
///
/// Reuses warm TCP/TLS sockets across requests (`idleTimeout = 60s`,
/// `autoUncompress = true` for gzipped JSON) instead of creating and
/// force-closing a fresh TLS connection on every call.
///
/// **Do not** call `.close(force: true)` on the shared client after a request;
/// call [resetIdleConnections] only on network handoff or explicit teardown.
class WakilHttpClient {
  WakilHttpClient._();

  static HttpClient? _shared;
  static Duration _activeConnectTimeout = const Duration(seconds: 4);

  /// Optional test hook returning a fresh mock/custom [HttpClient].
  @visibleForTesting
  static HttpClient Function()? clientFactoryOverride;

  /// Returns the shared keep-alive [HttpClient] (with optional connect timeout floor).
  static HttpClient instance({Duration connectionTimeout = const Duration(seconds: 4)}) {
    final factory = clientFactoryOverride;
    if (factory != null) {
      return factory()..connectionTimeout = connectionTimeout;
    }
    final existing = _shared;
    if (existing != null) {
      if (connectionTimeout != _activeConnectTimeout) {
        existing.connectionTimeout = connectionTimeout;
        _activeConnectTimeout = connectionTimeout;
      }
      return existing;
    }
    final created = HttpClient()
      ..idleTimeout = const Duration(seconds: 60)
      ..connectionTimeout = connectionTimeout
      ..maxConnectionsPerHost = 6
      ..autoUncompress = true;
    _activeConnectTimeout = connectionTimeout;
    _shared = created;
    return created;
  }

  /// Whether [client] is the managed singleton (callers should only close non-shared overrides).
  static bool isShared(HttpClient client) => identical(client, _shared);

  /// Drops idle/stale sockets cleanly (e.g., after Wi-Fi <-> cellular switch or app resume).
  static void resetIdleConnections({bool force = false}) {
    final prev = _shared;
    _shared = null;
    if (prev != null) {
      try {
        prev.close(force: force);
      } catch (_) {}
    }
  }
}
