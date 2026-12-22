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

/// An attachment (image, video, PDF, or text file) shared into a Live session.
class LiveAttachment {
  final String name;
  final String mimeType;
  final int sizeBytes;
  final String base64Data;
  final Uint8List? previewBytes;

  const LiveAttachment({
    required this.name,
    required this.mimeType,
    required this.sizeBytes,
    required this.base64Data,
    this.previewBytes,
  });

  bool get isImage => mimeType.startsWith('image/');
  bool get isVideo => mimeType.startsWith('video/');
  bool get isPdf => mimeType == 'application/pdf';

  String get formattedSize {
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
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
  String _turnUserBuffer = '';
  String _turnAssistantBuffer = '';
  bool _userTurnFinished = false;
  bool _assistantTurnFinished = false;
  Timer? _captionClearTimer;
  String? _errorMessage;
  String? _modelName;
  double _level = 0;
  bool _muted = false;
  bool _videoActive = false;
  int? _videoTextureId;
  int _videoRotationDegrees = 0;
  bool _videoMirrored = false;
  int _videoWidth = 1080;
  int _videoHeight = 1440;
  bool _videoFrontCamera = false;
  final List<LiveAttachment> _attachments = <LiveAttachment>[];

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
  bool get isVideoActive => _videoActive;
  int? get videoTextureId => _videoTextureId;
  int get videoRotationDegrees => _videoRotationDegrees;
  bool get videoMirrored => _videoMirrored;
  int get videoWidth => _videoWidth;
  int get videoHeight => _videoHeight;
  bool get videoFrontCamera => _videoFrontCamera;
  List<LiveAttachment> get attachments =>
      List<LiveAttachment>.unmodifiable(_attachments);
  bool get isActive =>
      _status == GeminiLiveStatus.connecting ||
      _status == GeminiLiveStatus.listening ||
      _status == GeminiLiveStatus.speaking;
  bool get isSpeaking => _status == GeminiLiveStatus.speaking;

  void Function(Map<String, dynamic> event)? onMemoryEvent;
  void Function(String userText, String assistantText)? onTurnCompleted;

  void _emitTurnIfPresent({bool resetUser = true, bool resetAssistant = true}) {
    final u = _turnUserBuffer.trim();
    final a = _turnAssistantBuffer.trim();
    if (resetUser) _turnUserBuffer = '';
    if (resetAssistant) _turnAssistantBuffer = '';
    if (u.isNotEmpty || a.isNotEmpty) {
      onTurnCompleted?.call(u, a);
    }
  }

  /// Starts a live voice session. Returns `true` when the session is open.
  Future<bool> start({
    String language = 'EN',
    String? userId,
    String? chatId,
    bool temporaryChat = false,
  }) async {
    if (isActive) {
      return true;
    }
    _sessionWanted = true;
    _errorMessage = null;
    _userTranscript = '';
    _assistantTranscript = '';
    _turnUserBuffer = '';
    _turnAssistantBuffer = '';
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
          _liveUriFor(
            base,
            language,
            userId: userId,
            chatId: chatId,
            temporaryChat: temporaryChat,
          ).toString(),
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
          _liveUriFor(
            base,
            language,
            userId: userId,
            chatId: chatId,
            temporaryChat: temporaryChat,
          ).toString(),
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
    _turnUserBuffer = trimmed;
    _assistantTranscript = '';
    _turnAssistantBuffer = '';
    _sendFrame({'type': 'text', 'text': trimmed});
    notifyListeners();
  }

  /// Toggles live camera video streaming to Gemini Live.
  Future<bool> toggleVideo() async {
    if (_videoActive) {
      await stopVideo();
      return false;
    }
    if (!isActive) {
      return false;
    }
    if (kIsWeb || !Platform.isAndroid) {
      _errorMessage = 'Live camera is available on Android devices only.';
      notifyListeners();
      return false;
    }
    bool granted;
    try {
      granted =
          await audioChannel.invokeMethod<bool>('hasCameraPermission') ?? false;
    } on MissingPluginException {
      _errorMessage = 'Camera capture is not available in this build.';
      notifyListeners();
      return false;
    } catch (_) {
      _errorMessage = 'Camera permission is required for Live video.';
      notifyListeners();
      return false;
    }
    if (!granted) {
      _errorMessage = 'Camera permission is required for Live video.';
      notifyListeners();
      return false;
    }
    try {
      final result = await audioChannel.invokeMapMethod<String, dynamic>(
        'startVideoCapture',
      );
      if (result != null && result['textureId'] is num) {
        _videoTextureId = (result['textureId'] as num).toInt();
        _videoRotationDegrees = (result['rotation'] is num)
            ? (result['rotation'] as num).toInt()
            : 0;
        _videoMirrored = result['mirror'] == true;
        _videoWidth = (result['width'] is num)
            ? (result['width'] as num).toInt()
            : 1080;
        _videoHeight = (result['height'] is num)
            ? (result['height'] as num).toInt()
            : 1440;
        _videoFrontCamera = result['front'] == true;
        _videoActive = true;
        _errorMessage = null;
        notifyListeners();
        return true;
      }
      _errorMessage = 'Could not start camera preview.';
      notifyListeners();
      return false;
    } catch (_) {
      _errorMessage = 'Could not start camera preview.';
      notifyListeners();
      return false;
    }
  }

  /// Switches between rear and front cameras while video is active.
  Future<void> switchCamera() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final result = await audioChannel.invokeMapMethod<String, dynamic>(
        'switchCamera',
      );
      if (result != null && result['textureId'] is num) {
        _videoTextureId = (result['textureId'] as num).toInt();
        _videoRotationDegrees = (result['rotation'] is num)
            ? (result['rotation'] as num).toInt()
            : 0;
        _videoMirrored = result['mirror'] == true;
        _videoWidth = (result['width'] is num)
            ? (result['width'] as num).toInt()
            : 1080;
        _videoHeight = (result['height'] is num)
            ? (result['height'] as num).toInt()
            : 1440;
        _videoFrontCamera = result['front'] == true;
        notifyListeners();
      }
    } catch (_) {
      // Ignore camera flip errors.
    }
  }

  /// Stops live camera streaming and releases the hardware preview texture.
  Future<void> stopVideo() async {
    if (!_videoActive && _videoTextureId == null) {
      return;
    }
    _videoActive = false;
    _videoTextureId = null;
    notifyListeners();
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await audioChannel.invokeMethod<void>('stopVideoCapture');
      } catch (_) {
        // Ignore native stop errors.
      }
    }
  }

  /// Opens the native Android picker for images, videos, PDFs, or text files
  /// without requiring an active Live session (reusable in normal text chat).
  static Future<LiveAttachment?> pickFile({List<String>? mimeTypes}) async {
    if (kIsWeb || !Platform.isAndroid) {
      return null;
    }
    try {
      final result = await audioChannel.invokeMapMethod<String, dynamic>(
        'pickFile',
        mimeTypes == null ? null : <String, dynamic>{'mimeTypes': mimeTypes},
      );
      if (result == null) {
        return null;
      }
      final name = (result['name'] ?? 'attachment').toString();
      final mimeType = (result['mimeType'] ?? 'application/octet-stream')
          .toString();
      final sizeBytes = (result['size'] is num)
          ? (result['size'] as num).toInt()
          : 0;
      final data = (result['data'] ?? '').toString();
      if (data.isEmpty) {
        return null;
      }
      Uint8List? previewBytes;
      if (mimeType.startsWith('image/')) {
        try {
          previewBytes = base64Decode(data);
        } catch (_) {
          previewBytes = null;
        }
      }
      return LiveAttachment(
        name: name,
        mimeType: mimeType,
        sizeBytes: sizeBytes,
        base64Data: data,
        previewBytes: previewBytes,
      );
    } catch (_) {
      return null;
    }
  }

  /// Opens the native Android picker for images, videos, PDFs, or text files
  /// and sends the selected file straight into the active Live session.
  Future<LiveAttachment?> pickAndSendFile({List<String>? mimeTypes}) async {
    if (kIsWeb || !Platform.isAndroid) {
      _errorMessage = 'File picking is available on Android devices only.';
      notifyListeners();
      return null;
    }
    try {
      final attachment = await pickFile(mimeTypes: mimeTypes);
      if (attachment == null) {
        return null;
      }
      _attachments.add(attachment);
      _errorMessage = null;
      if (isActive) {
        _sendFrame({
          'type': 'file',
          'name': attachment.name,
          'mimeType': attachment.mimeType,
          'data': attachment.base64Data,
        });
      }
      notifyListeners();
      return attachment;
    } on PlatformException catch (e) {
      _errorMessage = e.message ?? 'Could not attach file.';
      notifyListeners();
      return null;
    } catch (_) {
      _errorMessage = 'Could not attach file.';
      notifyListeners();
      return null;
    }
  }

  /// Removes an attachment chip from the inline live strip.
  void removeAttachment(int index) {
    if (index < 0 || index >= _attachments.length) return;
    _attachments.removeAt(index);
    notifyListeners();
  }

  /// Clears any pending non-fatal media error message.
  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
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
    _captionClearTimer?.cancel();
    _captionClearTimer = null;
    _emitTurnIfPresent();
    await _releaseAudio();
    _videoActive = false;
    _videoTextureId = null;
    _userTranscript = '';
    _assistantTranscript = '';
    _turnUserBuffer = '';
    _turnAssistantBuffer = '';
    _userTurnFinished = false;
    _assistantTurnFinished = false;
    _attachments.clear();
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
      } else if (call.method == 'onVideoFrame') {
        final args = call.arguments;
        if (args is Map && args['data'] is String) {
          if (_videoActive && _socket != null) {
            _sendFrame({
              'type': 'video',
              'data': args['data'] as String,
              'mimeType': (args['mimeType'] as String?) ?? 'image/jpeg',
            });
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
          _captionClearTimer?.cancel();
          _userTurnFinished = true;
          if (_status != GeminiLiveStatus.speaking) {
            _setStatus(GeminiLiveStatus.speaking);
          }
          unawaited(_playChunk(data));
        }
        break;
      case 'userTranscript':
        final rawText = frame['text'];
        if (rawText is String && rawText.isNotEmpty) {
          final text = _normalizeWakilBrandText(rawText);
          _captionClearTimer?.cancel();
          if (_userTurnFinished) {
            _userTranscript = text.trimLeft();
            _turnUserBuffer = text.trimLeft();
            _assistantTranscript = '';
            _turnAssistantBuffer = '';
            _userTurnFinished = false;
            _assistantTurnFinished = false;
          } else {
            _userTranscript = _appendTranscript(_userTranscript, text);
            _turnUserBuffer = _appendTranscript(_turnUserBuffer, text);
          }
          if (frame['finished'] == true) {
            _userTurnFinished = true;
          }
          notifyListeners();
        }
        break;
      case 'assistantTranscript':
        final text = frame['text'];
        if (text is String && text.isNotEmpty) {
          _captionClearTimer?.cancel();
          _userTurnFinished = true;
          if (_assistantTurnFinished) {
            _assistantTranscript = text.trimLeft();
            _turnAssistantBuffer = text.trimLeft();
            _assistantTurnFinished = false;
          } else {
            _assistantTranscript = _appendTranscript(
              _assistantTranscript,
              text,
            );
            _turnAssistantBuffer = _appendTranscript(
              _turnAssistantBuffer,
              text,
            );
          }
          if (frame['finished'] == true) {
            _assistantTurnFinished = true;
          }
          notifyListeners();
        }
        break;
      case 'assistantText':
        final text = frame['text'];
        if (text is String && text.isNotEmpty) {
          _captionClearTimer?.cancel();
          _userTurnFinished = true;
          if (_assistantTurnFinished) {
            _assistantTranscript = text.trimLeft();
            _turnAssistantBuffer = text.trimLeft();
            _assistantTurnFinished = false;
          } else {
            _assistantTranscript = _appendTranscript(
              _assistantTranscript,
              text,
            );
            _turnAssistantBuffer = _appendTranscript(
              _turnAssistantBuffer,
              text,
            );
          }
          notifyListeners();
        }
        break;
      case 'turnComplete':
        if (isActive) {
          _emitTurnIfPresent();
          _status = GeminiLiveStatus.listening;
          _level = 0;
          _userTurnFinished = true;
          _assistantTurnFinished = true;
          // Clear previous user caption right away so turns never stack up.
          _userTranscript = '';
          _captionClearTimer?.cancel();
          _captionClearTimer = Timer(const Duration(seconds: 3), () {
            if (_assistantTurnFinished && _status == GeminiLiveStatus.listening) {
              _assistantTranscript = '';
              notifyListeners();
            }
          });
          notifyListeners();
        }
        break;
      case 'interrupted':
        _emitTurnIfPresent();
        _captionClearTimer?.cancel();
        _assistantTranscript = '';
        _userTurnFinished = true;
        _assistantTurnFinished = true;
        unawaited(audioChannel.invokeMethod<void>('flushPlayback'));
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
      case 'memoryUpdated':
        final ev = frame['event'];
        if (ev is Map) {
          onMemoryEvent?.call(Map<String, dynamic>.from(ev));
        }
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

  Uri _liveUriFor(
    String baseUrl,
    String language, {
    String? userId,
    String? chatId,
    bool temporaryChat = false,
  }) {
    final lang = language.trim().toUpperCase() == 'NP' ? 'NP' : 'EN';
    var raw = baseUrl.trim();
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'http://$raw';
    }
    final parsed = Uri.parse(raw);
    final scheme = parsed.scheme == 'https' ? 'wss' : 'ws';
    final params = <String, String>{
      'language': lang,
      if (userId != null && userId.trim().isNotEmpty) 'userId': userId.trim(),
      if (chatId != null && chatId.trim().isNotEmpty) 'chatId': chatId.trim(),
      if (temporaryChat) 'temporaryChat': 'true',
    };
    return parsed.replace(
      scheme: scheme,
      path: '/api/v1/live/ws',
      queryParameters: params,
    );
  }

  static final RegExp _wakilPhoneticEnRe = RegExp(
    r'\b(?:vakil|bakil|vakeel|bakeel|wakeel|wakell|waqil|vaquil|baqil|'
    r'wakhil|vakhil|bakhil|wekil|vekil|bekil|vakheel|bakheel|wakheel|wacil|vacil)\b',
    caseSensitive: false,
  );
  static final RegExp _wakilPhoneticNeRe = RegExp(r'(?:वाकील|बकिल|भकिल|बाकिल|भाकिल)');

  static String _normalizeWakilBrandText(String raw) {
    return raw
        .replaceAll(_wakilPhoneticEnRe, 'Wakil')
        .replaceAll(_wakilPhoneticNeRe, 'वाकिल');
  }

  @override
  void dispose() {
    _captionClearTimer?.cancel();
    _sessionWanted = false;
    unawaited(stop());
    audioChannel.setMethodCallHandler(null);
    _chunksWired = false;
    super.dispose();
  }
}
