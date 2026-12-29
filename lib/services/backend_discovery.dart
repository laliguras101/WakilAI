import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'session_service.dart';

/// Multi-server discovery & automatic failover pool for the Wakil FastAPI backend.
///
/// Resolution priority:
/// 1. `--dart-define=WAKIL_API_BASE_URL=...` (single primary, backward-compatible).
/// 2. `--dart-define=WAKIL_API_BASE_URLS=https://a,https://b,...` (ordered pool).
/// 3. Built-in resilient defaults (`homelab` -> `desktop-3ep8fpk`).
/// 4. Dynamic teammate nodes published in Firestore `app_config/backend_nodes`
///    (`{ urls: ["https://..."] }`, strictly `https://` only, zero API keys).
/// 5. Last healthy URL saved in secure storage.
/// 6. Loopback / emulator aliases + optional Android `/24` LAN scan.
///
/// When any active server goes offline, times out, or returns `429`/`502`/`503`/`504`,
/// callers invoke [failoverFrom] to place it in a short cooldown and switch
/// transparently to the next healthy server (with its own Gemini key pool).
class BackendDiscovery {
  BackendDiscovery._();

  /// Storage key holding the last healthy backend URL.
  static const String storageKey = 'wakil_backend_base_url_v1';

  /// Storage key caching HTTPS teammate node URLs fetched from Firestore.
  static const String registryCacheKey = 'wakil_backend_registry_urls_v1';

  /// Default FastAPI port used by the local backend.
  static const int defaultPort = 8000;

  /// Alternate loopback port used when `adb reverse tcp:8001 tcp:8000` is set.
  static const int reversePort = 8001;

  /// Built-in failover pool tried when primary goes offline or throws 502/503.
  static const List<String> defaultFailoverPool = <String>[
    'https://homelab.taild48847.ts.net',
    'https://desktop-3ep8fpk.taila38ac5.ts.net',
  ];

  static const String _configuredBaseUrl = String.fromEnvironment(
    'WAKIL_API_BASE_URL',
  );
  static const String _configuredBaseUrls = String.fromEnvironment(
    'WAKIL_API_BASE_URLS',
  );

  static String? _active;
  static Future<String?>? _pending;
  static final Map<String, DateTime> _cooldowns = <String, DateTime>{};
  static List<String> _registryUrls = const <String>[];
  static DateTime? _registryFetchedAt;
  static const Duration _registryTtl = Duration(minutes: 5);

  /// Test-only hook overriding `isHealthy` probes.
  @visibleForTesting
  static Future<bool> Function(String baseUrl, Duration timeout)? healthProbeOverride;

  /// Memoized secure storage shared across launches.
  static final SecureKeyValueStore _storage = ResilientSecureStorage();

  /// Last confirmed reachable backend URL (normalized, no trailing slash).
  static String? get active => _active;

  /// Build-time single primary override from `--dart-define=WAKIL_API_BASE_URL=...`.
  static String? get configuredOverride {
    final value = _configuredBaseUrl.trim();
    if (value.isEmpty) {
      return null;
    }
    return _normalize(value);
  }

  /// Build-time ordered multi-node pool from `WAKIL_API_BASE_URLS` + `WAKIL_API_BASE_URL`.
  static List<String> get configuredPool {
    final out = <String>[];
    void add(String raw) {
      final norm = _normalize(raw);
      if (norm.isNotEmpty && !out.contains(norm)) {
        out.add(norm);
      }
    }

    if (_configuredBaseUrl.trim().isNotEmpty) {
      add(_configuredBaseUrl);
    }
    if (_configuredBaseUrls.trim().isNotEmpty) {
      for (final part in _configuredBaseUrls.split(RegExp(r'[\s,;]+'))) {
        if (part.trim().isNotEmpty) add(part);
      }
    }
    return out;
  }

  /// Dynamically discovered HTTPS teammate URLs (Firestore cache + live fetch).
  static List<String> get registryUrls => List<String>.unmodifiable(_registryUrls);

  /// Platform default used before or when discovery finds nothing.
  static String get platformFallback {
    if (!kIsWeb && Platform.isAndroid) {
      return 'http://10.0.2.2:$defaultPort';
    }
    return 'http://127.0.0.1:$defaultPort';
  }

  /// Normalizes a base URL by trimming whitespace and trailing slashes.
  static String _normalize(String url) => url.trim().replaceAll(RegExp(r'/+$'), '');

  /// Validates dynamic registry URLs: allows only `https://` public endpoints.
  @visibleForTesting
  static String? sanitizeRegistryUrl(String raw) {
    final norm = _normalize(raw);
    if (norm.isEmpty) return null;
    final uri = Uri.tryParse(norm);
    if (uri == null || uri.scheme.toLowerCase() != 'https' || uri.host.isEmpty) {
      return null;
    }
    return norm;
  }

  /// Places [url] in temporary cooldown so failover immediately picks another node.
  static void markFailed(
    String url, {
    Duration cooldown = const Duration(seconds: 60),
  }) {
    final norm = _normalize(url);
    if (norm.isEmpty) return;
    _cooldowns[norm] = DateTime.now().add(cooldown);
    if (_active == norm) {
      _active = null;
    }
  }

  /// Whether [url] is currently in failure cooldown.
  static bool isCoolingDown(String url) {
    final norm = _normalize(url);
    final until = _cooldowns[norm];
    if (until == null) return false;
    if (DateTime.now().isAfter(until)) {
      _cooldowns.remove(norm);
      return false;
    }
    return true;
  }

  /// Whether a request error justifies failing over to another backend server.
  static bool isFailoverWorthyError(Object error) {
    final low = error.toString().toLowerCase();
    return low.contains('http 502') ||
        low.contains('http 503') ||
        low.contains('http 504') ||
        low.contains('http 429') ||
        low.contains('status 502') ||
        low.contains('status 503') ||
        low.contains('status 504') ||
        low.contains('status 429') ||
        low.contains('socketexception') ||
        low.contains('timeoutexception') ||
        low.contains('connection closed') ||
        low.contains('connection refused') ||
        low.contains('connection reset') ||
        low.contains('handshake') ||
        low.contains('failed host lookup');
  }

  /// Candidate URLs in priority order for the given [saved] URL, [dynamicUrls],
  /// and device [localIps].
  static List<String> candidates({
    String? saved,
    List<String>? dynamicUrls,
    List<String> localIps = const <String>[],
    bool includeDefaultPool = true,
  }) {
    final urls = <String>[];
    void add(String? url) {
      if (url == null) return;
      final normalized = _normalize(url);
      if (normalized.isNotEmpty && !urls.contains(normalized)) {
        urls.add(normalized);
      }
    }

    for (final u in configuredPool) {
      add(u);
    }
    if (includeDefaultPool) {
      for (final u in defaultFailoverPool) {
        add(u);
      }
    }
    for (final u in (dynamicUrls ?? _registryUrls)) {
      add(sanitizeRegistryUrl(u));
    }
    add(saved);
    add('http://127.0.0.1:$defaultPort');
    add('http://127.0.0.1:$reversePort');
    add('http://10.0.2.2:$defaultPort');
    add('http://10.0.2.2:$reversePort');
    for (final ip in localIps) {
      for (final host in _subnetHosts(ip)) {
        add('http://$host:$defaultPort');
      }
    }
    return urls;
  }

  /// Generates the usable host addresses of the `/24` subnet containing [ip].
  static List<String> _subnetHosts(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return const <String>[];
    final a = int.tryParse(parts[0]);
    if (a == null) return const <String>[];
    final isPrivate = a == 10 || (a == 192 && parts[1] == '168') || a == 172;
    if (!isPrivate) return const <String>[];
    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
    return <String>[for (int i = 1; i <= 254; i++) '$prefix.$i'];
  }

  static Future<String?> _readStorageSafe(String key, Duration timeout) async {
    try {
      return await _storage.read(key).timeout(timeout);
    } catch (_) {
      return null;
    }
  }

  static Future<void> _refreshRegistryIfNeeded({
    bool hydrateCache = true,
  }) async {
    if (_registryFetchedAt != null &&
        DateTime.now().difference(_registryFetchedAt!) < _registryTtl) {
      return;
    }
    _registryFetchedAt = DateTime.now();

    // Hydrate cached teammate URLs first so offline cold starts know the full pool.
    if (hydrateCache && _registryUrls.isEmpty) {
      final raw = await _readStorageSafe(
        registryCacheKey,
        const Duration(milliseconds: 600),
      );
      if (raw != null && raw.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is List) {
            _registryUrls = decoded
                .map((e) => sanitizeRegistryUrl(e.toString()))
                .whereType<String>()
                .toList(growable: false);
          }
        } catch (_) {}
      }
    }

    try {
      if (Firebase.apps.isEmpty || FirebaseAuth.instance.currentUser == null) {
        return;
      }
      final doc = await FirebaseFirestore.instance
          .collection('app_config')
          .doc('backend_nodes')
          .get()
          .timeout(const Duration(seconds: 3));
      final data = doc.data();
      final rawUrls = data?['urls'];
      if (rawUrls is List) {
        final clean = <String>[];
        for (final entry in rawUrls) {
          final safe = sanitizeRegistryUrl(entry.toString());
          if (safe != null && !clean.contains(safe)) {
            clean.add(safe);
          }
        }
        _registryUrls = clean;
        try {
          await _storage
              .write(registryCacheKey, jsonEncode(clean))
              .timeout(const Duration(milliseconds: 800));
        } catch (_) {}
      }
    } catch (_) {
      // Registry is strictly optional; fall back to configured/default pool.
    }
  }

  /// Probes candidates in priority order and returns the first healthy URL.
  static Future<String?> discover({
    Duration timeout = const Duration(milliseconds: 1200),
    bool scanLocalNetwork = true,
  }) {
    final existing = _pending;
    if (existing != null) return existing;
    final future = _discoverInternal(
      timeout: timeout,
      scanLocalNetwork: scanLocalNetwork,
    );
    _pending = future;
    return future.whenComplete(() {
      if (identical(_pending, future)) _pending = null;
    });
  }

  /// Marks [failedUrl] temporarily unavailable and selects the next healthy server
  /// from the priority pool (your PC, teammates' servers, or LAN).
  static Future<String?> failoverFrom(
    String failedUrl, {
    Set<String> exclude = const <String>{},
    Duration cooldown = const Duration(seconds: 60),
    Duration timeout = const Duration(seconds: 6),
    bool scanLocalNetwork = true,
  }) async {
    markFailed(failedUrl, cooldown: cooldown);
    final blocked = <String>{
      _normalize(failedUrl),
      for (final e in exclude) _normalize(e),
    };
    return _discoverInternal(
      timeout: timeout,
      scanLocalNetwork: scanLocalNetwork,
      exclude: blocked,
    );
  }

  /// Runs a fresh discovery pass, bypassing any in-flight or cached result.
  static Future<String?> refresh({
    Duration timeout = const Duration(milliseconds: 1200),
    bool scanLocalNetwork = true,
  }) {
    return _discoverInternal(
      timeout: timeout,
      scanLocalNetwork: scanLocalNetwork,
    );
  }

  static Future<String?> _discoverInternal({
    required Duration timeout,
    required bool scanLocalNetwork,
    Set<String> exclude = const <String>{},
  }) async {
    final results = await Future.wait<Object?>(<Future<Object?>>[
      _readStorageSafe(storageKey, const Duration(milliseconds: 600)),
      _refreshRegistryIfNeeded(),
    ]);
    final saved = results.first as String?;

    // Try high-priority remote HTTPS nodes strictly in priority order first
    // (generous timeout handles Nepal 4G + Tailscale Funnel TLS handshakes).
    final remoteTimeout = timeout > const Duration(seconds: 8)
        ? timeout
        : const Duration(seconds: 8);
    final priorityNodes = <String>[
      ...configuredPool,
      ...defaultFailoverPool,
      ..._registryUrls,
    ];
    final seenPriority = <String>{};
    for (final raw in priorityNodes) {
      final norm = _normalize(raw);
      if (norm.isEmpty ||
          !seenPriority.add(norm) ||
          exclude.contains(norm) ||
          isCoolingDown(norm)) {
        continue;
      }
      if (await isHealthy(norm, timeout: remoteTimeout)) {
        return _remember(norm);
      }
    }

    final fast = candidates(saved: saved)
        .where((u) => !exclude.contains(u) && !isCoolingDown(u) && !seenPriority.contains(u))
        .toList(growable: false);
    final fastHit = await _firstHealthy(fast, timeout: timeout);
    if (fastHit != null) {
      return _remember(fastHit);
    }

    if (!scanLocalNetwork || kIsWeb || !Platform.isAndroid) {
      return null;
    }

    List<String> localIps;
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      localIps = <String>[
        for (final interface in interfaces)
          for (final address in interface.addresses) address.address,
      ];
    } catch (_) {
      return null;
    }

    final lanCandidates = candidates(saved: null, localIps: localIps)
        .where((u) => !exclude.contains(u) && !seenPriority.contains(u) && !fast.contains(u))
        .toList(growable: false);
    if (lanCandidates.isEmpty) return null;

    final lanHit = await _firstHealthy(
      lanCandidates,
      timeout: const Duration(milliseconds: 350),
      concurrency: 64,
    );
    if (lanHit != null) return _remember(lanHit);
    return null;
  }

  static Future<String?> _remember(String url) async {
    final normalized = _normalize(url);
    _active = normalized;
    try {
      await _storage
          .write(storageKey, normalized)
          .timeout(const Duration(seconds: 1));
    } catch (_) {
      // Persistence is best-effort; the in-memory value still applies.
    }
    return normalized;
  }

  static Future<String?> _firstHealthy(
    List<String> urls, {
    required Duration timeout,
    int concurrency = 8,
  }) async {
    if (urls.isEmpty) return null;
    final queue = List<String>.of(urls);
    String? winner;
    Future<void> worker() async {
      while (winner == null && queue.isNotEmpty) {
        final url = queue.removeAt(0);
        if (await isHealthy(url, timeout: timeout)) {
          winner ??= url;
          return;
        }
      }
    }

    final workers = <Future<void>>[
      for (int i = 0; i < concurrency && i < urls.length; i++) worker(),
    ];
    await Future.wait(workers);
    return winner;
  }

  /// Whether [baseUrl] answers `GET /health` with HTTP 2xx and `status == "ok"`.
  static Future<bool> isHealthy(
    String baseUrl, {
    Duration timeout = const Duration(milliseconds: 800),
  }) async {
    final override = healthProbeOverride;
    if (override != null) {
      return override(_normalize(baseUrl), timeout);
    }
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client
          .getUrl(Uri.parse('${_normalize(baseUrl)}/health'))
          .timeout(timeout);
      final response = await request.close().timeout(timeout);
      final body = await response.transform(utf8.decoder).join().timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return false;
      }
      if (body.trim().isEmpty) return true;
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic> && decoded['status'] != null) {
          return decoded['status'].toString().toLowerCase() == 'ok';
        }
      } catch (_) {}
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Resets in-memory discovery state (used in unit tests).
  @visibleForTesting
  static void resetForTest({List<String>? registryUrls}) {
    _active = null;
    _pending = null;
    _cooldowns.clear();
    _registryUrls = registryUrls ?? const <String>[];
    _registryFetchedAt = registryUrls != null ? DateTime.now() : null;
    healthProbeOverride = null;
  }
}
