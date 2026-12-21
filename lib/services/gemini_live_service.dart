import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'backend_discovery.dart';

/// Lifecycle state of a realtime Gemini Live voice session.
enum GeminiLiveStatus {
  /// No session is running.
  idle,

  /// Opening the WebSocket to the Wakil backend and requesting mic access.
  connecting,

  /// Session is live and streaming the microphone to Gemini.
  listening,

  /// Gemini is currently speaking back through the device speaker.
  speaking,

  /// Session failed or ended with an error.
  error,
}

/// Realtime voice conversation with Gemini Live (`gemini-4-live`), relayed
/// through the Wakil backend WebSocket (`/api/v1/live/ws`) so the Gemini API
/// key stays server-side.
///
/// Microphone capture (16 kHz PCM16) and speaker playback (24 kHz PCM16) use
/// the native Android `AudioRecord` / `AudioTrack` bridge on
/// `np.gov.wakil.wakil_ai/live_audio`, so no extra Flutter plugins are needed.
class GeminiLiveService extends ChangeNotifier {
  GeminiLiveService();

  /// Native audio MethodChannel shared with `MainActivity.kt`.
  static const MethodChannel audioChannel = MethodChannel(
    'np.gov.wakil.wakil_ai/live_audio',
  );

  static const Duration _connectTimeout = Duration(seconds: 12);

  GeminiLiveStatus _status = GeminiLiveStatus.idle;
  String _userTranscript = '';
  String _assistantTranscript = '';
  String? _errorMessage;
  String? _modelName;
  double _level = 0;
  bool _muted = false;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _socketSubscription;
  bool _chunksWired = false;
  bool _sessionWanted = false;

  GeminiLiveStatus get status => _status;
  String get userTranscript => _userTranscript;
  String get assistantTranscript => _assistantTranscript;
  String? get errorMessage => _errorMessage;
  String? get modelName => _modelName;
  double get level => _level;
  bool get isMuted => _muted;
  bool get isActive =>
      _status == GeminiLiveStatus.connecting ||
      _status == GeminiLiveStatus.listening ||
      _status == GeminiLiveStatus.speaking;
  bool get isSpeaking => _status == GeminiLiveStatus.speaking;

  /// Starts a live voice session. Returns `true` when the session is open.
  Future<bool> start({String language = 'EN'}) async {
    if (isActive) {
      return true;
    }
    _sessionWanted = true;
    _errorMessage = null;
    _userTranscript = '';
    _assistantTranscript = '';
    _level = 0;
    _muted = false;
    _setStatus(GeminiLiveStatus.connecting);

    if (kIsWeb || !Platform.isAndroid) {
      _fail('Live voice is available on Android devices only.');
      return false;
    }

    bool granted;
    try {
      granted =
          await audioChannel.invokeMethod<bool>('hasPermission') ?? false;
    } on MissingPluginException {
      _fail('Voice capture is not available in this build.');
      return false;
    } catch (_) {
      _fail('Microphone permission is required for Live voice.');
      return false;
    }
    if (!granted) {
      _fail('Microphone permission is required for Live voice.');
      return false;
    }
    if (!_sessionWanted) {
      return false;
    }

    var base = await _resolveBase();
    if (base == null) {
      _fail('Wakil backend is unreachable. Start the server and try again.');
      return false;
    }

    try {
      WebSocket socket;
      try {
        socket = await WebSocket.connect(
          _liveUriFor(base, language).toString(),
        ).timeout(_connectTimeout);
      } catch (_) {
        // The saved backend URL may be stale; refresh discovery and retry once.
        final refreshed = await BackendDiscovery.refresh(
          timeout: const Duration(milliseconds: 1200),
        );
        if (refreshed == null || refreshed == base) {
          rethrow;
        }
        base = refreshed;
        socket = await WebSocket.connect(
          _liveUriFor(base, language).toString(),
        ).timeout(_connectTimeout);
      }
      if (!_sessionWanted) {
        unawaited(socket.close());
        return false;
      }
      _socket = socket;
      _wireAudioChannel();
      _socketSubscription = socket.listen(
        _handleServerFrame,
        onDone: _handleSocketClosed,
        onError: (Object error) => _handleSocketClosed(),
        cancelOnError: true,
      );

      // Hold off starting the mic until Gemini acknowledges setup; playback
      // can start immediately so the first audio chunk is never dropped.
      try {
        await audioChannel.invokeMethod<bool>('startPlayback');
      } catch (_) {
        // Playback failure is surfaced when audio arrives.
      }
      return true;
    } on TimeoutException {
      _fail('Timed out connecting to Live voice.');
      return false;
    } catch (_) {
      _fail('Could not open the Live voice connection.');
      return false;
    }
  }

  /// Sends a typed message into the live conversation.
  Future<void> sendText(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || !isActive) {
      return;
    }
    _userTranscript = trimmed;
    _assistantTranscript = '';
    _sendFrame({'type': 'text', 'text': trimmed});
    notifyListeners();
  }

  /// Mutes or unmutes the microphone while keeping the session open.
  Future<void> setMuted(bool muted) async {
    if (_muted == muted) {
      return;
    }
    _muted = muted;
    notifyListeners();
    if (!isActive) {
      return;
    }
    try {
      if (muted) {
        await audioChannel.invokeMethod<void>('stopCapture');
        _sendFrame({'type': 'audioStreamEnd'});
      } else {
        await audioChannel.invokeMethod<bool>('startCapture');
      }
    } catch (_) {
      // Ignore channel errors while toggling mute.
    }
  }

  /// Ends the live session and releases microphone, speaker, and socket.
  Future<void> stop() async {
    _sessionWanted = false;
    final socket = _socket;
    _socket = null;
    await _socketSubscription?.cancel();
    _socketSubscription = null;
    if (socket != null) {
      try {
        socket.add(jsonEncode({'type': 'close'}));
      } catch (_) {
        // Socket may already be closed.
      }
      try {
        await socket.close();
      } catch (_) {
        // Best effort.
      }
    }
    await _releaseAudio();
    if (_status != GeminiLiveStatus.idle) {
      _status = GeminiLiveStatus.idle;
      _level = 0;
      notifyListeners();
    }
  }

  Future<void> _releaseAudio() async {
    try {
      await audioChannel.invokeMethod<void>('stopAll');
    } catch (_) {
      // Native side unavailable (e.g. widget tests).
    }
  }

  void _wireAudioChannel() {
    if (_chunksWired) {
      return;
    }
    _chunksWired = true;
    audioChannel.setMethodCallHandler((call) async {
      if (call.method == 'onAudioChunk') {
        final args = call.arguments;
        if (args is Map && args['data'] is String) {
          if (!_muted && _socket != null) {
            _sendFrame({'type': 'audio', 'data': args['data']});
          }
          if (args['level'] is num) {
            _level = (args['level'] as num).toDouble().clamp(0.0, 1.0);
            notifyListeners();
          }
        }
      }
      return null;
    });
  }

  void _sendFrame(Map<String, dynamic> frame) {
    final socket = _socket;
    if (socket == null) {
      return;
    }
    try {
      socket.add(jsonEncode(frame));
    } catch (_) {
      // Connection dropped; onDone/onError will report it.
    }
  }

  void _handleServerFrame(dynamic raw) {
    if (raw is! String) {
      return;
    }
    late final Map<String, dynamic> frame;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return;
      }
      frame = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }
    switch (frame['type']) {
      case 'ready':
        _modelName = frame['model'] as String?;
        _setStatus(GeminiLiveStatus.listening);
        unawaited(_beginCapture());
        break;
      case 'audio':
        // Audio is forwarded straight to the native AudioTrack.
        final data = frame['data'];
        if (data is String && data.isNotEmpty) {
          if (_status != GeminiLiveStatus.speaking) {
            _setStatus(GeminiLiveStatus.speaking);
          }
          unawaited(_playChunk(data));
        }
        break;
      case 'userTranscript':
        final text = frame['text'];
        if (text is String && text.isNotEmpty) {
          _userTranscript = _appendTranscript(_userTranscript, text);
          notifyListeners();
        }
        break;
      case 'assistantTranscript':
        final text = frame['text'];
        if (text is String && text.isNotEmpty) {
          _assistantTranscript = _appendTranscript(_assistantTranscript, text);
          notifyListeners();
        }
        break;
      case 'assistantText':
        final text = frame['text'];
        if (text is String && text.isNotEmpty) {
          _assistantTranscript = _appendTranscript(_assistantTranscript, text);
          notifyListeners();
        }
        break;
      case 'turnComplete':
        if (isActive) {
          _status = GeminiLiveStatus.listening;
          _level = 0;
          notifyListeners();
        }
        break;
      case 'interrupted':
        _assistantTranscript = '';
        if (isActive) {
          _status = GeminiLiveStatus.listening;
          notifyListeners();
        }
        break;
      case 'error':
        _fail(
          (frame['message'] as String?) ?? 'Gemini Live reported an error.',
        );
        break;
      default:
        break;
    }
  }

  String _appendTranscript(String existing, String delta) {
    // Gemini Live sends incremental text fragments; join without adding spaces
    // because fragments already include their own whitespace/punctuation.
    final combined = existing + delta;
    return combined.length > 1600
        ? combined.substring(combined.length - 1600)
        : combined;
  }

  Future<void> _beginCapture() async {
    if (_socket == null || !_sessionWanted || _muted) {
      return;
    }
    try {
      await audioChannel.invokeMethod<bool>('startCapture');
    } catch (_) {
      // Capture failure is non-fatal; user can still type.
    }
  }

  Future<void> _playChunk(String data) async {
    try {
      await audioChannel.invokeMethod<void>('playChunk', {'data': data});
    } catch (_) {
      // Ignore playback errors.
    }
  }

  void _handleSocketClosed() {
    if (!_sessionWanted) {
      return;
    }
    _sessionWanted = false;
    _socket = null;
    unawaited(_socketSubscription?.cancel());
    _socketSubscription = null;
    unawaited(_releaseAudio());
    if (_status != GeminiLiveStatus.error) {
      _status = GeminiLiveStatus.idle;
      _errorMessage = 'Live voice session ended.';
      notifyListeners();
    }
  }

  void _fail(String message) {
    _sessionWanted = false;
    _errorMessage = message;
    _status = GeminiLiveStatus.error;
    _level = 0;
    notifyListeners();
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        socket.close();
      } catch (_) {
        // Best effort.
      }
    }
    unawaited(_socketSubscription?.cancel());
    _socketSubscription = null;
    unawaited(_releaseAudio());
  }

  void _setStatus(GeminiLiveStatus next) {
    if (_status == next) {
      return;
    }
    _status = next;
    notifyListeners();
  }

  Future<String?> _resolveBase() async {
    String? base = BackendDiscovery.configuredOverride ??
        BackendDiscovery.active;
    base ??= await BackendDiscovery.discover(
      timeout: const Duration(milliseconds: 1200),
      scanLocalNetwork: false,
    );
    return base ?? BackendDiscovery.platformFallback;
  }

  Uri _liveUriFor(String baseUrl, String language) {
    final lang = language.trim().toUpperCase() == 'NP' ? 'NP' : 'EN';
    var raw = baseUrl.trim();
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'http://$raw';
    }
    final parsed = Uri.parse(raw);
    final scheme = parsed.scheme == 'https' ? 'wss' : 'ws';
    return parsed.replace(
      scheme: scheme,
      path: '/api/v1/live/ws',
      queryParameters: {'language': lang},
    );
  }

  @override
  void dispose() {
    _sessionWanted = false;
    unawaited(stop());
    audioChannel.setMethodCallHandler(null);
    _chunksWired = false;
    super.dispose();
  }
}
