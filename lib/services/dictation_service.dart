import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'firebase_bootstrap.dart';
import 'gemini_dictation_engine.dart';
import 'session_service.dart';

/// Supported speech-to-text dictation locales for Wakil (`US-18`).
enum DictationLocale {
  /// English (United States / International legal inquiry).
  enUS(
    bcp47Tag: 'en-US',
    firestoreCode: 'EN',
    shortBadge: 'EN',
    displayName: 'English',
    samplePrompt:
        'Analyze a residential tenancy notice under Muluki Dewani Samhita',
  ),

  /// Nepali (Nepal Devanagari legal inquiry).
  neNP(
    bcp47Tag: 'ne-NP',
    firestoreCode: 'NP',
    shortBadge: 'ने',
    displayName: 'नेपाली',
    samplePrompt: 'घरबेटीले ७ दिनमा घर खाली गर्न सूचना दिन मिल्छ?',
  );

  /// BCP-47 speech recognition locale code passed to platform SpeechRecognizer.
  final String bcp47Tag;

  /// Canonical language code stored in Firestore `ChatSession` & `SystemConfig`.
  final String firestoreCode;

  /// Short pill badge text (`EN` / `ने`).
  final String shortBadge;

  /// Human-readable label shown in the dictation control bar.
  final String displayName;

  /// Deterministic fallback sample legal prompt when running without mic hardware.
  final String samplePrompt;

  const DictationLocale({
    required this.bcp47Tag,
    required this.firestoreCode,
    required this.shortBadge,
    required this.displayName,
    required this.samplePrompt,
  });

  /// Parses a persisted language code (`EN`/`NP` or `en-US`/`ne-NP`).
  static DictationLocale fromCode(String? code) {
    final normalized = (code ?? '').trim().toUpperCase();
    if (normalized == 'NP' ||
        normalized == 'NE' ||
        normalized == 'NE-NP' ||
        normalized == 'NE_NP') {
      return DictationLocale.neNP;
    }
    return DictationLocale.enUS;
  }
}

/// Lifecycle state of a voice dictation session (`US-18`).
enum DictationStatus {
  /// Microphone is idle and ready to dictate.
  idle,

  /// Speech engine / permission check is initializing.
  initializing,

  /// Actively capturing speech and streaming transcripts.
  listening,

  /// Finalizing recognition after the user stops speaking.
  processing,

  /// Dictation completed cleanly and populated the prompt field.
  completed,

  /// Recoverable error (permission denied, no speech detected, engine unavailable).
  error,
}

/// Event emitted by a [WakilSpeechEngine] while dictating.
@immutable
class DictationTranscriptEvent {
  /// Transcribed text segment produced by the recognizer.
  final String transcript;

  /// Whether this is the final recognized result for the utterance.
  final bool isFinal;

  /// Optional speech recognizer confidence score (`0.0` - `1.0`).
  final double? confidence;

  /// Locale used during recognition.
  final DictationLocale locale;

  /// Creates a [DictationTranscriptEvent].
  const DictationTranscriptEvent({
    required this.transcript,
    required this.isFinal,
    required this.locale,
    this.confidence,
  });
}

/// Immutable snapshot of [DictationService] UI and persistence state.
@immutable
class DictationSnapshot {
  /// Current dictation lifecycle state.
  final DictationStatus status;

  /// Active speech recognition language (`en-US` or `ne-NP`).
  final DictationLocale locale;

  /// Latest live transcript from the current dictation session.
  final String liveTranscript;

  /// Normalized audio input level (`0.0` to `1.0`) for waveform animation.
  final double soundLevel;

  /// Whether dictation ran via local/offline fallback rather than native STT.
  final bool isFallbackMode;

  /// User-facing status or error message.
  final String? statusMessage;

  /// Machine-readable error code when [status] is [DictationStatus.error].
  final String? errorCode;

  /// Creates a [DictationSnapshot].
  const DictationSnapshot({
    required this.status,
    required this.locale,
    this.liveTranscript = '',
    this.soundLevel = 0.0,
    this.isFallbackMode = false,
    this.statusMessage,
    this.errorCode,
  });

  /// Whether the microphone is currently capturing or initializing speech.
  bool get isActive =>
      status == DictationStatus.initializing ||
      status == DictationStatus.listening ||
      status == DictationStatus.processing;

  /// Returns a copy with updated fields.
  DictationSnapshot copyWith({
    DictationStatus? status,
    DictationLocale? locale,
    String? liveTranscript,
    double? soundLevel,
    bool? isFallbackMode,
    String? statusMessage,
    bool clearStatusMessage = false,
    String? errorCode,
    bool clearErrorCode = false,
  }) {
    return DictationSnapshot(
      status: status ?? this.status,
      locale: locale ?? this.locale,
      liveTranscript: liveTranscript ?? this.liveTranscript,
      soundLevel: soundLevel ?? this.soundLevel,
      isFallbackMode: isFallbackMode ?? this.isFallbackMode,
      statusMessage: clearStatusMessage
          ? null
          : (statusMessage ?? this.statusMessage),
      errorCode: clearErrorCode ? null : (errorCode ?? this.errorCode),
    );
  }
}

/// Persisted record of a voice-dictated legal inquiry (`US-18` Database layer).
@immutable
class VoiceInquiryRecord {
  /// Firestore/local chat thread ID.
  final String chatId;

  /// Firestore/local message ID.
  final String messageId;

  /// Owner user identifier.
  final String userId;

  /// Transcribed and normalized legal query content.
  final String content;

  /// Language code (`EN` or `NP`).
  final String language;

  /// Message sender tag matching `firestore.rules` (`VOICE`).
  final String sender;

  /// Whether persisted to live Cloud Firestore or local fallback storage.
  final bool persistedToFirestore;

  /// UTC creation timestamp.
  final DateTime createdAt;

  /// Creates a [VoiceInquiryRecord].
  const VoiceInquiryRecord({
    required this.chatId,
    required this.messageId,
    required this.userId,
    required this.content,
    required this.language,
    required this.sender,
    required this.persistedToFirestore,
    required this.createdAt,
  });
}

/// Platform speech recognition abstraction for dependency injection and testing.
abstract interface class WakilSpeechEngine {
  /// Whether this engine uses deterministic offline fallback rather than native STT.
  bool get isFallbackEngine;

  /// Initializes the speech recognizer and returns whether STT is available.
  Future<bool> initialize();

  /// Checks (and requests if needed) microphone recording permission.
  Future<bool> hasPermission();

  /// Begins listening for speech in [locale] and forwards partial/final results.
  Future<void> startListening({
    required DictationLocale locale,
    required void Function(DictationTranscriptEvent event) onResult,
    void Function(double level)? onSoundLevel,
    void Function(String code, String message)? onError,
  });

  /// Stops capturing audio and triggers final recognition result if available.
  Future<void> stopListening();

  /// Cancels an active recognition session without committing results.
  Future<void> cancelListening();

  /// Releases native platform resources.
  Future<void> dispose();
}

/// Native platform-channel speech recognition engine backed by Android
/// `SpeechRecognizer` (`MainActivity.kt`) with safe fallback when plugins are absent.
class MethodChannelSpeechEngine implements WakilSpeechEngine {
  /// MethodChannel shared with native Android/iOS host implementation.
  static const String channelName = 'np.gov.wakil.wakil_ai/speech';

  final MethodChannel _channel;
  bool _initialized = false;
  bool _channelUnavailable = false;
  DictationLocale _activeLocale = DictationLocale.enUS;
  void Function(DictationTranscriptEvent event)? _onResult;
  void Function(double level)? _onSoundLevel;
  void Function(String code, String message)? _onError;

  /// Creates a [MethodChannelSpeechEngine].
  MethodChannelSpeechEngine({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName) {
    _channel.setMethodCallHandler(_handleNativeCallback);
  }

  @override
  bool get isFallbackEngine => _channelUnavailable;

  Future<dynamic> _handleNativeCallback(MethodCall call) async {
    final args = call.arguments;
    final map = args is Map
        ? Map<Object?, Object?>.from(args)
        : const <Object?, Object?>{};

    switch (call.method) {
      case 'onTranscript':
        final text = (map['text'] as String? ?? '').trim();
        final isFinal = map['isFinal'] == true;
        final confidenceRaw = map['confidence'];
        final confidence = confidenceRaw is num
            ? confidenceRaw.toDouble()
            : null;
        if (text.isNotEmpty) {
          _onResult?.call(
            DictationTranscriptEvent(
              transcript: text,
              isFinal: isFinal,
              confidence: confidence,
              locale: _activeLocale,
            ),
          );
        }
        return null;
      case 'onSoundLevel':
        final levelRaw = map['level'];
        if (levelRaw is num) {
          _onSoundLevel?.call(levelRaw.toDouble().clamp(0.0, 1.0));
        }
        return null;
      case 'onError':
        final code = map['code'] as String? ?? 'speech-error';
        final message =
            map['message'] as String? ??
            'Speech recognition failed. Please try again.';
        _onError?.call(code, message);
        return null;
      default:
        return null;
    }
  }

  @override
  Future<bool> initialize() async {
    if (_channelUnavailable) {
      return false;
    }
    if (_initialized) {
      return true;
    }
    try {
      final available = await _channel.invokeMethod<bool>('initialize');
      _initialized = available ?? false;
      return _initialized;
    } on MissingPluginException {
      _channelUnavailable = true;
      return false;
    } on PlatformException catch (error) {
      debugPrint('Wakil MethodChannelSpeechEngine init warning: $error');
      return false;
    }
  }

  @override
  Future<bool> hasPermission() async {
    if (_channelUnavailable) {
      return false;
    }
    try {
      final granted = await _channel.invokeMethod<bool>('hasPermission');
      return granted ?? false;
    } on MissingPluginException {
      _channelUnavailable = true;
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> startListening({
    required DictationLocale locale,
    required void Function(DictationTranscriptEvent event) onResult,
    void Function(double level)? onSoundLevel,
    void Function(String code, String message)? onError,
  }) async {
    _activeLocale = locale;
    _onResult = onResult;
    _onSoundLevel = onSoundLevel;
    _onError = onError;

    if (_channelUnavailable) {
      onError?.call(
        'speech-unavailable',
        'Device speech recognizer is unavailable.',
      );
      return;
    }

    try {
      await _channel.invokeMethod<void>('startListening', <String, dynamic>{
        'locale': locale.bcp47Tag,
      });
    } on MissingPluginException {
      _channelUnavailable = true;
      onError?.call(
        'speech-unavailable',
        'Device speech recognizer is unavailable.',
      );
    } on PlatformException catch (error) {
      onError?.call(
        error.code,
        error.message ?? 'Unable to start speech recognition.',
      );
    }
  }

  @override
  Future<void> stopListening() async {
    if (_channelUnavailable) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('stopListening');
    } on MissingPluginException {
      _channelUnavailable = true;
    } on PlatformException catch (error) {
      debugPrint('Wakil stopListening warning: $error');
    }
  }

  @override
  Future<void> cancelListening() async {
    if (_channelUnavailable) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('cancelListening');
    } on MissingPluginException {
      _channelUnavailable = true;
    } on PlatformException catch (error) {
      debugPrint('Wakil cancelListening warning: $error');
    }
  }

  @override
  Future<void> dispose() async {
    _onResult = null;
    _onSoundLevel = null;
    _onError = null;
    if (!_channelUnavailable) {
      _channel.setMethodCallHandler(null);
    }
  }
}

/// Deterministic offline/test speech engine used when native STT is absent
/// or injected in automated unit/widget tests.
class FallbackSpeechEngine implements WakilSpeechEngine {
  /// Optional custom transcripts keyed by locale.
  final Map<DictationLocale, String> transcriptsByLocale;

  /// Simulated error code/message if testing failure scenarios.
  final String? simulatedErrorCode;

  /// Simulated error message if [simulatedErrorCode] is non-null.
  final String? simulatedErrorMessage;

  /// Whether permission check succeeds.
  final bool permissionGranted;

  /// Whether [startListening] emits a transcript automatically.
  final bool autoEmitSample;

  bool _listening = false;
  void Function(DictationTranscriptEvent event)? _onResult;
  DictationLocale _lastLocale = DictationLocale.enUS;

  /// Creates a [FallbackSpeechEngine].
  FallbackSpeechEngine({
    this.transcriptsByLocale = const <DictationLocale, String>{},
    this.simulatedErrorCode,
    this.simulatedErrorMessage,
    this.permissionGranted = true,
    this.autoEmitSample = false,
  });

  /// Whether the fallback engine is currently listening.
  bool get isListening => _listening;

  @override
  bool get isFallbackEngine => true;

  @override
  Future<bool> initialize() async => permissionGranted;

  @override
  Future<bool> hasPermission() async => permissionGranted;

  @override
  Future<void> startListening({
    required DictationLocale locale,
    required void Function(DictationTranscriptEvent event) onResult,
    void Function(double level)? onSoundLevel,
    void Function(String code, String message)? onError,
  }) async {
    _lastLocale = locale;
    _onResult = onResult;

    if (!permissionGranted) {
      _listening = false;
      onError?.call(
        'permission-denied',
        'Microphone permission is required for voice dictation.',
      );
      return;
    }

    if (simulatedErrorCode != null) {
      _listening = false;
      onError?.call(
        simulatedErrorCode!,
        simulatedErrorMessage ?? 'Simulated speech error.',
      );
      return;
    }

    _listening = true;
    onSoundLevel?.call(0.65);

    if (autoEmitSample) {
      final text = transcriptsByLocale[locale] ?? locale.samplePrompt;
      onResult(
        DictationTranscriptEvent(
          transcript: text,
          isFinal: true,
          confidence: 0.96,
          locale: locale,
        ),
      );
      _listening = false;
      onSoundLevel?.call(0.0);
    }
  }

  /// Programmatically pushes a partial or final transcript during listening.
  void emitTranscript(
    String text, {
    bool isFinal = false,
    double confidence = 0.95,
  }) {
    if (!_listening) {
      return;
    }
    _onResult?.call(
      DictationTranscriptEvent(
        transcript: text,
        isFinal: isFinal,
        confidence: confidence,
        locale: _lastLocale,
      ),
    );
    if (isFinal) {
      _listening = false;
    }
  }

  @override
  Future<void> stopListening() async {
    if (_listening) {
      final fallbackText =
          transcriptsByLocale[_lastLocale] ?? _lastLocale.samplePrompt;
      _onResult?.call(
        DictationTranscriptEvent(
          transcript: fallbackText,
          isFinal: true,
          confidence: 0.94,
          locale: _lastLocale,
        ),
      );
    }
    _listening = false;
  }

  @override
  Future<void> cancelListening() async {
    _listening = false;
  }

  @override
  Future<void> dispose() async {
    _listening = false;
    _onResult = null;
  }
}

/// Manages `US-18` Speech-to-Text Voice Dictation (Frontend state, Native/Fallback
/// STT engine, and Firestore/Local persistence for language & `VOICE` messages).
class DictationService extends ChangeNotifier {
  static const String _localeStorageKey = 'wakil.dictation.preferred_locale';
  static const String _defaultSystemPrompt =
      'Provide grounded legal information under Nepal statutes and Supreme Court precedents.';

  final WakilSpeechEngine _primaryEngine;
  final FallbackSpeechEngine _fallbackEngine;
  final SecureKeyValueStore _keyValueStore;
  final FirebaseFirestore? _firestoreOverride;
  final FirebaseAuth? _authOverride;

  DictationSnapshot _snapshot;
  final List<VoiceInquiryRecord> _recordedVoiceInquiries =
      <VoiceInquiryRecord>[];
  String _draftPrefix = '';
  bool _usingFallback = false;
  bool _disposed = false;

  /// Creates a [DictationService].
  DictationService({
    WakilSpeechEngine? speechEngine,
    FallbackSpeechEngine? fallbackEngine,
    SecureKeyValueStore? keyValueStore,
    FirebaseFirestore? firestore,
    FirebaseAuth? firebaseAuth,
    DictationLocale initialLocale = DictationLocale.enUS,
  }) : _primaryEngine = speechEngine ?? GeminiLiveDictationEngine(),
       _fallbackEngine = fallbackEngine ?? FallbackSpeechEngine(),
       _keyValueStore = keyValueStore ?? ResilientSecureStorage(),
       _firestoreOverride = firestore,
       _authOverride = firebaseAuth,
       _snapshot = DictationSnapshot(
         status: DictationStatus.idle,
         locale: initialLocale,
         isFallbackMode: speechEngine?.isFallbackEngine ?? false,
       );

  /// Current immutable dictation state snapshot.
  DictationSnapshot get snapshot => _snapshot;

  /// Active speech recognition locale (`en-US` or `ne-NP`).
  DictationLocale get activeLocale => _snapshot.locale;

  /// In-memory log of voice inquiries recorded in this session (including offline fallback).
  List<VoiceInquiryRecord> get recordedVoiceInquiries =>
      List<VoiceInquiryRecord>.unmodifiable(_recordedVoiceInquiries);

  WakilSpeechEngine get _effectiveEngine =>
      _usingFallback ? _fallbackEngine : _primaryEngine;

  FirebaseFirestore? get _liveFirestore {
    if (_firestoreOverride != null) {
      return _firestoreOverride;
    }
    return FirebaseBootstrap.firestoreOrNull();
  }

  FirebaseAuth? get _liveAuth {
    if (_authOverride != null) {
      return _authOverride;
    }
    if (!FirebaseBootstrap.isLive) {
      return null;
    }
    try {
      return FirebaseAuth.instance;
    } catch (_) {
      return null;
    }
  }

  /// Loads persisted dictation language (`EN` / `NP`) from secure storage and
  /// optionally Cloud Firestore `/users/{uid}/settings/default`.
  Future<DictationLocale> loadPreferredLocale({String? userIdentifier}) async {
    final stored = await _keyValueStore.read(_localeStorageKey);
    var resolved = DictationLocale.fromCode(stored);

    final firestore = _liveFirestore;
    final uid = _resolveFirestoreUid();
    if (firestore != null && uid != null) {
      try {
        final doc = await firestore
            .collection('users')
            .doc(uid)
            .collection('settings')
            .doc('default')
            .get()
            .timeout(const Duration(seconds: 3));
        final data = doc.data();
        if (data != null && data['preferredLanguage'] is String) {
          resolved = DictationLocale.fromCode(
            data['preferredLanguage'] as String,
          );
          await _keyValueStore.write(_localeStorageKey, resolved.firestoreCode);
        }
      } catch (error) {
        debugPrint(
          'Wakil DictationService loadPreferredLocale warning: $error',
        );
      }
    }

    _updateSnapshot(_snapshot.copyWith(locale: resolved));
    return resolved;
  }

  /// Updates the active dictation locale (`en-US` / `ne-NP`) and persists
  /// `preferredLanguage` (`EN` / `NP`) to local storage and Firestore `SystemConfig`.
  Future<void> setLocale(
    DictationLocale locale, {
    String? userIdentifier,
  }) async {
    _updateSnapshot(_snapshot.copyWith(locale: locale));
    await _keyValueStore.write(_localeStorageKey, locale.firestoreCode);

    final firestore = _liveFirestore;
    final uid = _resolveFirestoreUid();
    if (firestore == null || uid == null) {
      return;
    }

    try {
      final settingsRef = firestore
          .collection('users')
          .doc(uid)
          .collection('settings')
          .doc('default');
      final existing = await settingsRef.get();
      if (existing.exists) {
        await settingsRef.update(<String, dynamic>{
          'preferredLanguage': locale.firestoreCode,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        await settingsRef.set(<String, dynamic>{
          'userId': uid,
          'systemPrompt': _defaultSystemPrompt,
          'foundationModel': 'Gemini 2.5 Flash',
          'temperature': 0.2,
          'maxOutputTokens': 2048,
          'preferredLanguage': locale.firestoreCode,
          'disclaimerAccepted': true,
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    } catch (error) {
      debugPrint('Wakil DictationService setLocale Firestore warning: $error');
    }
  }

  /// Toggles between English (`en-US`) and Nepali (`ne-NP`).
  Future<DictationLocale> toggleLocale({String? userIdentifier}) async {
    final next = _snapshot.locale == DictationLocale.enUS
        ? DictationLocale.neNP
        : DictationLocale.enUS;
    await setLocale(next, userIdentifier: userIdentifier);
    return next;
  }

  /// Starts speech-to-text dictation and invokes [onTranscriptApplied] with
  /// merged prompt text ready for the prompt `TextField`.
  Future<void> startDictation({
    required String existingDraft,
    required void Function(String mergedText, bool isFinal) onTranscriptApplied,
  }) async {
    if (_snapshot.isActive) {
      return;
    }

    _draftPrefix = existingDraft.trim();
    _updateSnapshot(
      _snapshot.copyWith(
        status: DictationStatus.initializing,
        liveTranscript: '',
        soundLevel: 0.15,
        clearErrorCode: true,
        statusMessage: _snapshot.locale == DictationLocale.neNP
            ? 'माइक्रोफोन तयार गर्दै...'
            : 'Initializing microphone...',
      ),
    );

    var ready = await _primaryEngine.initialize();
    if (!ready &&
        _primaryEngine is MethodChannelSpeechEngine &&
        _primaryEngine.isFallbackEngine) {
      _usingFallback = true;
      ready = await _fallbackEngine.initialize();
    }

    if (!ready) {
      final hasPermission = await _effectiveEngine.hasPermission();
      if (!hasPermission && !_usingFallback) {
        _updateSnapshot(
          _snapshot.copyWith(
            status: DictationStatus.error,
            soundLevel: 0.0,
            errorCode: 'permission-denied',
            statusMessage:
                'Microphone permission is required for voice dictation.',
          ),
        );
        return;
      }
      if (!_usingFallback) {
        _usingFallback = true;
      }
    }

    final engine = _effectiveEngine;
    final permitted = await engine.hasPermission();
    if (!permitted) {
      _updateSnapshot(
        _snapshot.copyWith(
          status: DictationStatus.error,
          soundLevel: 0.0,
          isFallbackMode: engine.isFallbackEngine,
          errorCode: 'permission-denied',
          statusMessage:
              'Microphone permission is required for voice dictation.',
        ),
      );
      return;
    }

    _updateSnapshot(
      _snapshot.copyWith(
        status: DictationStatus.listening,
        isFallbackMode: engine.isFallbackEngine,
        soundLevel: 0.35,
        clearErrorCode: true,
        statusMessage: _snapshot.locale == DictationLocale.neNP
            ? 'नेपालीमा बोल्नुहोस्...'
            : 'Listening (${_snapshot.locale.displayName})...',
      ),
    );

    await engine.startListening(
      locale: _snapshot.locale,
      onSoundLevel: (level) {
        if (_disposed || !_snapshot.isActive) {
          return;
        }
        _updateSnapshot(_snapshot.copyWith(soundLevel: level));
      },
      onResult: (event) {
        if (_disposed) {
          return;
        }
        final cleanSegment = normalizeTranscript(event.transcript);
        if (cleanSegment.isEmpty) {
          return;
        }
        final merged = mergeDraftAndTranscript(_draftPrefix, cleanSegment);
        onTranscriptApplied(merged, event.isFinal);

        _updateSnapshot(
          _snapshot.copyWith(
            status: event.isFinal
                ? DictationStatus.completed
                : DictationStatus.listening,
            liveTranscript: cleanSegment,
            soundLevel: event.isFinal ? 0.0 : _snapshot.soundLevel,
            clearErrorCode: true,
            statusMessage: event.isFinal
                ? (_snapshot.locale == DictationLocale.neNP
                      ? 'आवाज पाठमा रूपान्तरण भयो।'
                      : 'Voice transcribed to prompt.')
                : (_snapshot.locale == DictationLocale.neNP
                      ? 'नेपालीमा सुन्दै...'
                      : 'Listening (${_snapshot.locale.displayName})...'),
          ),
        );
      },
      onError: (code, message) {
        if (_disposed) {
          return;
        }
        _updateSnapshot(
          _snapshot.copyWith(
            status: DictationStatus.error,
            soundLevel: 0.0,
            errorCode: code,
            statusMessage: message,
          ),
        );
      },
    );
  }

  /// Stops active listening and finalizes the dictated transcript.
  Future<void> stopDictation() async {
    if (!_snapshot.isActive) {
      return;
    }
    _updateSnapshot(
      _snapshot.copyWith(status: DictationStatus.processing, soundLevel: 0.0),
    );
    await _effectiveEngine.stopListening();
    if (!_disposed && _snapshot.status == DictationStatus.processing) {
      _updateSnapshot(
        _snapshot.copyWith(
          status: _snapshot.liveTranscript.isNotEmpty
              ? DictationStatus.completed
              : DictationStatus.idle,
          soundLevel: 0.0,
          statusMessage: _snapshot.liveTranscript.isNotEmpty
              ? 'Voice transcribed to prompt.'
              : null,
          clearStatusMessage: _snapshot.liveTranscript.isEmpty,
        ),
      );
    }
  }

  /// Cancels active listening and discards uncommitted speech state.
  Future<void> cancelDictation() async {
    await _effectiveEngine.cancelListening();
    if (_disposed) {
      return;
    }
    _updateSnapshot(
      _snapshot.copyWith(
        status: DictationStatus.idle,
        liveTranscript: '',
        soundLevel: 0.0,
        clearStatusMessage: true,
        clearErrorCode: true,
      ),
    );
  }

  /// Resets completed/error banner back to idle.
  void resetToIdle() {
    _updateSnapshot(
      _snapshot.copyWith(
        status: DictationStatus.idle,
        soundLevel: 0.0,
        clearStatusMessage: true,
        clearErrorCode: true,
      ),
    );
  }

  /// Persists a voice-originated legal inquiry into `/users/{userId}/chats/{chatId}`
  /// (`ChatSession`) and `/users/{userId}/chats/{chatId}/messages/{messageId}`
  /// (`ChatMessage` with `sender: 'VOICE'`), falling back to in-memory storage
  /// when running offline or in Test Mode (`US-18` Database layer).
  Future<VoiceInquiryRecord> recordVoiceInquiry({
    required String content,
    required String userIdentifier,
    String? chatId,
    bool isVoiceOrigin = true,
  }) async {
    final normalizedContent = normalizeTranscript(content);
    final sender = isVoiceOrigin ? 'VOICE' : 'USER';
    final now = DateTime.now().toUtc();
    final safeChatId = _sanitizeFirestoreId(
      chatId ?? 'voice_${now.millisecondsSinceEpoch}',
    );
    final safeMessageId = _sanitizeFirestoreId(
      'msg_${now.microsecondsSinceEpoch}',
    );

    final firestore = _liveFirestore;
    final firebaseUid = _resolveFirestoreUid();
    var persistedToFirestore = false;
    var resolvedUid =
        firebaseUid ??
        _sanitizeFirestoreId('local_${userIdentifier.toLowerCase()}');

    if (firestore != null && firebaseUid != null) {
      try {
        final chatRef = firestore
            .collection('users')
            .doc(firebaseUid)
            .collection('chats')
            .doc(safeChatId);
        final title = buildSessionTitle(normalizedContent);
        final trimmedLastMessage = normalizedContent.length > 5000
            ? normalizedContent.substring(0, 5000)
            : normalizedContent;

        final existingChat = await chatRef.get();
        if (existingChat.exists) {
          await chatRef.update(<String, dynamic>{
            'lastMessage': trimmedLastMessage,
            'language': _snapshot.locale.firestoreCode,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        } else {
          await chatRef.set(<String, dynamic>{
            'userId': firebaseUid,
            'title': title,
            'lastMessage': trimmedLastMessage,
            'pinned': false,
            'language': _snapshot.locale.firestoreCode,
            'createdAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }

        final boundedContent = normalizedContent.length > 10000
            ? normalizedContent.substring(0, 10000)
            : normalizedContent;
        await chatRef.collection('messages').doc(safeMessageId).set(
          <String, dynamic>{
            'userId': firebaseUid,
            'chatId': safeChatId,
            'sender': sender,
            'content': boundedContent,
            'citations': const <String>[],
            'hasCanvasDoc': false,
            'canvasDocId': '',
            'flagged': false,
            'createdAt': FieldValue.serverTimestamp(),
          },
        );
        persistedToFirestore = true;
        resolvedUid = firebaseUid;
      } catch (error) {
        debugPrint('Wakil DictationService recordVoiceInquiry warning: $error');
      }
    }

    final record = VoiceInquiryRecord(
      chatId: safeChatId,
      messageId: safeMessageId,
      userId: resolvedUid,
      content: normalizedContent,
      language: _snapshot.locale.firestoreCode,
      sender: sender,
      persistedToFirestore: persistedToFirestore,
      createdAt: now,
    );
    _recordedVoiceInquiries.add(record);
    return record;
  }

  /// Cleans collapsed whitespace and stray control characters from STT output.
  static final RegExp _wakilPhoneticEnRe = RegExp(
    r'\b(?:vakil|bakil|vakeel|bakeel|wakeel|wakell|waqil|vaquil|baqil|'
    r'wakhil|vakhil|bakhil|wekil|vekil|bekil|vakheel|bakheel|wakheel|wacil|vacil)\b',
    caseSensitive: false,
  );
  static final RegExp _wakilPhoneticNeRe = RegExp(r'(?:वाकिल|वाकील|बकिल|भकिल|बाकिल|भाकिल)');

  /// Cleans zero-width chars/spacing and fixes common STT mishearings of 'Wakil'
  /// without altering Nepali 'वकील' (general word for lawyer).
  static String normalizeTranscript(String raw) {
    return raw
        .replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '')
        .replaceAll(_wakilPhoneticEnRe, 'Wakil')
        .replaceAll(_wakilPhoneticNeRe, 'वकिल')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Appends [transcript] cleanly onto [existingDraft] without duplicating spacing.
  static String mergeDraftAndTranscript(
    String existingDraft,
    String transcript,
  ) {
    final cleanDraft = existingDraft.trim();
    final cleanTranscript = normalizeTranscript(transcript);
    if (cleanDraft.isEmpty) {
      return cleanTranscript;
    }
    if (cleanTranscript.isEmpty) {
      return cleanDraft;
    }
    return '$cleanDraft $cleanTranscript';
  }

  /// Derives a bounded `ChatSession.title` (1..200 chars) matching `firestore.rules`.
  static String buildSessionTitle(String content) {
    final clean = normalizeTranscript(content);
    if (clean.isEmpty) {
      return 'Voice Legal Inquiry';
    }
    if (clean.length <= 80) {
      return clean;
    }
    return '${clean.substring(0, 77)}...';
  }

  String? _resolveFirestoreUid() {
    final uid = _liveAuth?.currentUser?.uid;
    if (uid == null || uid.isEmpty) {
      return null;
    }
    return _sanitizeFirestoreId(uid);
  }

  static String _sanitizeFirestoreId(String raw) {
    final sanitized = raw.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    if (sanitized.isEmpty) {
      return 'wakil_id';
    }
    if (sanitized.length > 128) {
      return sanitized.substring(0, 128);
    }
    return sanitized;
  }

  void _updateSnapshot(DictationSnapshot next) {
    _snapshot = next;
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    unawaited(_primaryEngine.dispose());
    unawaited(_fallbackEngine.dispose());
    super.dispose();
  }
}
