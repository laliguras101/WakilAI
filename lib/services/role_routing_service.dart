import 'package:flutter/foundation.dart';

import 'session_service.dart';

/// Destination workspace selected by role-based routing (`US-14`).
enum WorkspaceDestination {
  adminWorkspace,
  mainWorkspace,
}

@immutable
class RoleResolutionResult {
  final WakilUserRole role;
  final WorkspaceDestination destination;
  final String source;

  const RoleResolutionResult({
    required this.role,
    required this.destination,
    required this.source,
  });

  bool get isAdmin => role == WakilUserRole.admin;
}

class RoleRoutingService {
  static const String officialAdminDomain = '@wakil.gov.np';

  RoleRoutingService();

  bool isAdminIdentifier(String identifier) {
    final clean = identifier.toLowerCase().trim();
    if (clean.isEmpty) {
      return false;
    }
    return clean.contains('admin') || clean.endsWith(officialAdminDomain);
  }

  WakilUserRole resolveRoleSync(String identifier) {
    return isAdminIdentifier(identifier)
        ? WakilUserRole.admin
        : WakilUserRole.citizen;
  }

  WorkspaceDestination destinationForIdentifier(String identifier) {
    return destinationForRole(resolveRoleSync(identifier));
  }

  WorkspaceDestination destinationForRole(WakilUserRole role) {
    switch (role) {
      case WakilUserRole.admin:
        return WorkspaceDestination.adminWorkspace;
      case WakilUserRole.citizen:
        return WorkspaceDestination.mainWorkspace;
    }
  }

  Future<RoleResolutionResult> resolveRole({
    required String identifier,
    String? uid,
    bool allowFirestoreLookup = true,
    bool isTestMode = false,
  }) async {
    final fallbackRole = resolveRoleSync(identifier);
    return RoleResolutionResult(
      role: fallbackRole,
      destination: destinationForRole(fallbackRole),
      source: isTestMode ? 'test_mode_rule' : 'identifier_rule',
    );
  }
}
