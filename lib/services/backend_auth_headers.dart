import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

/// Shared helper attaching the signed-in user's Firebase ID token to FastAPI
/// HTTP and WebSocket calls so the public backend can safely enforce
/// `FIREBASE_AUTH_REQUIRED=true`.
///
/// Safely returns `null` when Firebase is not initialized (e.g. unit tests) or
/// when no user is signed in.
class BackendAuthHeaders {
  BackendAuthHeaders._();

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

  /// Adds `Authorization: Bearer <token>` to [headers] when signed in.
  static Future<void> applyTo(dynamic headers) async {
    final token = await currentIdToken();
    if (token != null) {
      headers.set('authorization', 'Bearer $token');
    }
  }
}
