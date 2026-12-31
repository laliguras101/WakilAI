import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'session_service.dart';
import 'wakil_http_client.dart';

/// Standard 3-state circuit breaker for each backend server node.
enum BackendCircuitState {
  /// Healthy traffic allowed.
  closed,

  /// Failing / shutdown; traffic skipped until cooldown expires or a fresh active poll arrives.
  open,

  /// Cooldown elapsed or newer active server poll arrived; one canary probe verifies reachability.
  halfOpen,
}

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

  bool isFreshAndActive({DateTime? now}) {
    if (!active || status.toLowerCase() != 'ok') return false;
    final ref = (now ?? DateTime.now()).toUtc();
    return ref.difference(lastPollAt.toUtc()) <=
        BackendDiscovery.activePollFreshness;
  }
}

/// Live `/health` probe & circuit-breaker snapshot for a single Wakil backend server.
class BackendNodeStatus {
  final String url;
  final String label;
  final bool healthy;
  final bool disabled;
  final bool awaitingPoll;
  final BackendCircuitState circuitState;
  final int? latencyMs;
  final int? ewmaLatencyMs;
  final int consecutiveFailures;
  final DateTime? retryAfter;
  final bool explicitOfflinePoll;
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
    this.circuitState = BackendCircuitState.closed,
    this.latencyMs,
    this.ewmaLatencyMs,
    this.consecutiveFailures = 0,
    this.retryAfter,
    this.explicitOfflinePoll = false,
    this.qdrantPoints,
    this.embeddingModel = '',
    this.version = '',
    this.nodeId = '',
    this.corpusVersion = '',
    required this.checkedAt,
  });

  /// Effective score used for equal-priority latency routing (EWMA preferred over raw spike).
  int get effectiveLatencyMs => ewmaLatencyMs ?? latencyMs ?? 999999;

  /// Remaining seconds before an `open` circuit permits a canary `halfOpen` probe.
  int retryInSeconds({DateTime? now}) {
    final target = retryAfter;
    if (target == null) return 0;
    final diffMs = target.toUtc().difference((now ?? DateTime.now()).toUtc()).inMilliseconds;
    if (diffMs <= 0) return 0;
    return (diffMs / 1000).ceil();
  }
}

class _NodeCircuit {
  BackendCircuitState state = BackendCircuitState.closed;
  int consecutiveFailures = 0;
  int openCount = 0;
  DateTime? openedAt;
  DateTime? retryAfter;
  String? prevPollAt;
  bool explicitOfflinePoll = false;
  double? ewmaLatencyMs;
}

/// Industry-grade, equal-priority client-side discovery & failover pool for Wakil servers.
///
/// Patterns implemented (Envoy Outlier Detection + Resilience4j + EWMA Hysteresis):
/// - **Equal priority, latency wins**: no primary/secondary labels; ranks healthy nodes
///   by smoothed **EWMA** latency (`alpha = 0.35`).
/// - **Hysteresis band**: keeps a healthy active server unless another healthy server beats
///   it by at least `max(40 ms, 20%)`, preventing route flapping across mobile networks.
/// - **3-state circuit breaker (`closed` → `open` → `halfOpen`)**:
///   - Any hard failure (`502/503/504`, connection refused, DNS error) or server `active: false`
///     poll opens the circuit immediately for bounded exponential backoff + jitter
///     (`10s → 20s → 40s → 60s` max). **Never permanently deadlocks a server.**
///   - Single transient probe blip (outside explicit shutdown/failover) transitions to
///     `open` after retry budget, or immediately recovers via a single `halfOpen` canary probe
///     when backoff expires OR a strictly newer fresh `active: true` Firestore poll arrives.
/// - **Resilient Firestore listener**: auto-reconnects on stream errors with backoff.
class BackendDiscovery {
  BackendDiscovery._();

  static const String storageKey = 'wakil_backend_base_url_v1';
  static const String registryCacheKey = 'wakil_backend_registry_urls_v1';
  static const String selectionModeKey = 'wakil_backend_selection_mode_v1';
  static const String manualUrlKey = 'wakil_backend_manual_url_v1';
  static const String customUrlsKey = 'wakil_backend_custom_urls_v1';

  static const int defaultPort = 8000;
  static const int reversePort = 8001;

  /// Equal-priority seed nodes (no primary, no secondary; EWMA latency picks the winner).
  static const List<String> defaultFailoverPool = <String>[
    'https://desktop-3ep8fpk.taila38ac5.ts.net',
    'https://homelab-1.taild48847.ts.net',
  ];

  /// Max age for a server-sent activeness poll to be considered fresh (server polls every 25s).
  static const Duration activePollFreshness = Duration(seconds: 90);

  /// Default remote `/health` timeout (covers Tailscale Funnel cold latency >3s).
  static const Duration defaultRemoteTimeout = Duration(milliseconds: 4500);

  /// Circuit-breaker exponential backoff schedule (capped to avoid long blackouts).
  static const Duration baseOpenBackoff = Duration(seconds: 10);
  static const Duration maxOpenBackoff = Duration(seconds: 60);
  static const Duration shutdownOpenBackoff = Duration(seconds: 30);

  /// EWMA smoothing factor (weights recent sample at 35%, prior history at 65%).
  static const double ewmaAlpha = 0.35;

  /// Hysteresis margin required to switch away from an already-healthy active server.
  static const double switchMinDeltaMs = 40.0;
  static const double switchMinImprovementRatio = 0.20;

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
  static final Map<String, _NodeCircuit> _circuits = <String, _NodeCircuit>{};
  static final Map<String, BackendActivenessPoll> _serverPolls =
      <String, BackendActivenessPoll>{};
  static StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _pollSub;
  static StreamSubscription<dynamic>? _netSub;
  static Timer? _listenerRetryTimer;
  static int _listenerRetryAttempt = 0;
  static List<String> _registryUrls = const <String>[];
  static DateTime? _registryFetchedAt;
  static const Duration _registryTtl = Duration(seconds: 15);
  static final Random _rng = Random();

  /// Test-only clock override for deterministic circuit-breaker & backoff tests.
  @visibleForTesting
  static DateTime Function()? clockOverride;

  /// Test-only jitter override (`0.0` disables randomness in unit tests).
  @visibleForTesting
  static double? jitterFactorOverride;

  /// Test-only hook overriding `isHealthy` probes.
  @visibleForTesting
  static Future<bool> Function(String baseUrl, Duration timeout)? healthProbeOverride;

  /// Test-only hook overriding full latency probe results in `probeNode` / `probeAllNodes`.
  @visibleForTesting
  static Future<BackendNodeStatus> Function(String baseUrl, Duration timeout)? nodeProbeOverride;

  static final SecureKeyValueStore _storage = ResilientSecureStorage();

  static DateTime _nowUtc() => (clockOverride?.call() ?? DateTime.now()).toUtc();

  static _NodeCircuit _circuitFor(String norm) =>
      _circuits.putIfAbsent(norm, _NodeCircuit.new);

  static Duration _computeOpenBackoff(int openCount, {bool explicitShutdown = false}) {
    if (explicitShutdown && openCount <= 1) {
      return shutdownOpenBackoff;
    }
    final exp = (openCount - 1).clamp(0, 4);
    final rawMs = min(
      maxOpenBackoff.inMilliseconds,
      baseOpenBackoff.inMilliseconds * (1 << exp),
    );
    final jitter = jitterFactorOverride ?? ((_rng.nextDouble() * 0.30) - 0.15);
    final jittered = (rawMs * (1.0 + jitter)).round().clamp(
          baseOpenBackoff.inMilliseconds ~/ 2,
          maxOpenBackoff.inMilliseconds,
        );
    return Duration(milliseconds: jittered);
  }

  /// Advances `open` → `halfOpen` once backoff expires (no permanent lockout!).
  static BackendCircuitState circuitStateFor(String url) {
    final norm = _normalize(url);
    final c = _circuits[norm];
    if (c == null) return BackendCircuitState.closed;
    if (c.state == BackendCircuitState.open &&
        c.retryAfter != null &&
        !_nowUtc().isBefore(c.retryAfter!)) {
      c.state = BackendCircuitState.halfOpen;
    }
    return c.state;
  }

  /// Returns smoothed EWMA latency in ms for [url] if recorded.
  static int? ewmaLatencyFor(String url) =>
      _circuits[_normalize(url)]?.ewmaLatencyMs?.round();

  static void _recordLatencySample(_NodeCircuit c, int? latencyMs) {
    if (latencyMs == null || latencyMs < 0) return;
    final sample = latencyMs.toDouble();
    final prev = c.ewmaLatencyMs;
    c.ewmaLatencyMs = prev == null
        ? sample
        : (ewmaAlpha * sample) + ((1.0 - ewmaAlpha) * prev);
  }

  /// Hysteresis guard: whether [candidate] beats [current] enough to justify switching.
  static bool shouldSwitchByLatency({
    required double currentMs,
    required double candidateMs,
  }) {
    final threshold = max(switchMinDeltaMs, currentMs * switchMinImprovementRatio);
    return candidateMs < (currentMs - threshold);
  }

  static String? get active => _active;
  static bool get adminCanSwitch => _adminCanSwitch;

  /// Non-admin accounts are ALWAYS forced into auto best-latency mode.
  static bool get isAutoMode => !_adminCanSwitch || _selectionMode != 'manual';

  static Future<String?> setRolePolicy({
    required bool isAdmin,
    bool reprobe = false,
  }) async {
    _adminCanSwitch = isAdmin;
    if (reprobe || _active == null || isCoolingDown(_active!)) {
      return discover(
        timeout: defaultRemoteTimeout,
        scanLocalNetwork: false,
      );
    }
    return _active;
  }

  /// Synchronous best server URL: strictly lowest EWMA latency among non-open servers.
  static String bestImmediateUrl() {
    BackendNodeStatus? fastestClosed;
    BackendNodeStatus? fastestHalfOpen;
    // 1. Prefer fresh & healthy closed-circuit nodes (skipping stale >90s polls if alternatives exist).
    final now = _nowUtc();
    bool isPollStale(String url) {
      final poll = _serverPolls[_normalize(url)];
      return poll != null && !poll.isFreshAndActive(now: now);
    }

    for (final node in _lastProbeResults) {
      final state = circuitStateFor(node.url);
      if (state == BackendCircuitState.open) continue;
      if (state == BackendCircuitState.closed && node.healthy) {
        if (fastestClosed == null ||
            node.effectiveLatencyMs < fastestClosed.effectiveLatencyMs) {
          fastestClosed = node;
        }
      } else if (state == BackendCircuitState.halfOpen) {
        if (fastestHalfOpen == null ||
            node.effectiveLatencyMs < fastestHalfOpen.effectiveLatencyMs) {
          fastestHalfOpen = node;
        }
      }
    }
    if (fastestClosed != null) return fastestClosed.url;

    final activeUrl = _active;
    if (activeUrl != null &&
        activeUrl.isNotEmpty &&
        circuitStateFor(activeUrl) != BackendCircuitState.open &&
        !isPollStale(activeUrl)) {
      return activeUrl;
    }

    // 2. Prefer any server with a fresh active:true Firestore poll before falling back.
    for (final poll in _serverPolls.values) {
      if (poll.isFreshAndActive(now: now) &&
          circuitStateFor(poll.url) != BackendCircuitState.open) {
        return poll.url;
      }
    }

    if (fastestHalfOpen != null) return fastestHalfOpen.url;

    final override = configuredOverride;
    if (override != null &&
        override.isNotEmpty &&
        circuitStateFor(override) != BackendCircuitState.open) {
      return override;
    }
    final pool = <String>[
      ...defaultFailoverPool,
      ..._registryUrls,
      ..._customUrls,
    ];
    for (final raw in pool) {
      final norm = _normalize(raw);
      if (norm.isNotEmpty &&
          circuitStateFor(norm) != BackendCircuitState.open &&
          !isPollStale(norm)) {
        return norm;
      }
    }
    for (final raw in pool) {
      final norm = _normalize(raw);
      if (norm.isNotEmpty && circuitStateFor(norm) != BackendCircuitState.open) {
        return norm;
      }
    }
    // All circuits are open: pick the soonest-expiring remote pool node (never dead-end).
    String? soonestUrl;
    DateTime? soonestTime;
    final preferredOrder = <String>[
      ...defaultFailoverPool,
      ..._registryUrls,
      ..._customUrls,
    ].map(_normalize).toSet();
    for (final url in preferredOrder) {
      final t = _circuits[url]?.retryAfter;
      if (t != null && (soonestTime == null || t.isBefore(soonestTime))) {
        soonestTime = t;
        soonestUrl = url;
      }
    }
    if (soonestUrl != null) return soonestUrl;
    for (final entry in _circuits.entries) {
      final t = entry.value.retryAfter;
      if (t != null && (soonestTime == null || t.isBefore(soonestTime))) {
        soonestTime = t;
        soonestUrl = entry.key;
      }
    }
    return soonestUrl ?? defaultFailoverPool.first;
  }

  static String get selectionMode => _selectionMode;
  static String? get manualUrl => _manualUrl;
  static List<String> get customUrls => List<String>.unmodifiable(_customUrls);
  static List<BackendNodeStatus> get lastProbeResults =>
      List<BackendNodeStatus>.unmodifiable(_lastProbeResults);

  /// Short human-readable label for a backend server URL (equal priority — no primary/backup).
  static String nodeLabel(String url) {
    final norm = _normalize(url).toLowerCase();
    if (norm.contains('homelab-1.taild48847.ts.net') ||
        norm.contains('homelab.taild48847.ts.net')) {
      return 'Homelab';
    }
    if (norm.contains('desktop-3ep8fpk.taila38ac5.ts.net')) return 'Desktop PC';
    if (norm.contains('127.0.0.1') || norm.contains('localhost')) return 'Localhost';
    if (norm.contains('10.0.2.2')) return 'Android Emulator';
    final uri = Uri.tryParse(norm);
    if (uri != null && uri.host.isNotEmpty) {
      return uri.host;
    }
    return url;
  }

  static String? get configuredOverride {
    final value = _configuredBaseUrl.trim();
    if (value.isEmpty) return null;
    return _normalize(value);
  }

  static List<String> get configuredPool {
    final out = <String>[];
    void add(String raw) {
      final norm = _normalize(raw);
      if (norm.isNotEmpty && !out.contains(norm)) out.add(norm);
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

  static List<String> get registryUrls => List<String>.unmodifiable(_registryUrls);

  static String get platformFallback {
    if (!kIsWeb && Platform.isAndroid) {
      return 'http://10.0.2.2:$defaultPort';
    }
    return 'http://127.0.0.1:$defaultPort';
  }

  static String _normalize(String url) => url.trim().replaceAll(RegExp(r'/+$'), '');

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

  /// Opens the circuit breaker for [url] using bounded exponential backoff + jitter.
  ///
  /// The node is skipped while `open`, then automatically transitions to `halfOpen`
  /// when `retryAfter` elapses OR immediately when a strictly newer fresh `active: true`
  /// Firestore poll arrives.
  static void markFailed(
    String url, {
    Duration? cooldown,
    bool explicitShutdown = false,
  }) {
    final norm = _normalize(url);
    if (norm.isEmpty) return;
    final now = _nowUtc();
    final c = _circuitFor(norm);
    c.consecutiveFailures += 1;
    c.openCount += 1;
    c.state = BackendCircuitState.open;
    c.openedAt = now;
    c.explicitOfflinePoll = explicitShutdown;
    c.prevPollAt = _serverPolls[norm]?.rawLastPollAt ?? c.prevPollAt;
    final backoff = cooldown ??
        _computeOpenBackoff(c.openCount, explicitShutdown: explicitShutdown);
    c.retryAfter = now.add(backoff);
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
                  circuitState: BackendCircuitState.open,
                  ewmaLatencyMs: c.ewmaLatencyMs?.round(),
                  consecutiveFailures: c.consecutiveFailures,
                  retryAfter: c.retryAfter,
                  explicitOfflinePoll: c.explicitOfflinePoll,
                  qdrantPoints: n.qdrantPoints,
                  embeddingModel: n.embeddingModel,
                  version: n.version,
                  nodeId: n.nodeId,
                  corpusVersion: n.corpusVersion,
                  checkedAt: now,
                )
              : n,
        )
        .toList(growable: false);
    _bumpState();
  }

  /// Closes the circuit breaker after a confirmed healthy probe or response.
  static void markHealthy(String url, {int? latencyMs}) {
    final norm = _normalize(url);
    if (norm.isEmpty) return;
    final c = _circuitFor(norm);
    if (c.state == BackendCircuitState.open) {
      // Caller must probe via halfOpen (or receive a newer poll / expire backoff) first.
      return;
    }
    c.state = BackendCircuitState.closed;
    c.consecutiveFailures = 0;
    c.openCount = 0;
    c.openedAt = null;
    c.retryAfter = null;
    c.explicitOfflinePoll = false;
    _recordLatencySample(c, latencyMs);
  }

  /// Records a server-originated activeness poll from Firestore.
  ///
  /// - `active: false` immediately opens the circuit (`explicitOfflinePoll = true`).
  /// - Strictly newer fresh `active: true` transitions an `open` node into `halfOpen`
  ///   so the next probe immediately verifies client-to-server reachability without
  ///   waiting out the backoff timer.
  /// - Returns `true` if this poll transitioned an `open` node into `halfOpen`.
  static bool recordServerActivenessPoll(BackendActivenessPoll poll) {
    final norm = sanitizeRegistryUrl(poll.url) ?? _normalize(poll.url);
    if (norm.isEmpty) return false;
    final prevStored = _serverPolls[norm];
    if (prevStored != null && poll.lastPollAt.isBefore(prevStored.lastPollAt)) {
      return false;
    }
    _serverPolls[norm] = poll;
    if (!poll.active || poll.status.toLowerCase() != 'ok') {
      markFailed(norm, explicitShutdown: true);
      return false;
    }
    final c = _circuits[norm];
    if (c == null || c.state != BackendCircuitState.open) {
      return false;
    }
    if (!poll.isFreshAndActive(now: _nowUtc())) {
      return false;
    }
    // Require a strictly newer poll timestamp than what was seen when the circuit opened.
    if (c.prevPollAt != null && c.prevPollAt!.isNotEmpty) {
      if (poll.rawLastPollAt == c.prevPollAt) return false;
      final prevDt = DateTime.tryParse(c.prevPollAt!.replaceAll('Z', '+00:00'))?.toUtc();
      if (prevDt != null && !poll.lastPollAt.toUtc().isAfter(prevDt)) {
        return false;
      }
    } else if (c.openedAt != null) {
      if (poll.lastPollAt
          .toUtc()
          .isBefore(c.openedAt!.subtract(const Duration(seconds: 2)))) {
        return false;
      }
    }
    // Transition open -> halfOpen (verifies real client reachability on next probe).
    c.state = BackendCircuitState.halfOpen;
    c.retryAfter = null;
    c.explicitOfflinePoll = false;
    _bumpState();
    return true;
  }

  /// Monotonic notifier bumped whenever active server, probe results, or circuit state changes.
  static final ValueNotifier<int> stateVersion = ValueNotifier<int>(0);

  static void _bumpState() {
    stateVersion.value += 1;
  }

  /// Whether [error] warrants tripping a server's circuit breaker (`429` retries
  /// on a peer without marking the server down).
  static bool shouldTripCircuit(Object error) {
    final low = error.toString().toLowerCase();
    if (low.contains('http 429') || low.contains('status 429')) {
      return false;
    }
    return isFailoverWorthyError(error);
  }

  /// Whether [url]'s circuit is currently `open` (still inside its backoff window).
  static bool isDisabled(String url) =>
      circuitStateFor(url) == BackendCircuitState.open;

  /// Alias retained for callers checking whether [url] is currently skipped.
  static bool isCoolingDown(String url) => isDisabled(url);

  static BackendActivenessPoll? latestPollFor(String url) =>
      _serverPolls[_normalize(url)];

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
        final rawPoll =
            (entry['last_poll_at'] ?? entry['last_heartbeat_at'] ?? '')
                .toString()
                .trim();
        final parsed =
            DateTime.tryParse(rawPoll.replaceAll('Z', '+00:00'))?.toUtc();
        if (parsed == null) continue;
        recordServerActivenessPoll(
          BackendActivenessPoll(
            url: safeUrl,
            nodeId: (entry['node_id'] ?? '').toString(),
            active: entry['active'] == true,
            status: (entry['status'] ??
                    (entry['active'] == true ? 'ok' : 'offline'))
                .toString(),
            lastPollAt: parsed,
            rawLastPollAt: rawPoll,
            corpusVersion: (entry['corpus_version'] ?? '').toString(),
          ),
        );
      }
    }
  }

  /// Subscribes to live Firestore server activeness polls with automatic reconnect backoff.
  static void startActivenessListener() {
    if (_pollSub != null) return;
    _listenerRetryTimer?.cancel();
    _listenerRetryTimer = null;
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
              _listenerRetryAttempt = 0;
              if (snap.exists) {
                _applyRegistryDocument(snap.data());
              }
            },
            onError: (_) {
              unawaited(_pollSub?.cancel());
              _pollSub = null;
              _scheduleListenerRetry();
            },
          );
    } catch (_) {
      _scheduleListenerRetry();
    }
  }

  static void _scheduleListenerRetry() {
    if (_listenerRetryTimer != null) return;
    final exp = _listenerRetryAttempt.clamp(0, 3);
    _listenerRetryAttempt += 1;
    final delaySec = min(30, 5 * (1 << exp));
    _listenerRetryTimer = Timer(Duration(seconds: delaySec), () {
      _listenerRetryTimer = null;
      startActivenessListener();
    });
  }

  /// Cancels the Firestore activeness stream (call on sign-out / tests).
  static void stopActivenessListener() {
    _listenerRetryTimer?.cancel();
    _listenerRetryTimer = null;
    _listenerRetryAttempt = 0;
    unawaited(_pollSub?.cancel());
    _pollSub = null;
  }

  /// Subscribes to Android ConnectivityManager transport changes (Wi-Fi <-> cellular).
  /// Flushes stale keep-alive sockets and moves non-shutdown open circuits to halfOpen.
  static void startNetworkChangeListener() {
    if (_netSub != null || kIsWeb || !Platform.isAndroid) return;
    try {
      const channel = EventChannel('np.gov.wakil.wakil_ai/network');
      _netSub = channel.receiveBroadcastStream().listen(
        (event) {
          if (event is! Map) return;
          final kind = (event['event'] ?? '').toString();
          if (kind == 'available' || kind == 'changed') {
            WakilHttpClient.resetIdleConnections();
            var moved = false;
            for (final c in _circuits.values) {
              if (c.state == BackendCircuitState.open && !c.explicitOfflinePoll) {
                c.state = BackendCircuitState.halfOpen;
                c.retryAfter = null;
                moved = true;
              }
            }
            startActivenessListener();
            if (moved || _active == null) {
              unawaited(discover(timeout: defaultRemoteTimeout, scanLocalNetwork: false));
            }
          } else if (kind == 'lost') {
            WakilHttpClient.resetIdleConnections(force: true);
          }
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  /// Stops listening to native network transport events (used in tests/sign-out).
  static void stopNetworkChangeListener() {
    unawaited(_netSub?.cancel());
    _netSub = null;
  }

  static Future<void> _refreshRegistryIfNeeded({
    bool hydrateCache = true,
  }) async {
    if (_registryFetchedAt != null &&
        _nowUtc().difference(_registryFetchedAt!) < _registryTtl) {
      return;
    }
    _registryFetchedAt = _nowUtc();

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

  static Future<String?> discover({
    Duration timeout = defaultRemoteTimeout,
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

  /// Opens [failedUrl]'s circuit and selects the best healthy fallback server.
  static Future<String?> failoverFrom(
    String failedUrl, {
    Set<String> exclude = const <String>{},
    Duration? cooldown,
    Duration timeout = defaultRemoteTimeout,
    bool scanLocalNetwork = true,
    Object? cause,
  }) async {
    if (cause == null || shouldTripCircuit(cause)) {
      markFailed(failedUrl, cooldown: cooldown);
    }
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

  static Future<String?> refresh({
    Duration timeout = defaultRemoteTimeout,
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

  /// Enables automatic best-EWMA-latency server selection and switches immediately.
  static Future<String?> setAutoMode({
    Duration timeout = defaultRemoteTimeout,
    bool reprobe = true,
  }) async {
    _selectionMode = 'auto';
    _manualUrl = null;
    try {
      await Future.wait(<Future<void>>[
        _storage
            .write(selectionModeKey, 'auto')
            .timeout(const Duration(milliseconds: 600)),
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
        _storage
            .write(selectionModeKey, 'manual')
            .timeout(const Duration(milliseconds: 600)),
        _storage
            .write(manualUrlKey, norm)
            .timeout(const Duration(milliseconds: 600)),
      ]);
    } catch (_) {}
    return norm;
  }

  static BackendNodeStatus _statusFromCircuit(
    String norm, {
    required bool healthy,
    int? latencyMs,
    int? qdrantPoints,
    String embeddingModel = '',
    String version = '',
    String nodeId = '',
    String corpusVersion = '',
    DateTime? checkedAt,
  }) {
    final c = _circuits[norm];
    final state = circuitStateFor(norm);
    return BackendNodeStatus(
      url: norm,
      label: nodeLabel(norm),
      healthy: healthy,
      disabled: state == BackendCircuitState.open,
      awaitingPoll: state == BackendCircuitState.open,
      circuitState: state,
      latencyMs: healthy ? latencyMs : null,
      ewmaLatencyMs: c?.ewmaLatencyMs?.round(),
      consecutiveFailures: c?.consecutiveFailures ?? 0,
      retryAfter: state == BackendCircuitState.open ? c?.retryAfter : null,
      explicitOfflinePoll: c?.explicitOfflinePoll ?? false,
      qdrantPoints: qdrantPoints,
      embeddingModel: embeddingModel,
      version: version,
      nodeId: nodeId,
      corpusVersion: corpusVersion,
      checkedAt: checkedAt ?? _nowUtc(),
    );
  }

  /// Probes a single server URL.
  ///
  /// - `open` nodes are skipped until backoff expires or a newer active poll transitions them to `halfOpen`.
  /// - `halfOpen` nodes execute a canary probe; success closes the circuit, failure re-opens with doubled backoff.
  static Future<BackendNodeStatus> probeNode(
    String baseUrl, {
    Duration timeout = defaultRemoteTimeout,
  }) async {
    final norm = _normalize(baseUrl);
    if (circuitStateFor(norm) == BackendCircuitState.open) {
      return _statusFromCircuit(norm, healthy: false);
    }
    final nodeOverride = nodeProbeOverride;
    if (nodeOverride != null) {
      final res = await nodeOverride(norm, timeout);
      if (res.healthy) {
        markHealthy(norm, latencyMs: res.latencyMs);
      } else {
        markFailed(norm);
      }
      return _statusFromCircuit(
        norm,
        healthy: res.healthy,
        latencyMs: res.latencyMs,
        qdrantPoints: res.qdrantPoints,
        embeddingModel: res.embeddingModel,
        version: res.version,
        nodeId: res.nodeId,
        corpusVersion: res.corpusVersion,
        checkedAt: res.checkedAt,
      );
    }
    final boolOverride = healthProbeOverride;
    if (boolOverride != null) {
      final sw = Stopwatch()..start();
      final ok = await boolOverride(norm, timeout);
      sw.stop();
      if (ok) {
        markHealthy(norm, latencyMs: sw.elapsedMilliseconds);
      } else {
        markFailed(norm);
      }
      return _statusFromCircuit(
        norm,
        healthy: ok,
        latencyMs: ok ? sw.elapsedMilliseconds : null,
      );
    }

    final client = WakilHttpClient.instance(connectionTimeout: timeout);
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
        return _statusFromCircuit(norm, healthy: false);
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
        markHealthy(norm, latencyMs: sw.elapsedMilliseconds);
      } else {
        markFailed(norm);
      }
      return _statusFromCircuit(
        norm,
        healthy: ok,
        latencyMs: ok ? sw.elapsedMilliseconds : null,
        qdrantPoints: pts,
        embeddingModel: emb,
        version: ver,
        nodeId: nodeId,
        corpusVersion: corpusVer,
      );
    } catch (_) {
      markFailed(norm);
      return _statusFromCircuit(norm, healthy: false);
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  static void _sortStatuses(List<BackendNodeStatus> list) {
    list.sort((a, b) {
      if (a.healthy != b.healthy) {
        return a.healthy ? -1 : 1;
      }
      if (a.healthy && b.healthy) {
        final la = a.effectiveLatencyMs;
        final lb = b.effectiveLatencyMs;
        if (la != lb) return la.compareTo(lb);
      }
      int stateRank(BackendCircuitState s) => switch (s) {
            BackendCircuitState.closed => 0,
            BackendCircuitState.halfOpen => 1,
            BackendCircuitState.open => 2,
          };
      final ra = stateRank(a.circuitState);
      final rb = stateRank(b.circuitState);
      if (ra != rb) return ra.compareTo(rb);
      return a.url.compareTo(b.url);
    });
  }

  static Future<List<BackendNodeStatus>> probeAllNodes({
    Duration timeout = defaultRemoteTimeout,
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

    final statuses = await Future.wait<BackendNodeStatus>(
      <Future<BackendNodeStatus>>[
        for (final url in urls) probeNode(url, timeout: timeout),
      ],
    );
    _sortStatuses(statuses);
    _lastProbeResults = List<BackendNodeStatus>.unmodifiable(statuses);
    _bumpState();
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

    final remoteTimeout =
        timeout > const Duration(seconds: 6) ? const Duration(seconds: 6) : timeout;

    // Respect manual pin ONLY for admin accounts and only if circuit is not open/excluded.
    final pinned = _manualUrl;
    if (_adminCanSwitch &&
        _selectionMode == 'manual' &&
        pinned != null &&
        pinned.isNotEmpty &&
        !exclude.contains(pinned) &&
        !isDisabled(pinned)) {
      final status = await probeNode(pinned, timeout: remoteTimeout);
      if (status.healthy) {
        return _remember(pinned);
      }
      // Offline manual pin rejected immediately; fall through to healthy peers.
    }

    // Equal-priority EWMA latency race across ALL eligible remote nodes.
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
      if (norm.isEmpty || !seenRemote.add(norm) || exclude.contains(norm)) {
        continue;
      }
      if (!isDisabled(norm)) {
        eligibleRemote.add(norm);
      }
    }
    final openStatuses = <BackendNodeStatus>[
      for (final raw in seenRemote)
        if (!exclude.contains(raw) && isDisabled(raw))
          _statusFromCircuit(raw, healthy: false),
    ];

    if (eligibleRemote.isNotEmpty) {
      final probed = await Future.wait<BackendNodeStatus>(
        <Future<BackendNodeStatus>>[
          for (final url in eligibleRemote) probeNode(url, timeout: remoteTimeout),
        ],
      );
      final combined = <BackendNodeStatus>[...probed, ...openStatuses];
      _sortStatuses(combined);
      _lastProbeResults = List<BackendNodeStatus>.unmodifiable(combined);

      final healthyNodes = combined.where((s) => s.healthy).toList(growable: false);
      if (healthyNodes.isNotEmpty) {
        final fastest = healthyNodes.first;
        // Hysteresis: keep current active server if it's still healthy and within 20% / 40ms.
        final currentUrl = _active;
        if (currentUrl != null && !exclude.contains(currentUrl)) {
          final currentStatus =
              healthyNodes.where((s) => s.url == currentUrl).firstOrNull;
          if (currentStatus != null &&
              currentStatus.url != fastest.url &&
              !shouldSwitchByLatency(
                currentMs: currentStatus.effectiveLatencyMs.toDouble(),
                candidateMs: fastest.effectiveLatencyMs.toDouble(),
              )) {
            return _remember(currentStatus.url);
          }
        }
        return _remember(fastest.url);
      }
    } else if (openStatuses.isNotEmpty) {
      _lastProbeResults = List<BackendNodeStatus>.unmodifiable(openStatuses);
    }

    // Never probe loopback/emulator IPs or scan /24 LANs in release builds.
    if (!kDebugMode) {
      return null;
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
        .where(
          (u) =>
              !exclude.contains(u) &&
              !isDisabled(u) &&
              !seenRemote.contains(u) &&
              !fast.contains(u),
        )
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
    _bumpState();
    try {
      await _storage
          .write(storageKey, normalized)
          .timeout(const Duration(seconds: 1));
    } catch (_) {}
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

  static Future<bool> isHealthy(
    String baseUrl, {
    Duration timeout = const Duration(milliseconds: 1200),
  }) async {
    final norm = _normalize(baseUrl);
    if (isDisabled(norm)) return false;
    final override = healthProbeOverride;
    if (override != null) {
      final sw = Stopwatch()..start();
      final ok = await override(norm, timeout);
      sw.stop();
      if (ok) {
        markHealthy(norm, latencyMs: sw.elapsedMilliseconds);
      } else {
        markFailed(norm);
      }
      return ok;
    }
    final client = WakilHttpClient.instance(connectionTimeout: timeout);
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
        return false;
      }
      if (body.trim().isEmpty) {
        markHealthy(norm, latencyMs: sw.elapsedMilliseconds);
        return true;
      }
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic> && decoded['status'] != null) {
          final ok = decoded['status'].toString().toLowerCase() == 'ok';
          if (ok) {
            markHealthy(norm, latencyMs: sw.elapsedMilliseconds);
          } else {
            markFailed(norm);
          }
          return ok;
        }
      } catch (_) {}
      markHealthy(norm, latencyMs: sw.elapsedMilliseconds);
      return true;
    } catch (_) {
      markFailed(norm);
      return false;
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  @visibleForTesting
  static void resetForTest({List<String>? registryUrls, bool adminCanSwitch = false}) {
    _active = null;
    _adminCanSwitch = adminCanSwitch;
    _selectionMode = 'auto';
    _manualUrl = null;
    _customUrls = const <String>[];
    _lastProbeResults = const <BackendNodeStatus>[];
    _pending = null;
    _circuits.clear();
    _serverPolls.clear();
    stopActivenessListener();
    stopNetworkChangeListener();
    _registryUrls = registryUrls ?? const <String>[];
    _registryFetchedAt = registryUrls != null ? _nowUtc() : null;
    healthProbeOverride = null;
    nodeProbeOverride = null;
    clockOverride = null;
    jitterFactorOverride = null;
  }
}
