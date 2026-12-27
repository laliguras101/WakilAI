import 'dart:io';

import 'package:flutter/foundation.dart';

import 'session_service.dart';

/// Discovers and remembers a reachable Wakil FastAPI backend URL so the app
/// "just works" regardless of whether it runs on an emulator, a USB-connected
/// phone (`adb reverse`), or a phone on the same Wi-Fi as the dev machine.
///
/// Resolution order:
/// 1. `--dart-define=WAKIL_API_BASE_URL=...` build-time override.
/// 2. Last URL that answered `GET /health` (persisted in secure storage).
/// 3. Loopback / emulator loopback aliases (`127.0.0.1:8000`, `10.0.2.2:8000`).
/// 4. Local `/24` subnet scan on Android for the dev machine's LAN address.
class BackendDiscovery {
  BackendDiscovery._();

  /// Storage key holding the last healthy backend URL.
  static const String storageKey = 'wakil_backend_base_url_v1';

  /// Default FastAPI port used by the local backend.
  static const int defaultPort = 8000;

  /// Alternate loopback port used when `adb reverse tcp:8001 tcp:8000` is set
  /// (phones often already have port 8000 bound on their mobile data iface).
  static const int reversePort = 8001;

  static const String _configuredBaseUrl = String.fromEnvironment(
    'WAKIL_API_BASE_URL',
  );

  static String? _active;
  static Future<String?>? _pending;

  /// Memoized secure storage shared across launches.
  static final SecureKeyValueStore _storage = ResilientSecureStorage();

  /// Last confirmed reachable backend URL (normalized, no trailing slash).
  static String? get active => _active;

  /// Build-time override from `--dart-define=WAKIL_API_BASE_URL=...`.
  static String? get configuredOverride {
    final value = _configuredBaseUrl.trim();
    if (value.isEmpty) {
      return null;
    }
    return _normalize(value);
  }

  /// Platform default used before or when discovery finds nothing.
  static String get platformFallback {
    if (!kIsWeb && Platform.isAndroid) {
      return 'http://10.0.2.2:$defaultPort';
    }
    return 'http://127.0.0.1:$defaultPort';
  }

  /// Normalizes a base URL by trimming whitespace and trailing slashes.
  static String _normalize(String url) => url.trim().replaceAll(RegExp(r'/+$'), '');

  /// Candidate URLs in priority order for the given [saved] URL and device
  /// [localIps].
  static List<String> candidates({
    String? saved,
    List<String> localIps = const <String>[],
  }) {
    final urls = <String>[];
    void add(String? url) {
      if (url == null) {
        return;
      }
      final normalized = _normalize(url);
      if (normalized.isNotEmpty && !urls.contains(normalized)) {
        urls.add(normalized);
      }
    }

    add(configuredOverride);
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
    if (parts.length != 4) {
      return const <String>[];
    }
    final a = int.tryParse(parts[0]);
    if (a == null) {
      return const <String>[];
    }
    final isPrivate =
        a == 10 || (a == 192 && parts[1] == '168') || a == 172;
    if (!isPrivate) {
      return const <String>[];
    }
    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
    return <String>[
      for (int i = 1; i <= 254; i++) '$prefix.$i',
    ];
  }

  /// Probes every candidate concurrently with a short timeout and returns the
  /// first URL that answers `GET /health` with HTTP 200.
  static Future<String?> discover({
    Duration timeout = const Duration(milliseconds: 1200),
    bool scanLocalNetwork = true,
  }) {
    final existing = _pending;
    if (existing != null) {
      return existing;
    }
    final future = _discoverInternal(
      timeout: timeout,
      scanLocalNetwork: scanLocalNetwork,
    );
    _pending = future;
    return future.whenComplete(() {
      if (identical(_pending, future)) {
        _pending = null;
      }
    });
  }

  /// Runs a fresh discovery pass, bypassing any in-flight or cached result.
  ///
  /// Used when a chat request fails so the app can recover from a stale URL
  /// (e.g. the dev machine got a new DHCP address, or the backend was not
  /// reachable yet at launch). Returns the healthy URL or null.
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
  }) async {
    String? saved;
    try {
      saved = await _storage.read(storageKey).timeout(
        const Duration(seconds: 1),
      );
    } catch (_) {
      saved = null;
    }

    final override = configuredOverride;
    if (override != null) {
      final overrideTimeout = timeout > const Duration(milliseconds: 3500)
          ? timeout
          : const Duration(milliseconds: 3500);
      if (await isHealthy(override, timeout: overrideTimeout)) {
        return _remember(override);
      }
    }

    final fast = candidates(saved: saved);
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

    final lanCandidates = candidates(
      saved: null,
      localIps: localIps,
    ).where((url) => !fast.contains(url)).toList(growable: false);
    if (lanCandidates.isEmpty) {
      return null;
    }

    final lanHit = await _firstHealthy(
      lanCandidates,
      timeout: const Duration(milliseconds: 350),
      concurrency: 64,
    );
    if (lanHit != null) {
      return _remember(lanHit);
    }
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

  /// Returns the first healthy URL from [urls], preserving priority order.
  static Future<String?> _firstHealthy(
    List<String> urls, {
    required Duration timeout,
    int concurrency = 8,
  }) async {
    if (urls.isEmpty) {
      return null;
    }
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

  /// Whether [baseUrl] answers `GET /health` with a 2xx status.
  static Future<bool> isHealthy(
    String baseUrl, {
    Duration timeout = const Duration(milliseconds: 800),
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client
          .getUrl(Uri.parse('${_normalize(baseUrl)}/health'))
          .timeout(timeout);
      final response = await request.close().timeout(timeout);
      await response.drain<void>().timeout(timeout);
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }
}
