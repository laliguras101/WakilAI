import 'package:flutter/foundation.dart';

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
