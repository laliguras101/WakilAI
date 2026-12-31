import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'backend_auth_headers.dart';
import 'backend_discovery.dart';
import 'wakil_http_client.dart';

/// Top-level background handler required by `firebase_messaging`.
/// Notification payload is rendered directly by Android on channel `wakil_replies`.
@pragma('vm:entry-point')
Future<void> wakilFirebaseBackgroundMessageHandler(RemoteMessage message) async {
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
  } catch (_) {}
}

/// Manages FCM permission, token sync with Wakil backend nodes, background
/// lifecycle flag (`X-Wakil-App-Background`), and notification tap handling.
class PushNotificationService with WidgetsBindingObserver {
  PushNotificationService._();

  static final PushNotificationService instance = PushNotificationService._();

  bool _initialized = false;
  bool _observerAttached = false;
  String? _lastRegisteredToken;
  StreamSubscription<String>? _refreshSub;
  StreamSubscription<RemoteMessage>? _openedSub;
  ValueChanged<String>? _onOpenChatId;

  /// Attaches lifecycle observer and registers the device's FCM token for the signed-in user.
  Future<void> initForSignedInUser({
    ValueChanged<String>? onOpenChatId,
  }) async {
    if (onOpenChatId != null) {
      _onOpenChatId = onOpenChatId;
    }
    if (kIsWeb || !Platform.isAndroid) return;
    if (!_observerAttached) {
      WidgetsBinding.instance.addObserver(this);
      _observerAttached = true;
    }
    try {
      if (Firebase.apps.isEmpty) return;
      final messaging = FirebaseMessaging.instance;
      if (!_initialized) {
        _initialized = true;
        FirebaseMessaging.onBackgroundMessage(
          wakilFirebaseBackgroundMessageHandler,
        );
        await messaging.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
        _refreshSub = messaging.onTokenRefresh.listen((newToken) {
          unawaited(_syncToken(newToken, delete: false));
        });
        _openedSub = FirebaseMessaging.onMessageOpenedApp.listen(_handleOpened);
        final initial = await messaging.getInitialMessage();
        if (initial != null) {
          _handleOpened(initial);
        }
      }
      final token = await messaging.getToken();
      if (token != null && token.trim().isNotEmpty) {
        await _syncToken(token.trim(), delete: false);
      }
    } catch (err) {
      debugPrint('Wakil FCM init skipped: $err');
    }
  }

  /// Removes this device's FCM token from the backend on sign-out.
  Future<void> unregisterOnSignOut() async {
    final token = _lastRegisteredToken;
    _lastRegisteredToken = null;
    if (kIsWeb || !Platform.isAndroid || token == null || token.isEmpty) return;
    await _syncToken(token, delete: true);
  }

  void _handleOpened(RemoteMessage message) {
    final chatId = (message.data['chat_id'] ?? '').toString().trim();
    if (chatId.isNotEmpty && chatId != 'default') {
      _onOpenChatId?.call(chatId);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    BackendAuthHeaders.appInBackground =
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden;
  }

  Future<void> _syncTokenOnce(
    String base,
    String token, {
    required bool delete,
  }) async {
    final uri = Uri.parse('$base/api/v1/notifications/token');
    final client = WakilHttpClient.instance(
      connectionTimeout: BackendDiscovery.defaultRemoteTimeout,
    );
    try {
      final req = delete
          ? await client.deleteUrl(uri).timeout(const Duration(seconds: 5))
          : await client.postUrl(uri).timeout(const Duration(seconds: 5));
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      await BackendAuthHeaders.applyTo(req.headers);
      req.add(
        utf8.encode(
          jsonEncode(<String, dynamic>{
            'token': token,
            'platform': BackendAuthHeaders.platformLabel,
          }),
        ),
      );
      final resp = await req.close().timeout(const Duration(seconds: 5));
      await resp.drain<void>();
      if (resp.statusCode >= 502 && resp.statusCode <= 504) {
        throw HttpException('HTTP ${resp.statusCode}');
      }
      if (!delete && resp.statusCode >= 200 && resp.statusCode < 300) {
        _lastRegisteredToken = token;
      }
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  Future<void> _syncToken(String token, {required bool delete}) async {
    final base = BackendDiscovery.bestImmediateUrl()
        .trim()
        .replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return;
    try {
      await _syncTokenOnce(base, token, delete: delete);
    } catch (e) {
      if (!BackendDiscovery.isFailoverWorthyError(e)) return;
      final nextBase = await BackendDiscovery.failoverFrom(
        base,
        timeout: BackendDiscovery.defaultRemoteTimeout,
        scanLocalNetwork: false,
        cause: e,
      );
      if (nextBase == null || nextBase == base) return;
      try {
        await _syncTokenOnce(nextBase, token, delete: delete);
      } catch (_) {}
    }
  }

  void dispose() {
    if (_observerAttached) {
      WidgetsBinding.instance.removeObserver(this);
      _observerAttached = false;
    }
    unawaited(_refreshSub?.cancel());
    unawaited(_openedSub?.cancel());
    _refreshSub = null;
    _openedSub = null;
  }
}
