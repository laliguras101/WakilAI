import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'backend_auth_headers.dart';
import 'backend_discovery.dart';
import 'dictation_service.dart';
import 'gemini_live_service.dart';

/// Speech-to-text engine backed by the Wakil backend's independent Gemini
/// Transcribe rotation pool (`WS /api/v1/dictation/live`:
/// `gemini-transcribe-live-1` -> `gemini-3.5-transcribe-live`), with automatic
/// transparent fallback to on-device Android `SpeechRecognizer`
/// ([MethodChannelSpeechEngine]) whenever offline, rate-limited, or unavailable.
///
/// Reuses the existing native `np.gov.wakil.wakil_ai/live_audio` 16 kHz PCM16
/// capture bridge (`MainActivity.kt`) so zero extra plugins or permissions are
/// required.
class GeminiLiveDictationEngine implements WakilSpeechEngine {
  final MethodChannelSpeechEngine _fallbackNative;
  final MethodChannel _audioChannel;
  final String? _explicitBaseUrl;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _sub;
  bool _usingNativeFallback = false;
  bool _active = false;
  bool _handlerBound = false;
  DictationLocale _locale = DictationLocale.enUS;
  void Function(DictationTranscriptEvent event)? _onResult;
  void Function(double level)? _onSoundLevel;
  void Function(String code, String message)? _onError;

  GeminiLiveDictationEngine({
    MethodChannelSpeechEngine? nativeFallback,
    MethodChannel? audioChannel,
    String? baseUrl,
  }) : _fallbackNative = nativeFallback ?? MethodChannelSpeechEngine(),
       _audioChannel = audioChannel ?? GeminiLiveService.audioChannel,
       _explicitBaseUrl = baseUrl;

  @override
  bool get isFallbackEngine => _usingNativeFallback && _fallbackNative.isFallbackEngine;

  String? _resolveBaseUrl() {
    final raw = _explicitBaseUrl ?? BackendDiscovery.bestImmediateUrl();
    if (raw.trim().isEmpty) return null;
    return raw.trim().replaceAll(RegExp(r'/+$'), '');
  }

  Uri? _buildWsUri(DictationLocale locale, {String? baseOverride}) {
    final base = baseOverride ?? _resolveBaseUrl();
    if (base == null) return null;
    final parsed = Uri.tryParse(base);
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) return null;
    final wsScheme = parsed.scheme == 'https' ? 'wss' : 'ws';
    return parsed.replace(
      scheme: wsScheme,
      path: '${parsed.path.replaceAll(RegExp(r'/+$'), '')}/api/v1/dictation/live',
      queryParameters: <String, String>{
        'locale': locale.bcp47Tag,
        'mode': 'smart',
      },
    );
  }

  @override
  Future<bool> initialize() async {
    if (kIsWeb) return _fallbackNative.initialize();
    await _fallbackNative.initialize();
    return true;
  }

  @override
  Future<bool> hasPermission() async {
    try {
      final ok = await _audioChannel.invokeMethod<bool>('hasPermission');
      return ok ?? false;
    } catch (_) {
      return _fallbackNative.hasPermission();
    }
  }

  void _ensureAudioHandler() {
    if (_handlerBound) return;
    _handlerBound = true;
    _audioChannel.setMethodCallHandler((call) async {
      if (call.method == 'onAudioChunk' && _active && !_usingNativeFallback) {
        final args = call.arguments;
        if (args is Map) {
          final data = args['data']?.toString() ?? '';
          final level = (args['level'] as num?)?.toDouble();
          if (level != null) {
            _onSoundLevel?.call(level.clamp(0.0, 1.0));
          }
          if (data.isNotEmpty && _socket != null && _socket!.readyState == WebSocket.open) {
            try {
              _socket!.add(jsonEncode(<String, String>{'type': 'audio', 'data': data}));
            } catch (_) {
              // Ignore transient send error; close handler triggers fallback.
            }
          }
        }
      }
    });
  }

  Future<void> _switchToNativeFallback() async {
    if (_usingNativeFallback || !_active) return;
    _usingNativeFallback = true;
    await _closeSocketOnly();
    try {
      await _audioChannel.invokeMethod<void>('stopCapture');
    } catch (_) {}
    final onResult = _onResult;
    if (onResult == null) return;
    final ok = await _fallbackNative.initialize();
    if (!ok) {
      _onError?.call('stt-unavailable', 'Voice recognition is unavailable on this device.');
      return;
    }
    await _fallbackNative.startListening(
      locale: _locale,
      onResult: onResult,
      onSoundLevel: _onSoundLevel,
      onError: _onError,
    );
  }

  Future<void> _closeSocketOnly() async {
    final sub = _sub;
    _sub = null;
    if (sub != null) {
      await sub.cancel();
    }
    final ws = _socket;
    _socket = null;
    if (ws != null) {
      try {
        await ws.close();
      } catch (_) {}
    }
  }

  @override
  Future<void> startListening({
    required DictationLocale locale,
    required void Function(DictationTranscriptEvent event) onResult,
    void Function(double level)? onSoundLevel,
    void Function(String code, String message)? onError,
  }) async {
    _locale = locale;
    _onResult = onResult;
    _onSoundLevel = onSoundLevel;
    _onError = onError;
    _usingNativeFallback = false;
    _active = true;

    final wsUri = _buildWsUri(locale);
    if (kIsWeb || wsUri == null) {
      await _switchToNativeFallback();
      return;
    }

    try {
      final token = await BackendAuthHeaders.currentIdToken();
      final headers = <String, dynamic>{
        'x-wakil-app-version': BackendAuthHeaders.appVersion,
        'x-wakil-platform': BackendAuthHeaders.platformLabel,
        if (token != null) 'authorization': 'Bearer $token',
      };
      final base = _resolveBaseUrl();
      WebSocket ws;
      try {
        ws = await WebSocket.connect(wsUri.toString(), headers: headers)
            .timeout(const Duration(seconds: 6));
      } catch (e) {
        if (_explicitBaseUrl != null ||
            base == null ||
            !BackendDiscovery.isFailoverWorthyError(e)) {
          rethrow;
        }
        final nextBase = await BackendDiscovery.failoverFrom(
          base,
          timeout: BackendDiscovery.defaultRemoteTimeout,
          scanLocalNetwork: false,
          cause: e,
        );
        final nextUri = nextBase == null || nextBase == base
            ? null
            : _buildWsUri(locale, baseOverride: nextBase);
        if (nextUri == null) rethrow;
        ws = await WebSocket.connect(nextUri.toString(), headers: headers)
            .timeout(const Duration(seconds: 6));
      }
      ws.pingInterval = const Duration(seconds: 20);
      if (!_active) {
        await ws.close();
        return;
      }
      _socket = ws;

      final readyCompleter = Completer<bool>();
      _sub = ws.listen(
        (raw) {
          if (!_active || raw is! String) return;
          Map<String, dynamic> msg;
          try {
            final decoded = jsonDecode(raw);
            if (decoded is! Map<String, dynamic>) return;
            msg = decoded;
          } catch (_) {
            return;
          }
          final type = (msg['type'] ?? '').toString().toLowerCase();
          if (type == 'ready') {
            if (!readyCompleter.isCompleted) readyCompleter.complete(true);
          } else if (type == 'fallback' || type == 'error') {
            if (!readyCompleter.isCompleted) readyCompleter.complete(false);
            unawaited(_switchToNativeFallback());
          } else if (type == 'interim') {
            final txt = (msg['text'] ?? '').toString();
            if (txt.isNotEmpty) {
              _onResult?.call(
                DictationTranscriptEvent(
                  transcript: txt,
                  isFinal: false,
                  locale: _locale,
                ),
              );
            }
          } else if (type == 'final') {
            final txt = (msg['normalized_text'] ?? msg['text'] ?? '').toString();
            if (txt.isNotEmpty) {
              _onResult?.call(
                DictationTranscriptEvent(
                  transcript: txt,
                  isFinal: true,
                  locale: _locale,
                ),
              );
            }
          }
        },
        onError: (_) {
          if (!readyCompleter.isCompleted) readyCompleter.complete(false);
          if (_active) unawaited(_switchToNativeFallback());
        },
        onDone: () {
          if (!readyCompleter.isCompleted) readyCompleter.complete(false);
        },
      );

      final ready = await readyCompleter.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => false,
      );
      if (!ready || !_active) {
        if (_active) await _switchToNativeFallback();
        return;
      }

      _ensureAudioHandler();
      final started = await _audioChannel.invokeMethod<bool>('startCapture');
      if (started != true) {
        await _switchToNativeFallback();
      }
    } catch (_) {
      await _switchToNativeFallback();
    }
  }

  @override
  Future<void> stopListening() async {
    if (_usingNativeFallback) {
      _active = false;
      await _fallbackNative.stopListening();
      return;
    }
    _active = false;
    try {
      await _audioChannel.invokeMethod<void>('stopCapture');
    } catch (_) {}
    final ws = _socket;
    if (ws != null && ws.readyState == WebSocket.open) {
      try {
        ws.add(jsonEncode(<String, String>{'type': 'end'}));
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 1200));
    }
    await _closeSocketOnly();
  }

  @override
  Future<void> cancelListening() async {
    _active = false;
    if (_usingNativeFallback) {
      await _fallbackNative.cancelListening();
      return;
    }
    try {
      await _audioChannel.invokeMethod<void>('stopCapture');
    } catch (_) {}
    final ws = _socket;
    if (ws != null && ws.readyState == WebSocket.open) {
      try {
        ws.add(jsonEncode(<String, String>{'type': 'cancel'}));
      } catch (_) {}
    }
    await _closeSocketOnly();
  }

  @override
  Future<void> dispose() async {
    _active = false;
    await _closeSocketOnly();
    await _fallbackNative.dispose();
  }
}
