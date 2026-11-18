import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'firebase_bootstrap.dart';

/// User workspace authorization roles for Wakil (`US-14`).
enum WakilUserRole {
  /// Administrative governance role routed to `AdminWorkspaceScreen`.
  admin,

  /// Standard citizen or advocate role routed to `MainWorkspaceScreen`.
  citizen,
}

/// Abstract key-value persistence layer used by [SessionService].
///
/// Decouples session storage from platform channels so unit tests and
/// unsupported platforms execute hermetically without crashes.
abstract interface class SecureKeyValueStore {
  /// Reads a stored string value for [key], or `null` if absent.
  Future<String?> read(String key);

  /// Persists [value] under [key].
  Future<void> write(String key, String value);

  /// Deletes the entry for [key].
  Future<void> delete(String key);

  /// Removes all entries managed by this store.
  Future<void> deleteAll();
}

/// [SecureKeyValueStore] backed by [FlutterSecureStorage] with transparent
/// in-memory fallback when native platform channels are unavailable.
class ResilientSecureStorage implements SecureKeyValueStore {
  final FlutterSecureStorage _storage;
  final Map<String, String> _memoryFallback = <String, String>{};
  bool _usingMemoryFallback = false;

  /// Creates a [ResilientSecureStorage] wrapping [storage].
  ResilientSecureStorage({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(storageNamespace: 'wakil_ai_session'),
            );

  /// Whether storage fell back to in-memory persistence due to missing
  /// platform channels or platform storage failure.
  bool get isUsingMemoryFallback => _usingMemoryFallback;

  Future<T> _runWithFallback<T>(
    Future<T> Function() primary,
    T Function() fallback,
  ) async {
    if (_usingMemoryFallback) {
      return fallback();
    }
    try {
      return await primary();
    } catch (error) {
      // MissingPluginException, PlatformException, or UnsupportedError in tests
      // switches safely to deterministic in-memory storage.
      debugPrint(
        'Wakil SessionService switching to in-memory storage fallback: $error',
      );
      _usingMemoryFallback = true;
      return fallback();
    }
  }

  @override
  Future<String?> read(String key) {
    return _runWithFallback(
      () => _storage.read(key: key),
      () => _memoryFallback[key],
    );
  }

  @override
  Future<void> write(String key, String value) {
    return _runWithFallback(
      () async {
        await _storage.write(key: key, value: value);
        _memoryFallback[key] = value;
      },
      () async {
        _memoryFallback[key] = value;
      },
    );
  }

  @override
  Future<void> delete(String key) {
    return _runWithFallback(
      () async {
        await _storage.delete(key: key);
        _memoryFallback.remove(key);
      },
      () async {
        _memoryFallback.remove(key);
      },
    );
  }

  @override
  Future<void> deleteAll() {
    return _runWithFallback(
      () async {
        await _storage.deleteAll();
        _memoryFallback.clear();
      },
      () async {
        _memoryFallback.clear();
      },
    );
  }
}

/// Pure in-memory [SecureKeyValueStore] for deterministic testing.
class InMemoryKeyValueStore implements SecureKeyValueStore {
  final Map<String, String> _data = <String, String>{};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async => _data[key] = value;

  @override
  Future<void> delete(String key) async => _data.remove(key);

  @override
  Future<void> deleteAll() async => _data.clear();
}

/// Immutable representation of an active or remembered Wakil user session.

/// Manages disclaimer consent state (`US-03`) and secure persistence.
class SessionService {
  static const String disclaimerAcceptedKey = 'wakil.onboarding.disclaimer_ok';
  final SecureKeyValueStore _store;

  SessionService({SecureKeyValueStore? store})
      : _store = store ?? ResilientSecureStorage();

  Future<bool> hasAcceptedDisclaimer() async {
    final raw = await _store.read(disclaimerAcceptedKey);
    return raw == 'true';
  }

  Future<void> setDisclaimerAccepted(bool accepted) async {
    await _store.write(disclaimerAcceptedKey, accepted ? 'true' : 'false');
  }

  Future<void> dispose() async {}
}
