import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'session_service.dart';

/// Live `/health` probe result for a single Wakil backend server.
class BackendNodeStatus {
  final String url;
  final String label;
  final bool healthy;
  final int? latencyMs;
  final int? qdrantPoints;
  final String embeddingModel;
  final String version;
  final String nodeId;
  final String corpusVersion;
  final DateTime checkedAt;

  const BackendNodeStatus({
    required this.url,
    required this.label,
    required this.healthy,
    this.latencyMs,
    this.qdrantPoints,
    this.embeddingModel = '',
    this.version = '',
    this.nodeId = '',
    this.corpusVersion = '',
    required this.checkedAt,
  });
}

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

  /// Storage key persisting server selection mode (`auto` | `manual`).
  static const String selectionModeKey = 'wakil_backend_selection_mode_v1';

  /// Storage key persisting the admin-chosen manual server URL.
  static const String manualUrlKey = 'wakil_backend_manual_url_v1';

  /// Storage key persisting custom server URLs added from the Admin UI.
  static const String customUrlsKey = 'wakil_backend_custom_urls_v1';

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
  static bool _adminCanSwitch = false;
  static String _selectionMode = 'auto';
  static String? _manualUrl;
  static List<String> _customUrls = const <String>[];
  static List<BackendNodeStatus> _lastProbeResults = const <BackendNodeStatus>[];
  static Future<String?>? _pending;
  static final Map<String, DateTime> _cooldowns = <String, DateTime>{};
  static List<String> _registryUrls = const <String>[];
  static DateTime? _registryFetchedAt;
  static const Duration _registryTtl = Duration(minutes: 5);

  /// Test-only hook overriding `isHealthy` probes.
  @visibleForTesting
  static Future<bool> Function(String baseUrl, Duration timeout)? healthProbeOverride;

  /// Test-only hook overriding full latency probe results in `probeNode` / `probeAllNodes`.
  @visibleForTesting
  static Future<BackendNodeStatus> Function(String baseUrl, Duration timeout)? nodeProbeOverride;

  /// Memoized secure storage shared across launches.
  static final SecureKeyValueStore _storage = ResilientSecureStorage();

  /// Last confirmed reachable backend URL (normalized, no trailing slash).
  static String? get active => _active;

  /// Whether the signed-in account is allowed to manually pin a backend server.
  static bool get adminCanSwitch => _adminCanSwitch;

  /// Whether auto best-latency server selection is active (`false` = manual).
  /// Non-admin accounts are ALWAYS forced into auto mode.
  static bool get isAutoMode => !_adminCanSwitch || _selectionMode != 'manual';

  /// Applies the signed-in user's role policy: non-admins are ALWAYS auto,
  /// while admins may manually switch/pin servers in the Admin Console.
  static Future<String?> setRolePolicy({
    required bool isAdmin,
    bool reprobe = false,
  }) async {
    _adminCanSwitch = isAdmin;
    if (reprobe || _active == null || isCoolingDown(_active!)) {
      return discover(
        timeout: const Duration(milliseconds: 2500),
        scanLocalNetwork: false,
      );
    }
    return _active;
  }

  /// Synchronous best server URL that skips any server currently in cooldown.
  static String bestImmediateUrl() {
    final activeUrl = _active;
    if (activeUrl != null && activeUrl.isNotEmpty && !isCoolingDown(activeUrl)) {
      return activeUrl;
    }
    final override = configuredOverride;
    if (override != null && override.isNotEmpty && !isCoolingDown(override)) {
      return override;
    }
    for (final node in _lastProbeResults) {
      if (node.healthy && !isCoolingDown(node.url)) {
        return node.url;
      }
    }
    final pool = <String>[
      ...defaultFailoverPool,
      ..._registryUrls,
      ..._customUrls,
    ];
    for (final raw in pool) {
      final norm = _normalize(raw);
      if (norm.isNotEmpty && !isCoolingDown(norm)) {
        return norm;
      }
    }
    return defaultFailoverPool.first;
  }

  /// Current server selection mode (`auto` or `manual`).
  static String get selectionMode => _selectionMode;

  /// Manually pinned backend server URL when [isAutoMode] is `false`.
  static String? get manualUrl => _manualUrl;

  /// Custom URLs added manually in Admin Console.
  static List<String> get customUrls => List<String>.unmodifiable(_customUrls);

  /// Most recent latency probe snapshot sorted fastest-healthy first.
  static List<BackendNodeStatus> get lastProbeResults =>
      List<BackendNodeStatus>.unmodifiable(_lastProbeResults);

  /// Short human-readable label for a backend server URL.
  static String nodeLabel(String url) {
    final norm = _normalize(url).toLowerCase();
    if (norm.contains('homelab.taild48847.ts.net')) return 'Homelab (Primary)';
    if (norm.contains('desktop-3ep8fpk.taila38ac5.ts.net')) return 'Desktop PC (Backup)';
    if (norm.contains('127.0.0.1') || norm.contains('localhost')) return 'Localhost';
    if (norm.contains('10.0.2.2')) return 'Android Emulator';
    final uri = Uri.tryParse(norm);
    if (uri != null && uri.host.isNotEmpty) {
      return uri.host;
    }
    return url;
  }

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

  /// Clears failure cooldown when a server answers healthy again.
  static void markHealthy(String url) {
    final norm = _normalize(url);
    if (norm.isEmpty) return;
    _cooldowns.remove(norm);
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
        low.contains('http 520') ||
        low.contains('http 521') ||
        low.contains('http 522') ||
        low.contains('http 523') ||
        low.contains('http 524') ||
        low.contains('http 530') ||
        low.contains('http 429') ||
        low.contains('status 502') ||
        low.contains('status 503') ||
        low.contains('status 504') ||
        low.contains('status 429') ||
        low.contains('socketexception') ||
        low.contains('timeoutexception') ||
        low.contains('timed out') ||
        low.contains('oserror') ||
        low.contains('clientexception') ||
        low.contains('network is unreachable') ||
        low.contains('no route to host') ||
        low.contains('connection closed') ||
        low.contains('connection refused') ||
        low.contains('connection reset') ||
        low.contains('connection terminated') ||
        low.contains('broken pipe') ||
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

  static Future<void> _hydrateSelectionPrefs() async {
    final reads = await Future.wait<String?>(<Future<String?>>[
      _readStorageSafe(selectionModeKey, const Duration(milliseconds: 400)),
      _readStorageSafe(manualUrlKey, const Duration(milliseconds: 400)),
      _readStorageSafe(customUrlsKey, const Duration(milliseconds: 400)),
    ]);
    final mode = (reads[0] ?? '').trim().toLowerCase();
    if (mode == 'manual' || mode == 'auto') {
      _selectionMode = mode;
    }
    final manual = (reads[1] ?? '').trim();
    if (manual.isNotEmpty) {
      _manualUrl = _normalize(manual);
    }
    final rawCustom = (reads[2] ?? '').trim();
    if (rawCustom.isNotEmpty && _customUrls.isEmpty) {
      try {
        final decoded = jsonDecode(rawCustom);
        if (decoded is List) {
          _customUrls = decoded
              .map((e) => _normalize(e.toString()))
              .where((e) => e.startsWith('https://') || e.startsWith('http://'))
              .toList(growable: false);
        }
      } catch (_) {}
    }
  }

  /// Adds a custom backend URL to the probed pool and persists it locally.
  static Future<String?> addCustomServer(String rawUrl) async {
    final norm = _normalize(rawUrl);
    final uri = Uri.tryParse(norm);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'https' && uri.scheme != 'http')) {
      return null;
    }
    if (!_customUrls.contains(norm)) {
      _customUrls = <String>[..._customUrls, norm];
      try {
        await _storage
            .write(customUrlsKey, jsonEncode(_customUrls))
            .timeout(const Duration(milliseconds: 800));
      } catch (_) {}
    }
    return norm;
  }

  /// Enables automatic best-latency server selection and switches immediately
  /// to the fastest healthy server.
  static Future<String?> setAutoMode({
    Duration timeout = const Duration(seconds: 6),
    bool reprobe = true,
  }) async {
    _selectionMode = 'auto';
    _manualUrl = null;
    try {
      await Future.wait(<Future<void>>[
        _storage.write(selectionModeKey, 'auto').timeout(const Duration(milliseconds: 600)),
        _storage.delete(manualUrlKey).timeout(const Duration(milliseconds: 600)),
      ]);
    } catch (_) {}
    final results = reprobe || _lastProbeResults.isEmpty
        ? await probeAllNodes(timeout: timeout)
        : _lastProbeResults;
    final best = results.where((n) => n.healthy).firstOrNull;
    if (best != null) {
      return _remember(best.url);
    }
    return _discoverInternal(timeout: timeout, scanLocalNetwork: false);
  }

  /// Pins [url] as the preferred server (manual mode — admin only) and switches immediately.
  /// Non-admin accounts are always kept in auto best-latency mode.
  static Future<String> setManualServer(String url) async {
    if (!_adminCanSwitch) {
      final best = await setAutoMode();
      return best ?? bestImmediateUrl();
    }
    final norm = _normalize(url);
    _selectionMode = 'manual';
    _manualUrl = norm;
    _cooldowns.remove(norm);
    await _remember(norm);
    try {
      await Future.wait(<Future<void>>[
        _storage.write(selectionModeKey, 'manual').timeout(const Duration(milliseconds: 600)),
        _storage.write(manualUrlKey, norm).timeout(const Duration(milliseconds: 600)),
      ]);
    } catch (_) {}
    return norm;
  }

  /// Probes a single server URL and measures exact `GET /health` latency in ms.
  /// Offline/unreachable servers are rejected immediately and placed in cooldown.
  static Future<BackendNodeStatus> probeNode(
    String baseUrl, {
    Duration timeout = const Duration(milliseconds: 2500),
  }) async {
    final norm = _normalize(baseUrl);
    final nodeOverride = nodeProbeOverride;
    if (nodeOverride != null) {
      final res = await nodeOverride(norm, timeout);
      if (res.healthy) {
        markHealthy(norm);
      } else {
        markFailed(norm);
      }
      return res;
    }
    final boolOverride = healthProbeOverride;
    if (boolOverride != null) {
      final sw = Stopwatch()..start();
      final ok = await boolOverride(norm, timeout);
      sw.stop();
      if (ok) {
        markHealthy(norm);
      } else {
        markFailed(norm);
      }
      return BackendNodeStatus(
        url: norm,
        label: nodeLabel(norm),
        healthy: ok,
        latencyMs: ok ? sw.elapsedMilliseconds : null,
        checkedAt: DateTime.now(),
      );
    }

    final client = HttpClient()..connectionTimeout = timeout;
    final sw = Stopwatch()..start();
    try {
      final request = await client
          .getUrl(Uri.parse('$norm/health'))
          .timeout(timeout);
      final response = await request.close().timeout(timeout);
      final body = await response.transform(utf8.decoder).join().timeout(timeout);
      sw.stop();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        markFailed(norm);
        return BackendNodeStatus(
          url: norm,
          label: nodeLabel(norm),
          healthy: false,
          checkedAt: DateTime.now(),
        );
      }
      int? pts;
      String emb = '';
      String ver = '';
      String nodeId = '';
      String corpusVer = '';
      var ok = true;
      if (body.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(body);
          if (decoded is Map<String, dynamic>) {
            if (decoded['status'] != null) {
              ok = decoded['status'].toString().toLowerCase() == 'ok';
            }
            if (decoded['qdrant_points'] is num) {
              pts = (decoded['qdrant_points'] as num).toInt();
            }
            emb = (decoded['embedding_model'] ?? '').toString();
            ver = (decoded['version'] ?? '').toString();
            nodeId = (decoded['node_id'] ?? '').toString();
            corpusVer = (decoded['corpus_version'] ?? '').toString();
          }
        } catch (_) {}
      }
      if (ok) {
        markHealthy(norm);
      } else {
        markFailed(norm);
      }
      return BackendNodeStatus(
        url: norm,
        label: nodeLabel(norm),
        healthy: ok,
        latencyMs: ok ? sw.elapsedMilliseconds : null,
        qdrantPoints: pts,
        embeddingModel: emb,
        version: ver,
        nodeId: nodeId,
        corpusVersion: corpusVer,
        checkedAt: DateTime.now(),
      );
    } catch (_) {
      markFailed(norm);
      return BackendNodeStatus(
        url: norm,
        label: nodeLabel(norm),
        healthy: false,
        checkedAt: DateTime.now(),
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Probes every known server in parallel, sorting healthy servers by lowest latency first.
  static Future<List<BackendNodeStatus>> probeAllNodes({
    Duration timeout = const Duration(milliseconds: 2500),
    bool includeLoopback = false,
  }) async {
    await Future.wait<void>(<Future<void>>[
      _hydrateSelectionPrefs(),
      _refreshRegistryIfNeeded(),
    ]);
    final urls = <String>[];
    void add(String? raw) {
      if (raw == null) return;
      final norm = _normalize(raw);
      if (norm.isNotEmpty && !urls.contains(norm)) urls.add(norm);
    }

    for (final u in configuredPool) {
      add(u);
    }
    for (final u in defaultFailoverPool) {
      add(u);
    }
    for (final u in _registryUrls) {
      add(sanitizeRegistryUrl(u));
    }
    for (final u in _customUrls) {
      add(u);
    }
    add(_manualUrl);
    add(_active);
    if (includeLoopback || kDebugMode) {
      add('http://127.0.0.1:$defaultPort');
      add('http://10.0.2.2:$defaultPort');
    }

    final indexed = await Future.wait<({int idx, BackendNodeStatus status})>(
      <Future<({int idx, BackendNodeStatus status})>>[
        for (var i = 0; i < urls.length; i++)
          probeNode(urls[i], timeout: timeout).then((s) => (idx: i, status: s)),
      ],
    );
    indexed.sort((a, b) {
      if (a.status.healthy != b.status.healthy) {
        return a.status.healthy ? -1 : 1;
      }
      if (a.status.healthy && b.status.healthy) {
        final la = a.status.latencyMs ?? 999999;
        final lb = b.status.latencyMs ?? 999999;
        if (la != lb) return la.compareTo(lb);
      }
      return a.idx.compareTo(b.idx);
    });
    _lastProbeResults = indexed.map((e) => e.status).toList(growable: false);
    return _lastProbeResults;
  }

  static Future<String?> _discoverInternal({
    required Duration timeout,
    required bool scanLocalNetwork,
    Set<String> exclude = const <String>{},
  }) async {
    final results = await Future.wait<Object?>(<Future<Object?>>[
      _readStorageSafe(storageKey, const Duration(milliseconds: 600)),
      _refreshRegistryIfNeeded(),
      _hydrateSelectionPrefs(),
    ]);
    final saved = results.first as String?;

    final remoteTimeout = timeout > const Duration(seconds: 3)
        ? const Duration(seconds: 3)
        : timeout;

    // Respect manual pin ONLY for admin accounts and only if not cooling down/excluded.
    final pinned = _manualUrl;
    if (_adminCanSwitch &&
        _selectionMode == 'manual' &&
        pinned != null &&
        pinned.isNotEmpty &&
        !exclude.contains(pinned) &&
        !isCoolingDown(pinned)) {
      final status = await probeNode(pinned, timeout: remoteTimeout);
      if (status.healthy) {
        return _remember(pinned);
      }
      // Offline manual pin rejected immediately; fall through to healthy backups.
    }

    // Auto mode: probe priority remote HTTPS nodes in parallel and pick lowest latency.
    final priorityNodes = <String>[
      ...configuredPool,
      ...defaultFailoverPool,
      ..._registryUrls,
      ..._customUrls,
    ];
    final seenPriority = <String>{};
    final eligiblePriority = <String>[];
    for (final raw in priorityNodes) {
      final norm = _normalize(raw);
      if (norm.isEmpty ||
          !seenPriority.add(norm) ||
          exclude.contains(norm) ||
          isCoolingDown(norm)) {
        continue;
      }
      eligiblePriority.add(norm);
    }
    if (eligiblePriority.isNotEmpty) {
      final probed = await Future.wait<({int idx, BackendNodeStatus status})>(
        <Future<({int idx, BackendNodeStatus status})>>[
          for (var i = 0; i < eligiblePriority.length; i++)
            probeNode(eligiblePriority[i], timeout: remoteTimeout)
                .then((s) => (idx: i, status: s)),
        ],
      );
      probed.sort((a, b) {
        if (a.status.healthy != b.status.healthy) {
          return a.status.healthy ? -1 : 1;
        }
        if (a.status.healthy && b.status.healthy) {
          final la = a.status.latencyMs ?? 999999;
          final lb = b.status.latencyMs ?? 999999;
          if (la != lb) return la.compareTo(lb);
        }
        return a.idx.compareTo(b.idx);
      });
      _lastProbeResults = probed.map((e) => e.status).toList(growable: false);
      final fastest = probed.where((e) => e.status.healthy).firstOrNull;
      if (fastest != null) {
        return _remember(fastest.status.url);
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
    final norm = _normalize(baseUrl);
    final override = healthProbeOverride;
    if (override != null) {
      final ok = await override(norm, timeout);
      if (ok) {
        markHealthy(norm);
      } else {
        markFailed(norm);
      }
      return ok;
    }
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client
          .getUrl(Uri.parse('$norm/health'))
          .timeout(timeout);
      final response = await request.close().timeout(timeout);
      final body = await response.transform(utf8.decoder).join().timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        markFailed(norm);
        return false;
      }
      if (body.trim().isEmpty) {
        markHealthy(norm);
        return true;
      }
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic> && decoded['status'] != null) {
          final ok = decoded['status'].toString().toLowerCase() == 'ok';
          if (ok) {
            markHealthy(norm);
          } else {
            markFailed(norm);
          }
          return ok;
        }
      } catch (_) {}
      markHealthy(norm);
      return true;
    } catch (_) {
      markFailed(norm);
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Resets in-memory discovery state (used in unit tests).
  @visibleForTesting
  static void resetForTest({List<String>? registryUrls, bool adminCanSwitch = false}) {
    _active = null;
    _adminCanSwitch = adminCanSwitch;
    _selectionMode = 'auto';
    _manualUrl = null;
    _customUrls = const <String>[];
    _lastProbeResults = const <BackendNodeStatus>[];
    _pending = null;
    _cooldowns.clear();
    _registryUrls = registryUrls ?? const <String>[];
    _registryFetchedAt = registryUrls != null ? DateTime.now() : null;
    healthProbeOverride = null;
    nodeProbeOverride = null;
  }
}
