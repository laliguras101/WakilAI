import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'session_service.dart';

/// Server-originated activeness poll published to Firestore `app_config/backend_nodes`.
class BackendActivenessPoll {
  final String url;
  final String nodeId;
  final bool active;
  final String status;
  final DateTime lastPollAt;
  final String rawLastPollAt;
  final String corpusVersion;

  const BackendActivenessPoll({
    required this.url,
    required this.nodeId,
    required this.active,
    required this.status,
    required this.lastPollAt,
    required this.rawLastPollAt,
    this.corpusVersion = '',
  });

  bool get isFreshAndActive {
    if (!active || status.toLowerCase() != 'ok') return false;
    return DateTime.now().toUtc().difference(lastPollAt.toUtc()) <=
        BackendDiscovery.activePollFreshness;
  }
}

/// Live `/health` probe result for a single Wakil backend server.
class BackendNodeStatus {
  final String url;
  final String label;
  final bool healthy;
  final bool disabled;
  final bool awaitingPoll;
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
    this.disabled = false,
    this.awaitingPoll = false,
    this.latencyMs,
    this.qdrantPoints,
    this.embeddingModel = '',
    this.version = '',
    this.nodeId = '',
    this.corpusVersion = '',
    required this.checkedAt,
  });
}

/// Equal-priority, latency-only discovery & failover pool for Wakil FastAPI servers.
///
/// Rules:
/// - **No primary, no secondary.** Every known backend server has equal priority.
///   In auto mode, measured `GET /health` latency (ms) is the only ranking factor.
/// - **Fail-fast disable until server poll.** The instant a server fails a request
///   or health check (or emits `active: false`), it is disabled immediately and
///   excluded from routing until that server sends a newer fresh `active: true`
///   activeness poll (published to Firestore `app_config/backend_nodes.nodes`).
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

  /// Equal-priority seed nodes (no primary, no secondary; latency picks the winner).
  static const List<String> defaultFailoverPool = <String>[
    'https://desktop-3ep8fpk.taila38ac5.ts.net',
    'https://homelab.taild48847.ts.net',
  ];

  /// Maximum age for a server-sent activeness poll to be considered live (server polls every 25s).
  static const Duration activePollFreshness = Duration(seconds: 90);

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
  static final Map<String, ({DateTime disabledAt, String? prevPollAt})> _disabledNodes =
      <String, ({DateTime disabledAt, String? prevPollAt})>{};
  static final Map<String, BackendActivenessPoll> _serverPolls =
      <String, BackendActivenessPoll>{};
  static StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _pollSub;
  static List<String> _registryUrls = const <String>[];
  static DateTime? _registryFetchedAt;
  static const Duration _registryTtl = Duration(seconds: 15);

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

  /// Synchronous best server URL: strictly lowest measured latency among enabled servers.
  static String bestImmediateUrl() {
    // 1. Prefer the lowest-latency healthy non-disabled server from the latest probe snapshot.
    BackendNodeStatus? fastest;
    for (final node in _lastProbeResults) {
      if (!node.healthy || isDisabled(node.url)) continue;
      if (fastest == null ||
          (node.latencyMs ?? 999999) < (fastest.latencyMs ?? 999999)) {
        fastest = node;
      }
    }
    if (fastest != null) {
      return fastest.url;
    }
    // 2. Otherwise honor current active URL only if not disabled.
    final activeUrl = _active;
    if (activeUrl != null && activeUrl.isNotEmpty && !isDisabled(activeUrl)) {
      return activeUrl;
    }
    // 3. Otherwise prefer any enabled node that has sent a fresh active poll.
    for (final poll in _serverPolls.values) {
      if (poll.isFreshAndActive && !isDisabled(poll.url)) {
        return poll.url;
      }
    }
    final override = configuredOverride;
    if (override != null && override.isNotEmpty && !isDisabled(override)) {
      return override;
    }
    final pool = <String>[
      ...defaultFailoverPool,
      ..._registryUrls,
      ..._customUrls,
    ];
    for (final raw in pool) {
      final norm = _normalize(raw);
      if (norm.isNotEmpty && !isDisabled(norm)) {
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

  /// Short human-readable label for a backend server URL (equal priority — no primary/backup).
  static String nodeLabel(String url) {
    final norm = _normalize(url).toLowerCase();
    if (norm.contains('homelab.taild48847.ts.net')) return 'Homelab';
    if (norm.contains('desktop-3ep8fpk.taila38ac5.ts.net')) return 'Desktop PC';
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

  /// Immediately disables [url] until that server sends a newer fresh `active: true` poll.
  /// (No automatic retry timer expires this disable state.)
  static void markFailed(
    String url, {
    Duration? cooldown,
  }) {
    final norm = _normalize(url);
    if (norm.isEmpty) return;
    final prev = _disabledNodes[norm];
    final latestPoll = _serverPolls[norm]?.rawLastPollAt;
    _disabledNodes[norm] = (
      disabledAt: prev?.disabledAt ?? DateTime.now().toUtc(),
      prevPollAt: prev?.prevPollAt ?? latestPoll,
    );
    if (_active == norm) {
      _active = null;
    }
    _lastProbeResults = _lastProbeResults
        .map(
          (n) => n.url == norm
              ? BackendNodeStatus(
                  url: n.url,
                  label: n.label,
                  healthy: false,
                  disabled: true,
                  awaitingPoll: true,
                  qdrantPoints: n.qdrantPoints,
                  embeddingModel: n.embeddingModel,
                  version: n.version,
                  nodeId: n.nodeId,
                  corpusVersion: n.corpusVersion,
                  checkedAt: DateTime.now(),
                )
              : n,
        )
        .toList(growable: false);
  }

  /// Marks an enabled server healthy (does NOT re-enable a disabled server awaiting a poll).
  static void markHealthy(String url) {
    final norm = _normalize(url);
    if (norm.isEmpty) return;
    if (_disabledNodes.containsKey(norm)) {
      // Disabled servers must first send an active server poll before re-joining rotation.
      return;
    }
  }

  /// Records a server-originated activeness poll and enables/disables the node accordingly.
  /// Returns `true` if a previously disabled node was re-enabled by this poll.
  static bool recordServerActivenessPoll(BackendActivenessPoll poll) {
    final norm = sanitizeRegistryUrl(poll.url) ?? _normalize(poll.url);
    if (norm.isEmpty) return false;
    final prevStored = _serverPolls[norm];
    if (prevStored != null && poll.lastPollAt.isBefore(prevStored.lastPollAt)) {
      return false;
    }
    _serverPolls[norm] = poll;
    if (!poll.active || poll.status.toLowerCase() != 'ok') {
      markFailed(norm);
      return false;
    }
    final disabled = _disabledNodes[norm];
    if (disabled == null) {
      return false;
    }
    if (!poll.isFreshAndActive) {
      return false;
    }
    // Re-enable ONLY when the server sent a strictly newer active poll than what we had when disabled.
    if (disabled.prevPollAt != null && disabled.prevPollAt!.isNotEmpty) {
      if (poll.rawLastPollAt == disabled.prevPollAt) return false;
      final prevDt = DateTime.tryParse(disabled.prevPollAt!.replaceAll('Z', '+00:00'));
      if (prevDt != null && !poll.lastPollAt.isAfter(prevDt)) {
        return false;
      }
    } else {
      // Allow small clock skew (2s) when no prior poll existed at disable time.
      if (poll.lastPollAt.isBefore(disabled.disabledAt.subtract(const Duration(seconds: 2)))) {
        return false;
      }
    }
    _disabledNodes.remove(norm);
    return true;
  }

  /// Whether [url] is currently disabled awaiting a server activeness poll.
  static bool isDisabled(String url) => _disabledNodes.containsKey(_normalize(url));

  /// Alias retained for callers checking whether [url] is unavailable.
  static bool isCoolingDown(String url) => isDisabled(url);

  /// Most recent activeness poll received for [url], if any.
  static BackendActivenessPoll? latestPollFor(String url) =>
      _serverPolls[_normalize(url)];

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

  static void _applyRegistryDocument(Map<String, dynamic>? data) {
    if (data == null) return;
    final rawUrls = data['urls'];
    if (rawUrls is List) {
      final clean = <String>[];
      for (final entry in rawUrls) {
        final safe = sanitizeRegistryUrl(entry.toString());
        if (safe != null && !clean.contains(safe)) {
          clean.add(safe);
        }
      }
      _registryUrls = clean;
      unawaited(() async {
        try {
          await _storage
              .write(registryCacheKey, jsonEncode(clean))
              .timeout(const Duration(milliseconds: 800));
        } catch (_) {}
      }());
    }
    final rawNodes = data['nodes'];
    if (rawNodes is Map) {
      for (final entry in rawNodes.values) {
        if (entry is! Map) continue;
        final safeUrl = sanitizeRegistryUrl((entry['url'] ?? '').toString());
        if (safeUrl == null) continue;
        final rawPoll = (entry['last_poll_at'] ?? entry['last_heartbeat_at'] ?? '').toString().trim();
        final parsed = DateTime.tryParse(rawPoll.replaceAll('Z', '+00:00'))?.toUtc();
        if (parsed == null) continue;
        recordServerActivenessPoll(
          BackendActivenessPoll(
            url: safeUrl,
            nodeId: (entry['node_id'] ?? '').toString(),
            active: entry['active'] == true,
            status: (entry['status'] ?? (entry['active'] == true ? 'ok' : 'offline')).toString(),
            lastPollAt: parsed,
            rawLastPollAt: rawPoll,
            corpusVersion: (entry['corpus_version'] ?? '').toString(),
          ),
        );
      }
    }
  }

  /// Subscribes to live Firestore server activeness polls so restarted nodes re-enable immediately.
  static void startActivenessListener() {
    if (_pollSub != null) return;
    try {
      if (Firebase.apps.isEmpty || FirebaseAuth.instance.currentUser == null) {
        return;
      }
      _pollSub = FirebaseFirestore.instance
          .collection('app_config')
          .doc('backend_nodes')
          .snapshots()
          .listen(
            (snap) {
              if (snap.exists) {
                _applyRegistryDocument(snap.data());
              }
            },
            onError: (_) {},
          );
    } catch (_) {}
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
      startActivenessListener();
      final doc = await FirebaseFirestore.instance
          .collection('app_config')
          .doc('backend_nodes')
          .get()
          .timeout(const Duration(seconds: 3));
      _applyRegistryDocument(doc.data());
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
  /// Disabled servers are NOT contacted until they first send an active server poll.
  static Future<BackendNodeStatus> probeNode(
    String baseUrl, {
    Duration timeout = const Duration(milliseconds: 2500),
  }) async {
    final norm = _normalize(baseUrl);
    if (isDisabled(norm)) {
      return BackendNodeStatus(
        url: norm,
        label: nodeLabel(norm),
        healthy: false,
        disabled: true,
        awaitingPoll: true,
        checkedAt: DateTime.now(),
      );
    }
    final nodeOverride = nodeProbeOverride;
    if (nodeOverride != null) {
      final res = await nodeOverride(norm, timeout);
      if (res.healthy) {
        markHealthy(norm);
        return res;
      } else {
        markFailed(norm);
        return BackendNodeStatus(
          url: res.url,
          label: res.label,
          healthy: false,
          disabled: true,
          awaitingPoll: true,
          qdrantPoints: res.qdrantPoints,
          embeddingModel: res.embeddingModel,
          version: res.version,
          nodeId: res.nodeId,
          corpusVersion: res.corpusVersion,
          checkedAt: res.checkedAt,
        );
      }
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
        disabled: !ok,
        awaitingPoll: !ok,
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
          disabled: true,
          awaitingPoll: true,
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
        disabled: !ok,
        awaitingPoll: !ok,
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
        disabled: true,
        awaitingPoll: true,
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
      if (a.status.awaitingPoll != b.status.awaitingPoll) {
        return a.status.awaitingPoll ? 1 : -1;
      }
      return a.status.url.compareTo(b.status.url);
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

    // Equal-priority latency race across ALL enabled remote nodes (disabled nodes wait for server poll).
    final equalNodes = <String>[
      ...configuredPool,
      ...defaultFailoverPool,
      ..._registryUrls,
      ..._customUrls,
    ];
    final seenRemote = <String>{};
    final eligibleRemote = <String>[];
    for (final raw in equalNodes) {
      final norm = _normalize(raw);
      if (norm.isEmpty ||
          !seenRemote.add(norm) ||
          exclude.contains(norm) ||
          isDisabled(norm)) {
        continue;
      }
      eligibleRemote.add(norm);
    }
    final disabledStatuses = <BackendNodeStatus>[
      for (final raw in seenRemote)
        if (isDisabled(raw))
          BackendNodeStatus(
            url: raw,
            label: nodeLabel(raw),
            healthy: false,
            disabled: true,
            awaitingPoll: true,
            checkedAt: DateTime.now(),
          ),
    ];
    if (eligibleRemote.isNotEmpty) {
      final probed = await Future.wait<BackendNodeStatus>(
        <Future<BackendNodeStatus>>[
          for (final url in eligibleRemote) probeNode(url, timeout: remoteTimeout),
        ],
      );
      final combined = <BackendNodeStatus>[...probed, ...disabledStatuses];
      combined.sort((a, b) {
        if (a.healthy != b.healthy) {
          return a.healthy ? -1 : 1;
        }
        if (a.healthy && b.healthy) {
          final la = a.latencyMs ?? 999999;
          final lb = b.latencyMs ?? 999999;
          if (la != lb) return la.compareTo(lb);
        }
        return a.url.compareTo(b.url);
      });
      _lastProbeResults = combined;
      final fastest = combined.where((s) => s.healthy).firstOrNull;
      if (fastest != null) {
        return _remember(fastest.url);
      }
    } else if (disabledStatuses.isNotEmpty) {
      _lastProbeResults = disabledStatuses;
    }

    final fast = candidates(saved: saved)
        .where((u) => !exclude.contains(u) && !isDisabled(u) && !seenRemote.contains(u))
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
        .where((u) => !exclude.contains(u) && !isDisabled(u) && !seenRemote.contains(u) && !fast.contains(u))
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
    if (isDisabled(norm)) {
      return false;
    }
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
    _disabledNodes.clear();
    _serverPolls.clear();
    unawaited(_pollSub?.cancel());
    _pollSub = null;
    _registryUrls = registryUrls ?? const <String>[];
    _registryFetchedAt = registryUrls != null ? DateTime.now() : null;
    healthProbeOverride = null;
    nodeProbeOverride = null;
  }
}
