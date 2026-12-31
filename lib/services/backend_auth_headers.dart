import 'dart:io' show Platform;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

/// Shared helper attaching the signed-in user's Firebase ID token and basic
/// non-sensitive client metadata headers (`X-Wakil-App-Version`,
/// `X-Wakil-Platform`) to FastAPI HTTP and WebSocket calls so the public
/// backend can enforce `FIREBASE_AUTH_REQUIRED=true` and record aggregate
/// version/platform telemetry.
class BackendAuthHeaders {
  BackendAuthHeaders._();

  /// Release version reported for operational telemetry breakdown.
  static const String appVersion = '1.0.17+18';

  /// Updated by [PushNotificationService] so the backend sends FCM push replies
  /// when a request finishes while the app is backgrounded or closed.
  static bool appInBackground = false;

  /// Returns the current client platform string (`android`, `ios`, `web`, ...).
  static String get platformLabel {
    if (kIsWeb) return 'web';
    try {
      return Platform.operatingSystem.toLowerCase();
    } catch (_) {
      return 'unknown';
    }
  }

  /// Returns a valid Firebase ID JWT for the current user, or `null`.
  static Future<String?> currentIdToken() async {
    try {
      if (Firebase.apps.isEmpty) {
        return null;
      }
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) {
        return null;
      }
      final token = await user.getIdToken().timeout(
        const Duration(seconds: 4),
        onTimeout: () => null,
      );
      if (token == null || token.trim().isEmpty) {
        return null;
      }
      return token.trim();
    } catch (_) {
      return null;
    }
  }

  /// Adds `Authorization: Bearer <token>` and non-sensitive client metadata
  /// headers to [headers].
  static Future<void> applyTo(dynamic headers) async {
    headers.set('x-wakil-app-version', appVersion);
    headers.set('x-wakil-platform', platformLabel);
    if (appInBackground) {
      headers.set('x-wakil-app-background', 'true');
    }
    final token = await currentIdToken();
    if (token != null) {
      headers.set('authorization', 'Bearer $token');
    }
  }
}
