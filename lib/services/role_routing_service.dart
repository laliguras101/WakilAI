import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'session_service.dart';

/// Destination workspace selected by role-based routing (`US-14`).
enum WorkspaceDestination {
  /// Administrative governance console (`AdminWorkspaceScreen`).
  adminWorkspace,

  /// Standard citizen & legal advocate workspace (`MainWorkspaceScreen`).
  mainWorkspace,
}

/// Hook for looking up a user's authoritative role from Firestore or an
/// external role directory when Firebase is active.
typedef FirestoreRoleLookup = Future<WakilUserRole?> Function(
  String uid,
  String identifier,
);

/// Outcome of role resolution (`US-14`).
@immutable
class RoleResolutionResult {
  /// Resolved role (`admin` or `citizen`).
  final WakilUserRole role;

  /// Target workspace route corresponding to [role].
  final WorkspaceDestination destination;

  /// Diagnostic source explaining how [role] was determined.
  final String source;

  /// Creates a [RoleResolutionResult].
  const RoleResolutionResult({
    required this.role,
    required this.destination,
    required this.source,
  });

  /// Convenience flag indicating administrative access.
  bool get isAdmin => role == WakilUserRole.admin;
}

/// Implements strict allowlist role-based routing (`US-14`):
/// only emails explicitly listed in [defaultAllowedAdminEmails] (or passed via
/// [allowedAdminEmails] / [customRoleLookup]) resolve to [WakilUserRole.admin].
class RoleRoutingService {
  /// Strict default admin allowlist. Add more emails here only when explicitly
  /// approved by the project owner.
  static const Set<String> defaultAllowedAdminEmails = <String>{
    'bhugol.gautam1@gmail.com',
  };

  final Set<String> _allowedAdminEmails;
  final FirestoreRoleLookup? _customRoleLookup;
  final Duration _lookupTimeout;

  /// Creates a [RoleRoutingService].
  ///
  /// [firestore] is retained only for call-site compatibility and is NOT used
  /// for admin privilege elevation (users must never self-promote via
  /// client-writable `/users/{uid}/managed_users` documents).
  RoleRoutingService({
    FirebaseFirestore? firestore,
    Set<String>? allowedAdminEmails,
    this._customRoleLookup,
    this._lookupTimeout = const Duration(seconds: 3),
  }) : _allowedAdminEmails = _normalizeEmails(
          allowedAdminEmails ?? defaultAllowedAdminEmails,
        ) {
    // Intentionally ignore client-writable Firestore docs for admin elevation.
    assert(firestore == null || firestore == firestore);
  }

  static Set<String> _normalizeEmails(Set<String> raw) {
    return raw
        .map((email) => email.trim().toLowerCase())
        .where((email) => email.isNotEmpty)
        .toSet();
  }

  /// Read-only view of normalized emails granted Admin access.
  Set<String> get allowedAdminEmails =>
      Set<String>.unmodifiable(_allowedAdminEmails);

  /// Deterministic strict allowlist check: returns `true` only when
  /// [identifier] matches an explicitly allowed admin email.
  bool isAdminIdentifier(String identifier) {
    final clean = identifier.toLowerCase().trim();
    if (clean.isEmpty) {
      return false;
    }
    return _allowedAdminEmails.contains(clean);
  }

  /// Synchronously resolves [WakilUserRole] from [identifier].
  WakilUserRole resolveRoleSync(String identifier) {
    return isAdminIdentifier(identifier)
        ? WakilUserRole.admin
        : WakilUserRole.citizen;
  }

  /// Synchronously resolves [WorkspaceDestination] from [identifier].
  WorkspaceDestination destinationForIdentifier(String identifier) {
    return destinationForRole(resolveRoleSync(identifier));
  }

  /// Maps a [WakilUserRole] to its [WorkspaceDestination].
  WorkspaceDestination destinationForRole(WakilUserRole role) {
    switch (role) {
      case WakilUserRole.admin:
        return WorkspaceDestination.adminWorkspace;
      case WakilUserRole.citizen:
        return WorkspaceDestination.mainWorkspace;
    }
  }

  /// Resolves the user's role asynchronously, optionally consulting an
  /// authoritative [customRoleLookup] hook (e.g., server custom claims) before
  /// applying the strict [allowedAdminEmails] allowlist.
  Future<RoleResolutionResult> resolveRole({
    required String identifier,
    String? uid,
    bool allowFirestoreLookup = true,
    bool isTestMode = false,
  }) async {
    if (!isTestMode && allowFirestoreLookup && uid != null && uid.isNotEmpty) {
      final hookedRole = await _lookupViaCustomHook(
        uid: uid,
        identifier: identifier,
      );
      if (hookedRole != null) {
        return RoleResolutionResult(
          role: hookedRole.role,
          destination: destinationForRole(hookedRole.role),
          source: hookedRole.source,
        );
      }
    }

    final allowlistRole = resolveRoleSync(identifier);
    return RoleResolutionResult(
      role: allowlistRole,
      destination: destinationForRole(allowlistRole),
      source: isTestMode ? 'test_mode_allowlist' : 'admin_allowlist',
    );
  }

  Future<({WakilUserRole role, String source})?> _lookupViaCustomHook({
    required String uid,
    required String identifier,
  }) async {
    if (_customRoleLookup == null) {
      return null;
    }
    try {
      final role = await _customRoleLookup(uid, identifier).timeout(
        _lookupTimeout,
      );
      if (role != null) {
        return (role: role, source: 'custom_role_lookup');
      }
    } catch (error) {
      debugPrint('Wakil RoleRoutingService custom hook failed: $error');
    }
    return null;
  }
}
