import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'backend_auth_headers.dart';
import 'backend_discovery.dart';
import 'session_service.dart';
import 'wakil_http_client.dart';

/// Installed app version reported by Android `PackageManager` (or fallback).
class AppVersionInfo {
  final String versionName;
  final int versionCode;

  const AppVersionInfo({
    required this.versionName,
    required this.versionCode,
  });

  String get displayLabel => 'v$versionName ($versionCode)';
}

/// Metadata returned by `GET /api/v1/app/latest`.
class AppUpdateInfo {
  final bool available;
  final bool mandatory;
  final String platform;
  final String versionName;
  final int versionCode;
  final int minSupportedVersionCode;
  final String releaseNotes;
  final String sha256;
  final int sizeBytes;
  final String fileName;
  final String downloadUrl;
  final String publishedAt;
  final String source;
  final String serverBaseUrl;
  final AppVersionInfo currentVersion;

  const AppUpdateInfo({
    required this.available,
    required this.mandatory,
    required this.platform,
    required this.versionName,
    required this.versionCode,
    this.minSupportedVersionCode = 0,
    this.releaseNotes = '',
    this.sha256 = '',
    this.sizeBytes = 0,
    this.fileName = '',
    this.downloadUrl = '',
    this.publishedAt = '',
    this.source = 'backend',
    this.serverBaseUrl = '',
    this.currentVersion = const AppVersionInfo(
      versionName: '1.0.15',
      versionCode: 16,
    ),
  });

  /// Resolves relative backend download paths against the responding server URL.
  String get resolvedDownloadUrl {
    final raw = downloadUrl.trim();
    if (raw.isEmpty) return '';
    if (raw.startsWith('https://') || raw.startsWith('http://')) {
      return raw;
    }
    if (raw.startsWith('/') && serverBaseUrl.trim().isNotEmpty) {
      final base = serverBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
      return '$base$raw';
    }
    return raw;
  }

  String get formattedSize {
    if (sizeBytes <= 0) return '';
    final mb = sizeBytes / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
    final kb = sizeBytes / 1024;
    return '${kb.toStringAsFixed(0)} KB';
  }

  factory AppUpdateInfo.fromJson(
    Map<String, dynamic> json, {
    required String serverBaseUrl,
    required AppVersionInfo currentVersion,
  }) {
    int readInt(String key) {
      final val = json[key];
      if (val is int) return val;
      if (val is num) return val.toInt();
      if (val is String) return int.tryParse(val.trim()) ?? 0;
      return 0;
    }

    return AppUpdateInfo(
      available: json['available'] == true,
      mandatory: json['mandatory'] == true,
      platform: (json['platform'] ?? 'android').toString(),
      versionName: (json['version_name'] ?? '').toString().trim(),
      versionCode: readInt('version_code'),
      minSupportedVersionCode: readInt('min_supported_version_code'),
      releaseNotes: (json['release_notes'] ?? '').toString().trim(),
      sha256: (json['sha256'] ?? '').toString().trim().toLowerCase(),
      sizeBytes: readInt('size_bytes'),
      fileName: (json['file_name'] ?? '').toString().trim(),
      downloadUrl: (json['download_url'] ?? '').toString().trim(),
      publishedAt: (json['published_at'] ?? '').toString().trim(),
      source: (json['source'] ?? 'backend').toString().trim(),
      serverBaseUrl: serverBaseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
      currentVersion: currentVersion,
    );
  }
}

/// Admin release snapshot returned by `GET /api/v1/admin/app/release`.
class AdminAppReleaseSnapshot {
  final Map<String, dynamic>? release;
  final String effectiveDownloadUrl;
  final bool localFileReady;
  final List<Map<String, dynamic>> localApks;
  final String serverBaseUrl;

  const AdminAppReleaseSnapshot({
    required this.release,
    required this.effectiveDownloadUrl,
    required this.localFileReady,
    required this.localApks,
    required this.serverBaseUrl,
  });

  String get versionLabel {
    final rel = release;
    if (rel == null) return 'None published';
    final name = (rel['version_name'] ?? '').toString().trim();
    final code = rel['version_code'] ?? 0;
    if (name.isEmpty) return 'None published';
    return 'v$name ($code)';
  }
}

/// Download & install progress payload from native Android `MethodChannel`.
class AppUpdateProgress {
  final int receivedBytes;
  final int totalBytes;

  const AppUpdateProgress({
    required this.receivedBytes,
    required this.totalBytes,
  });

  double? get fraction =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;
}

/// Native outcome from `downloadAndInstallApk` / `installCachedApk`.
enum AppUpdateInstallStatus {
  installing,
  permissionRequired,
  downloaded,
  unsupported,
}

class AppUpdateInstallResult {
  final AppUpdateInstallStatus status;
  final String fileName;
  final String sha256;

  const AppUpdateInstallResult({
    required this.status,
    this.fileName = '',
    this.sha256 = '',
  });
}

/// Backend-driven Android in-app APK updater with SHA-256 verification and
/// multi-server failover. Zero external Flutter packages required.
class AppUpdateService {
  static const MethodChannel _channel = MethodChannel(
    'np.gov.wakil.wakil_ai/app_update',
  );
  static const String dismissedVersionKey = 'wakil_dismissed_update_code_v1';
  static const AppVersionInfo fallbackVersion = AppVersionInfo(
    versionName: '1.0.15',
    versionCode: 16,
  );

  final SecureKeyValueStore _storage;
  final Future<Map<String, dynamic>?> Function(Uri uri, {bool withAuth})?
      _httpGetOverride;
  final Future<Map<String, dynamic>> Function(
    Uri uri,
    Map<String, dynamic> body,
  )? _httpPutOverride;
  final Future<AppVersionInfo> Function()? _versionOverride;
  final Future<AppUpdateInstallResult> Function(
    AppUpdateInfo info,
    ValueChanged<AppUpdateProgress>? onProgress,
  )? _downloadOverride;
  final Future<AppUpdateInstallResult> Function(
    String fileName,
    String sha256,
  )? _installCachedOverride;
  final Future<bool> Function()? _canInstallOverride;
  final Future<void> Function()? _openPermissionOverride;
  final Future<List<String>> Function()? _candidatesOverride;

  AppUpdateService({
    SecureKeyValueStore? storage,
    this._httpGetOverride,
    this._httpPutOverride,
    this._versionOverride,
    this._downloadOverride,
    this._installCachedOverride,
    this._canInstallOverride,
    this._openPermissionOverride,
    this._candidatesOverride,
  }) : _storage = storage ?? ResilientSecureStorage();

  bool get isAndroidSupported =>
      _downloadOverride != null || (!kIsWeb && Platform.isAndroid);

  Future<AppVersionInfo> getInstalledVersion() async {
    final override = _versionOverride;
    if (override != null) return override();
    if (kIsWeb || !Platform.isAndroid) return fallbackVersion;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getAppVersion',
      );
      final name = (raw?['versionName'] ?? '').toString().trim();
      final codeRaw = raw?['versionCode'];
      final code = codeRaw is int
          ? codeRaw
          : (codeRaw is num ? codeRaw.toInt() : fallbackVersion.versionCode);
      if (name.isNotEmpty && code > 0) {
        return AppVersionInfo(versionName: name, versionCode: code);
      }
    } catch (_) {}
    return fallbackVersion;
  }

  Future<int> getDismissedVersionCode() async {
    final raw = await _storage.read(dismissedVersionKey);
    return int.tryParse((raw ?? '').trim()) ?? 0;
  }

  Future<void> dismissVersion(int versionCode) async {
    if (versionCode <= 0) return;
    await _storage.write(dismissedVersionKey, versionCode.toString());
  }

  Future<bool> canInstallPackages() async {
    final override = _canInstallOverride;
    if (override != null) return override();
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      final allowed = await _channel.invokeMethod<bool>('canInstallPackages');
      return allowed == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> openInstallPermissionSettings() async {
    final override = _openPermissionOverride;
    if (override != null) {
      await override();
      return;
    }
    if (kIsWeb || !Platform.isAndroid) return;
    await _channel.invokeMethod<void>('openInstallPermissionSettings');
  }

  Future<List<String>> _resolveBaseCandidates() async {
    final override = _candidatesOverride;
    if (override != null) return override();
    final ordered = <String>[];
    void addUnique(String? url) {
      final clean = (url ?? '').trim().replaceAll(RegExp(r'/+$'), '');
      if (clean.isEmpty || ordered.contains(clean)) return;
      ordered.add(clean);
    }

    addUnique(BackendDiscovery.bestImmediateUrl());
    addUnique(BackendDiscovery.active);
    for (final c in BackendDiscovery.candidates()) {
      addUnique(c);
    }
    return ordered;
  }

  Future<Map<String, dynamic>?> _getJson(
    Uri uri, {
    bool withAuth = false,
  }) async {
    final override = _httpGetOverride;
    if (override != null) return override(uri, withAuth: withAuth);
    final client = WakilHttpClient.instance(connectionTimeout: const Duration(seconds: 4));
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 6));
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (withAuth) {
        await BackendAuthHeaders.applyTo(req.headers);
      }
      final resp = await req.close().timeout(const Duration(seconds: 6));
      final body = await utf8.decoder
          .bind(resp)
          .join()
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic>) return decoded;
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  Future<Map<String, dynamic>> _putJson(
    Uri uri,
    Map<String, dynamic> payload,
  ) async {
    final override = _httpPutOverride;
    if (override != null) return override(uri, payload);
    final client = WakilHttpClient.instance(connectionTimeout: const Duration(seconds: 5));
    try {
      final req = await client.putUrl(uri).timeout(const Duration(seconds: 8));
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      await BackendAuthHeaders.applyTo(req.headers);
      req.add(utf8.encode(jsonEncode(payload)));
      final resp = await req.close().timeout(const Duration(seconds: 10));
      final body = await utf8.decoder
          .bind(resp)
          .join()
          .timeout(const Duration(seconds: 10));
      final decoded = body.trim().isNotEmpty ? jsonDecode(body) : <String, dynamic>{};
      final map = decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw StateError(
          (map['detail'] ?? 'Failed to publish release (HTTP ${resp.statusCode}).')
              .toString(),
        );
      }
      return map;
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Queries healthy backend nodes for a newer Android APK release.
  /// When [respectDismissed] is `true` (used by automatic launch checks),
  /// optional updates previously snoozed via "Later" return `null`.
  Future<AppUpdateInfo?> checkForUpdate({
    bool respectDismissed = false,
  }) async {
    final installed = await getInstalledVersion();
    final dismissedCode =
        respectDismissed ? await getDismissedVersionCode() : 0;
    final candidates = await _resolveBaseCandidates();
    for (final base in candidates.take(4)) {
      final uri = Uri.parse(
        '$base/api/v1/app/latest',
      ).replace(
        queryParameters: <String, String>{
          'platform': 'android',
          'version_code': installed.versionCode.toString(),
          'version_name': installed.versionName,
        },
      );
      final json = await _getJson(uri);
      if (json == null) continue;
      final info = AppUpdateInfo.fromJson(
        json,
        serverBaseUrl: base,
        currentVersion: installed,
      );
      if (!info.available || info.resolvedDownloadUrl.isEmpty) {
        return null;
      }
      if (respectDismissed &&
          !info.mandatory &&
          info.versionCode > 0 &&
          info.versionCode <= dismissedCode) {
        return null;
      }
      return info;
    }
    return null;
  }

  /// Streams download, verifies SHA-256 + package ID, and opens Android's installer.
  Future<AppUpdateInstallResult> downloadAndInstall(
    AppUpdateInfo info, {
    ValueChanged<AppUpdateProgress>? onProgress,
  }) async {
    final override = _downloadOverride;
    if (override != null) {
      return override(info, onProgress);
    }
    if (kIsWeb || !Platform.isAndroid) {
      return const AppUpdateInstallResult(
        status: AppUpdateInstallStatus.unsupported,
      );
    }
    final url = info.resolvedDownloadUrl;
    if (url.isEmpty) {
      throw StateError('No download URL is configured for this release.');
    }
    final fileName = info.fileName.isNotEmpty
        ? info.fileName
        : 'Wakil-v${info.versionName}-${info.versionCode}.apk';
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onDownloadProgress' && onProgress != null) {
        final args = call.arguments;
        if (args is Map) {
          final received = (args['received'] as num?)?.toInt() ?? 0;
          final total = (args['total'] as num?)?.toInt() ?? -1;
          onProgress(
            AppUpdateProgress(receivedBytes: received, totalBytes: total),
          );
        }
      }
    });
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'downloadAndInstallApk',
        <String, dynamic>{
          'url': url,
          'fileName': fileName,
          'sha256': info.sha256,
          'autoInstall': true,
        },
      );
      return _parseInstallResult(raw, fallbackFileName: fileName);
    } finally {
      _channel.setMethodCallHandler(null);
    }
  }

  Future<AppUpdateInstallResult> installCachedApk({
    required String fileName,
    String sha256 = '',
  }) async {
    final override = _installCachedOverride;
    if (override != null) {
      return override(fileName, sha256);
    }
    if (kIsWeb || !Platform.isAndroid) {
      return const AppUpdateInstallResult(
        status: AppUpdateInstallStatus.unsupported,
      );
    }
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'installCachedApk',
      <String, dynamic>{'fileName': fileName, 'sha256': sha256},
    );
    return _parseInstallResult(raw, fallbackFileName: fileName);
  }

  Future<AdminAppReleaseSnapshot?> fetchAdminRelease() async {
    final candidates = await _resolveBaseCandidates();
    for (final base in candidates.take(3)) {
      final uri = Uri.parse('$base/api/v1/admin/app/release');
      final json = await _getJson(uri, withAuth: true);
      if (json == null) continue;
      final rel = json['release'];
      final apksRaw = json['local_apks'];
      return AdminAppReleaseSnapshot(
        release: rel is Map ? Map<String, dynamic>.from(rel) : null,
        effectiveDownloadUrl: (json['effective_download_url'] ?? '').toString(),
        localFileReady: json['local_file_ready'] == true,
        localApks: apksRaw is List
            ? apksRaw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
            : const <Map<String, dynamic>>[],
        serverBaseUrl: base,
      );
    }
    return null;
  }

  Future<Map<String, dynamic>> publishAdminReleaseMetadata({
    required String versionName,
    required int versionCode,
    required String releaseNotes,
    required bool mandatory,
    String downloadUrl = '',
    String fileName = '',
    String sha256 = '',
    int sizeBytes = 0,
    int minSupportedVersionCode = 0,
  }) async {
    final base = BackendDiscovery.bestImmediateUrl();
    final cleanBase = base.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$cleanBase/api/v1/admin/app/release');
    return _putJson(uri, <String, dynamic>{
      'platform': 'android',
      'version_name': versionName.trim(),
      'version_code': versionCode,
      'min_supported_version_code': minSupportedVersionCode,
      'mandatory': mandatory,
      'release_notes': releaseNotes.trim(),
      'download_url': downloadUrl.trim(),
      'external_download_url':
          downloadUrl.trim().startsWith('https://') ? downloadUrl.trim() : '',
      'file_name': fileName.trim(),
      'sha256': sha256.trim().toLowerCase(),
      'size_bytes': sizeBytes,
    });
  }

  AppUpdateInstallResult _parseInstallResult(
    Map<String, dynamic>? raw, {
    required String fallbackFileName,
  }) {
    final statusStr = (raw?['status'] ?? '').toString();
    final status = switch (statusStr) {
      'installing' => AppUpdateInstallStatus.installing,
      'permission_required' => AppUpdateInstallStatus.permissionRequired,
      _ => AppUpdateInstallStatus.downloaded,
    };
    return AppUpdateInstallResult(
      status: status,
      fileName: (raw?['fileName'] ?? fallbackFileName).toString(),
      sha256: (raw?['sha256'] ?? '').toString(),
    );
  }
}
