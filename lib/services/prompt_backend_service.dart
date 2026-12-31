import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/prompt_models.dart';
import 'backend_auth_headers.dart';
import 'backend_discovery.dart';
import 'wakil_http_client.dart';
import 'prompt_database_service.dart';

/// Injectable transport hook for dispatching legal queries to FastAPI
/// `/api/v1/chat` (or a mock transport in tests).
typedef PromptRagTransport = Future<PromptRagReply> Function(
  String query,
  String language,
  PromptInputModality modality,
  List<PromptMessageRecord> history,
);

/// Optional SSE streaming transport hook yielding incremental token/meta/done
/// updates (`US-24`).
typedef PromptRagStreamTransport = Stream<PromptStreamEvent> Function(
  String query,
  String language,
  PromptInputModality modality,
  List<PromptMessageRecord> history,
);

/// Incremental event emitted by `/api/v1/chat/stream` (`US-24`).
@immutable
class PromptStreamEvent {
  final String? tokenDelta;
  final String? thinkingDelta;
  final String? thinkingKind; // 'thought' | 'step'
  final List<String>? citations;
  final List<StatuteCitationDetail>? citationDetails;
  final List<NkpPrecedentItem>? nkpPrecedents;
  final bool? usedRag;
  final bool? usedNkp;
  final List<String>? toolSteps;
  final String? language;
  final PromptRagReply? finalReply;

  const PromptStreamEvent({
    this.tokenDelta,
    this.thinkingDelta,
    this.thinkingKind,
    this.citations,
    this.citationDetails,
    this.nkpPrecedents,
    this.usedRag,
    this.usedNkp,
    this.toolSteps,
    this.language,
    this.finalReply,
  });
}

/// Coordinates prompt bar state, multilingual script detection, microphone
/// dictation, live voice sessions, FastAPI RAG dispatch, and
/// [PromptDatabaseService] persistence (`US-17`).
class PromptBackendService extends ChangeNotifier {
  /// Default total timeout when calling the local FastAPI RAG backend.
  /// Grounded answers wait on retrieval plus the LLM (often 10–60 s).
  static const Duration defaultRequestTimeout = Duration(seconds: 120);

  /// Default timeout for establishing the connection to the backend (reject offline servers fast).
  static const Duration defaultConnectTimeout = Duration(seconds: 3);

  final PromptDatabaseService _databaseService;
  final PromptRagTransport? _customTransport;
  final PromptRagStreamTransport? _customStreamTransport;
  final String _userId;
  final String? _explicitBaseUrl;

  /// Timeout applied to the response of FastAPI `/api/v1/chat` requests.
  final Duration requestTimeout;

  /// Timeout applied to opening the HTTP connection to the backend.
  final Duration connectTimeout;

  static const List<String> _englishDictationSamples = <String>[
    'Explain residential tenant security deposit rights in Nepal',
    'Muluki Dewani Samhita guidelines on ancestral inheritance',
    'Procedure to register a private company in Kathmandu',
  ];

  static const List<String> _nepaliDictationSamples = <String>[
    'नेपालमा आवासीय घरबहाल सम्झौता र धरौटी फिर्ता कानून के छ?',
    'मुलुकी देवानी संहिता अनुसार अंशबन्डा र पैतृक सम्पत्तिको हक के हुन्छ?',
    'काठमाडौंमा प्राइभेट कम्पनी दर्ता गर्ने कानुनी प्रक्रिया के हो?',
  ];

  int _idCounter = 0;
  bool _disposed = false;

  String _chatId;
  final List<PromptMessageRecord> _messages = <PromptMessageRecord>[];
  List<String> _promptHistory = <String>[];

  String _draft = '';
  DetectedInputScript _detectedScript = DetectedInputScript.english;
  PromptInputModality _modality = PromptInputModality.text;
  String _preferredLanguage;
  bool _isDictating = false;
  bool _isLiveVoiceActive = false;
  bool _isSending = false;
  String? _voicePromptMessage;
  String? _lastError;
  PromptRagReply? _lastReply;

  /// Creates a [PromptBackendService].
  PromptBackendService({
    PromptDatabaseService? databaseService,
    PromptRagTransport? transport,
    PromptRagStreamTransport? streamTransport,
    String userId = 'local_citizen_user',
    String? baseUrl,
    this.requestTimeout = defaultRequestTimeout,
    this.connectTimeout = defaultConnectTimeout,
    String? initialChatId,
    String initialLanguage = 'EN',
  })  : _userId = userId.trim().isEmpty ? 'local_citizen_user' : userId.trim(),
       _databaseService =
           databaseService ??
            PromptDatabaseService(
             defaultUserId: userId.trim().isEmpty
                 ? 'local_citizen_user'
                 : userId.trim(),
            ),
        _customTransport = transport,
        _customStreamTransport = streamTransport,
        _explicitBaseUrl = baseUrl?.trim().isNotEmpty == true
            ? baseUrl!.trim().replaceAll(RegExp(r'/+$'), '')
            : null,
        _chatId = (initialChatId != null && initialChatId.trim().isNotEmpty)
            ? initialChatId.trim()
            : 'chat_${DateTime.now().microsecondsSinceEpoch}',
        _preferredLanguage = normalizeLanguageCode(initialLanguage);

  /// Normalizes language codes and aliases (`'EN'`, `'ENGLISH'`, `'NP'`,
  /// `'NE'`, `'NEPALI'`, `'ने'`, `'नेपाली'`) into `'EN'` or `'NP'`.
  static String normalizeLanguageCode(String? language) {
    final normalized = (language ?? '').trim().toUpperCase();
    if (normalized == 'NP' ||
        normalized == 'NE' ||
        normalized == 'NEPALI' ||
        normalized == 'ने' ||
        normalized == 'नेपाली') {
      return 'NP';
    }
    return 'EN';
  }

  static String _listeningPromptFor(String language) => language == 'NP'
      ? 'नेपाली वा अंग्रेजीमा कानुनी प्रश्न बोल्नुहोस्...'
      : 'Listening for your legal question...';

  static String _liveVoicePromptFor(String language) => language == 'NP'
      ? 'प्रत्यक्ष आवाज परामर्श सक्रिय छ। नेपाली वा अंग्रेजीमा बोल्नुहोस्।'
      : 'Live Voice active. Speak in English, Nepali, or Nepglish.';

  /// Resolves the FastAPI base URL. Uses the `WAKIL_API_BASE_URL` dart-define
  /// when provided, then the URL discovered by [BackendDiscovery] (persisted
  /// across launches), and finally the platform fallback (`10.0.2.2:8000` on
  /// Android emulators, `127.0.0.1:8000` elsewhere).
  static String defaultBackendBaseUrl() => BackendDiscovery.bestImmediateUrl();

  /// Effective backend base URL: explicit constructor override, otherwise the
  /// URL discovered at runtime (falls back to the platform default).
  String get _baseUrl => _explicitBaseUrl ?? defaultBackendBaseUrl();

  /// Active user identifier owning sessions and drafts.
  String get userId => _userId;

  /// Active chat thread identifier.
  String get chatId => _chatId;

  /// Unmodifiable ordered list of turns in the active conversation.
  List<PromptMessageRecord> get messages =>
      List<PromptMessageRecord>.unmodifiable(_messages);

  /// Current prompt bar text draft.
  String get draft => _draft;

  /// Live script detected from [draft].
  DetectedInputScript get detectedScript => _detectedScript;

  /// Active input modality (`text`, `voiceDictation`, or `liveVoice`).
  PromptInputModality get modality => _modality;

  /// Active UI/query language preference (`'EN'` or `'NP'`).
  String get preferredLanguage => _preferredLanguage;

  /// Localized dictation or live-voice status prompt when voice mode is active.
  String? get voicePromptMessage => _voicePromptMessage;

  /// Quick dictation sample prompts aligned with [preferredLanguage].
  List<String> get dictationSamples => _preferredLanguage == 'NP'
      ? List<String>.unmodifiable(_nepaliDictationSamples)
      : List<String>.unmodifiable(_englishDictationSamples);

  /// Updates [preferredLanguage] (`'EN'` or `'NP'`) and notifies listeners only
  /// when the normalized preference actually changes and [notify] is `true`.
  void setPreferredLanguage(String language, {bool notify = true}) {
    final normalized = normalizeLanguageCode(language);
    if (normalized == _preferredLanguage) {
      return;
    }
    _preferredLanguage = normalized;
    if (_isDictating) {
      _voicePromptMessage = _listeningPromptFor(normalized);
    } else if (_isLiveVoiceActive) {
      _voicePromptMessage = _liveVoicePromptFor(normalized);
    }
    if (notify) {
      _notifySafe();
    }
  }

  /// Whether microphone dictation mode is currently active.
  bool get isDictating => _isDictating;

  /// Whether the Live Voice conversational modal/mode is currently active.
  bool get isLiveVoiceActive => _isLiveVoiceActive;

  /// Whether a legal query submission is currently in flight.
  bool get isSending => _isSending;

  /// Last validation or unexpected error message, or `null` when healthy.
  String? get lastError => _lastError;

  /// Most recent [PromptRagReply] returned by the legal backend, or `null`.
  PromptRagReply? get lastReply => _lastReply;

  /// Recent submitted prompts restored from [PromptDatabaseService].
  List<String> get promptHistory => List<String>.unmodifiable(_promptHistory);

  /// Whether the active conversation already has at least one turn.
  bool get hasMessages => _messages.isNotEmpty;

  /// Underlying database persistence service.
  PromptDatabaseService get databaseService => _databaseService;

  String _nextId(String prefix) {
    _idCounter += 1;
    return '${prefix}_${DateTime.now().microsecondsSinceEpoch}_$_idCounter';
  }

  void _notifySafe() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Builds the exact JSON payload expected by FastAPI `POST /api/v1/chat`.
  static Map<String, dynamic> buildChatRequestPayload({
    required String query,
    String language = 'auto',
    PromptInputModality modality = PromptInputModality.text,
    List<PromptMessageRecord> history = const <PromptMessageRecord>[],
    int topK = 6,
    bool useRag = true,
  }) {
    return <String, dynamic>{
      'query': query,
      'history': history
          .map(
            (msg) => <String, String>{
              'role': msg.sender == 'ASSISTANT' ? 'assistant' : 'user',
              'content': msg.content,
            },
          )
          .toList(),
      'language': language,
      'top_k': topK,
      'use_rag': useRag,
      'input_modality': modality.wireValue,
    };
  }

  /// Restores any previously saved prompt draft and prompt history from
  /// [PromptDatabaseService].
  Future<void> restoreDraft() async {
    final savedDraft = await _databaseService.loadDraft(userId: _userId);
    final savedHistory = await _databaseService.loadPromptHistory(
      userId: _userId,
    );
    _promptHistory = savedHistory;
    if (savedDraft != null && savedDraft.isNotEmpty) {
      _draft = savedDraft;
      _detectedScript = PromptScriptDetector.detect(savedDraft);
    }
    _notifySafe();
  }

  /// Updates the active [draft], recalculates [detectedScript], notifies
  /// listeners immediately, and persists to [PromptDatabaseService].
  Future<void> updateDraft(String text) async {
    if (_draft == text &&
        _detectedScript == PromptScriptDetector.detect(text)) {
      return;
    }
    _draft = text;
    _detectedScript = PromptScriptDetector.detect(text);
    _lastError = null;
    if (!_isDictating && !_isLiveVoiceActive && text.trim().isEmpty) {
      _modality = PromptInputModality.text;
    }
    _notifySafe();
    await _databaseService.saveDraft(text, userId: _userId);
  }

  /// Populates the prompt draft from a suggested topic starter chip.
  Future<void> populateFromStarter(String prompt) async {
    _draft = prompt;
    _detectedScript = PromptScriptDetector.detect(prompt);
    _modality = PromptInputModality.text;
    _isDictating = false;
    _isLiveVoiceActive = false;
    _lastError = null;
    _notifySafe();
    await _databaseService.saveDraft(prompt, userId: _userId);
  }

  /// Toggles single-modality voice dictation state (`US-17`).
  void toggleMicDictation() {
    _isDictating = !_isDictating;
    _lastError = null;
    if (_isDictating) {
      _isLiveVoiceActive = false;
      _modality = PromptInputModality.voiceDictation;
      _voicePromptMessage = _listeningPromptFor(_preferredLanguage);
    } else {
      _voicePromptMessage = null;
      if (_draft.trim().isEmpty) {
        _modality = PromptInputModality.text;
      }
    }
    _notifySafe();
  }

  /// Activates voice dictation with a localized listening prompt and
  /// optionally appends a deterministic dictation sample into [draft].
  Future<String> startDictation({
    String? transcript,
    int sampleIndex = 0,
    bool populateDraft = false,
    String? preferredLanguage,
  }) async {
    final resolvedLang = preferredLanguage != null
        ? normalizeLanguageCode(preferredLanguage)
        : _preferredLanguage;
    final samples = resolvedLang == 'NP'
        ? _nepaliDictationSamples
        : _englishDictationSamples;
    final cleanTranscript = (transcript != null && transcript.trim().isNotEmpty)
            ? transcript.trim()
            : samples[sampleIndex.abs() % samples.length];

    _isDictating = true;
    _isLiveVoiceActive = false;
    _modality = PromptInputModality.voiceDictation;
    _lastError = null;
    _voicePromptMessage = _listeningPromptFor(resolvedLang);
    _notifySafe();

    if (populateDraft) {
      await appendDictationTranscript(cleanTranscript);
    }
    return cleanTranscript;
  }

  /// Appends a speech-to-text [text] transcript into [draft] and sets modality
  /// to [PromptInputModality.voiceDictation].
  Future<void> appendDictationTranscript(String text) async {
    final clean = text.trim();
    if (clean.isEmpty) {
      return;
    }
    final nextDraft = _draft.trim().isEmpty
        ? clean
        : (_draft.endsWith(' ') || _draft.endsWith('\n'))
            ? '$_draft$clean'
            : '$_draft $clean';
    _draft = nextDraft;
    _detectedScript = PromptScriptDetector.detect(nextDraft);
    _modality = PromptInputModality.voiceDictation;
    _lastError = null;
    _notifySafe();
    await _databaseService.saveDraft(nextDraft, userId: _userId);
  }

  /// Activates Live Voice conversational mode (`US-17`).
  void startLiveVoice() {
    _isLiveVoiceActive = true;
    _isDictating = false;
    _modality = PromptInputModality.liveVoice;
    _lastError = null;
    _voicePromptMessage = _liveVoicePromptFor(_preferredLanguage);
    _notifySafe();
  }

  /// Deactivates Live Voice conversational mode and returns cleanly to text mode.
  void stopLiveVoice() {
    _isLiveVoiceActive = false;
    _voicePromptMessage = null;
    if (!_isDictating && _modality == PromptInputModality.liveVoice) {
      _modality = PromptInputModality.text;
    }
    _notifySafe();
  }

  /// Clears any transient error state.
  void clearError() {
    if (_lastError == null) {
      return;
    }
    if (_voicePromptMessage == _lastError) {
      _voicePromptMessage = null;
    }
    _lastError = null;
    _notifySafe();
  }

  /// Submits [overrideText] (or the current [draft]) to FastAPI `/api/v1/chat`
  /// and persists both turns + session state into [PromptDatabaseService].
  /// When the backend is unreachable, [lastError] is set, the draft is
  /// restored, and `null` is returned without adding a fabricated reply.
  Future<PromptMessageRecord?> submitPrompt([
    String? overrideText,
    String? preferredLanguage,
  ]) async {
    if (_isSending) {
      return null;
    }

    final resolvedPref = preferredLanguage != null
        ? normalizeLanguageCode(preferredLanguage)
        : _preferredLanguage;

    final rawText = (overrideText ?? _draft).trim();
    if (rawText.isEmpty) {
      _lastError = resolvedPref == 'NP'
          ? 'कृपया कानुनी प्रश्न लेख्नुहोस् वा माइक्रोफोन थिच्नुहोस्।'
          : 'Please enter a legal question before sending.';
      _notifySafe();
      return null;
    }

    final script = PromptScriptDetector.detect(rawText);
    final activeModality = _isLiveVoiceActive
        ? PromptInputModality.liveVoice
        : (_isDictating ? PromptInputModality.voiceDictation : _modality);
    final sender = activeModality == PromptInputModality.liveVoice
        ? 'VOICE'
        : 'USER';
    final language = resolvedPref == 'NP' ? 'NP' : script.apiLanguage;
    final priorHistory = List<PromptMessageRecord>.unmodifiable(_messages);

    final now = DateTime.now().toUtc();
    final userMessage = PromptMessageRecord(
      id: _nextId('msg'),
      userId: _userId,
      chatId: _chatId,
      sender: sender,
      content: rawText,
      modality: activeModality,
      detectedScript: script,
      createdAt: now,
    );

    final existingCreatedAt = _messages.isNotEmpty
        ? _messages.first.createdAt
        : now;
    final sessionTitle = _messages.isNotEmpty
        ? _deriveSessionTitle(_messages.first.content)
        : _deriveSessionTitle(rawText);

    _messages.add(userMessage);
    _draft = '';
    _detectedScript = DetectedInputScript.english;
    _isSending = true;
    _isDictating = false;
    _modality = _isLiveVoiceActive
        ? PromptInputModality.liveVoice
        : PromptInputModality.text;
    _lastError = null;
    _notifySafe();

    await _databaseService.clearDraft(userId: _userId);
    await _databaseService.addPromptToHistory(rawText, userId: _userId);
    _promptHistory = await _databaseService.loadPromptHistory(userId: _userId);

    final assistantId = _nextId('msg');
    final assistantTimestamp = DateTime.now().toUtc();
    PromptRagReply? reply;
    int streamingIndex = -1;

    Future<void> handleStream(PromptRagStreamTransport streamFn) async {
      final buffer = StringBuffer();
      final thinkingBuffer = StringBuffer();
      final toolSteps = <String>[];
      List<String> metaCitations = const <String>[];
      List<StatuteCitationDetail> metaCitationDetails =
          const <StatuteCitationDetail>[];
      List<NkpPrecedentItem> metaNkpPrecedents = const <NkpPrecedentItem>[];
      bool metaUsedRag = false;
      bool metaUsedNkp = false;
      String streamLanguage = language;

      void emitStreamingSnapshot() {
        final streamingRecord = PromptMessageRecord(
          id: assistantId,
          userId: _userId,
          chatId: _chatId,
          sender: 'ASSISTANT',
          content: buffer.toString(),
          modality: activeModality,
          detectedScript: PromptScriptDetector.detect(buffer.toString()),
          citations: metaCitations,
          citationDetails: metaCitationDetails,
          thinking: thinkingBuffer.toString(),
          toolSteps: List<String>.from(toolSteps),
          usedRag: metaUsedRag,
          usedNkp: metaUsedNkp,
          nkpPrecedents: metaNkpPrecedents,
          isStreaming: true,
          createdAt: assistantTimestamp,
        );
        if (streamingIndex == -1) {
          streamingIndex = _messages.length;
          _messages.add(streamingRecord);
        } else {
          _messages[streamingIndex] = streamingRecord;
        }
        _notifySafe();
      }

      await for (final event in streamFn(
        rawText,
        language,
        activeModality,
        priorHistory,
      )) {
        var changed = false;
        if (event.citations != null) {
          metaCitations = event.citations!;
          changed = true;
        }
        if (event.citationDetails != null) {
          metaCitationDetails = event.citationDetails!;
          changed = true;
        }
        if (event.usedRag != null) {
          metaUsedRag = event.usedRag!;
          changed = true;
        }
        if (event.usedNkp != null) {
          metaUsedNkp = event.usedNkp!;
          changed = true;
        }
        if (event.nkpPrecedents != null) {
          metaNkpPrecedents = event.nkpPrecedents!;
          changed = true;
        }
        if (event.toolSteps != null) {
          for (final step in event.toolSteps!) {
            if (step.trim().isNotEmpty && !toolSteps.contains(step.trim())) {
              toolSteps.add(step.trim());
              changed = true;
            }
          }
        }
        if (event.language != null) {
          streamLanguage = event.language!;
        }
        if (event.thinkingDelta != null && event.thinkingDelta!.isNotEmpty) {
          if (event.thinkingKind == 'step') {
            final clean = event.thinkingDelta!.trim();
            if (clean.isNotEmpty && !toolSteps.contains(clean)) {
              toolSteps.add(clean);
            }
          } else {
            thinkingBuffer.write(event.thinkingDelta);
          }
          changed = true;
        }
        if (event.tokenDelta != null && event.tokenDelta!.isNotEmpty) {
          buffer.write(event.tokenDelta);
          changed = true;
        }
        if (changed) {
          emitStreamingSnapshot();
        }
        if (event.finalReply != null) {
          reply = event.finalReply;
        }
      }

      if (reply == null && buffer.isNotEmpty) {
        reply = PromptRagReply(
          answer: buffer.toString(),
          language: streamLanguage,
          citations: metaCitations,
          citationDetails: metaCitationDetails,
          provider: 'fastapi-rag-stream',
          usedRag: metaUsedRag && metaCitations.isNotEmpty,
          usedNkp: metaUsedNkp && metaNkpPrecedents.isNotEmpty,
          nkpPrecedents: metaNkpPrecedents,
          thinking: thinkingBuffer.toString().trim(),
          toolSteps: toolSteps,
        );
      }
    }

    try {
      if (_customStreamTransport != null) {
        await handleStream(_customStreamTransport);
      } else if (_customTransport != null) {
        reply = await _customTransport(
          rawText,
          language,
          activeModality,
          priorHistory,
        );
      } else {
        try {
          await handleStream(_defaultSseStreamTransport);
        } catch (_) {
          reply = null;
        }
        reply ??= await _defaultHttpTransport(
          rawText,
          language,
          activeModality,
          priorHistory,
        );
      }
    } catch (error) {
      debugPrint('Wakil PromptBackendService backend request failed: $error');
      reply = null;
    }

    if (reply == null) {
      // Never fabricate a legal answer: roll back the optimistic turn,
      // restore the user's draft, and surface a real connection error.
      _messages.removeWhere(
        (message) => message.id == userMessage.id || message.id == assistantId,
      );
      _draft = rawText;
      _detectedScript = script;
      _isSending = false;
      _lastError = language == 'NP'
          ? 'वाकिल कानुनी सेवासँग सम्पर्क हुन सकेन। इन्टरनेट जडान जाँच गरी पुनः प्रयास गर्नुहोस्।'
          : 'Unable to reach the Wakil legal backend. Check your connection and try again.';
      _notifySafe();
      return null;
    }

    final resolvedReply = reply!;
    final hasCanvasTag =
        resolvedReply.answer.toLowerCase().contains('<canvas-doc') ||
        resolvedReply.answer.toLowerCase().contains('</canvas-doc');
    final inlineTakeaways = hasCanvasTag
        ? const <StatutoryTakeaway>[]
        : StatutoryTakeawayParser.parse(
            resolvedReply.answer,
            citations: resolvedReply.citations,
          );
    final resolvedTakeaways = hasCanvasTag
        ? const <StatutoryTakeaway>[]
        : (resolvedReply.takeaways.isNotEmpty
              ? resolvedReply.takeaways
              : inlineTakeaways);
    var resolvedAnswer = resolvedReply.answer;
    if (!hasCanvasTag &&
        resolvedTakeaways.isNotEmpty &&
        inlineTakeaways.isEmpty) {
      final split = StatutoryTakeawayParser.splitContent(
        resolvedReply.answer,
        citations: resolvedReply.citations,
      );
      resolvedAnswer = StatutoryTakeawayParser.formatWithTakeaways(
        split.leadSummary,
        resolvedTakeaways,
        disclaimerNote: split.disclaimerNote,
      );
    }
    final effectiveReply =
        (resolvedAnswer == resolvedReply.answer &&
            listEquals(resolvedTakeaways, resolvedReply.takeaways))
        ? resolvedReply
        : resolvedReply.copyWith(
            answer: resolvedAnswer,
            takeaways: resolvedTakeaways,
          );
    final assistantMessage = PromptMessageRecord(
      id: assistantId,
      userId: _userId,
      chatId: _chatId,
      sender: 'ASSISTANT',
      content: effectiveReply.answer,
      modality: activeModality,
      detectedScript: PromptScriptDetector.detect(effectiveReply.answer),
      citations: effectiveReply.citations,
      takeaways: effectiveReply.takeaways,
      citationDetails: effectiveReply.citationDetails,
      thinking: effectiveReply.thinking,
      toolSteps: effectiveReply.toolSteps,
      usedRag: effectiveReply.usedRag,
      usedNkp: effectiveReply.usedNkp,
      nkpPrecedents: effectiveReply.nkpPrecedents,
      hasCanvasDoc: false,
      canvasDocId: '',
      flagged: false,
      isStreaming: false,
      createdAt: assistantTimestamp,
    );

    if (streamingIndex >= 0 && streamingIndex < _messages.length) {
      _messages[streamingIndex] = assistantMessage;
    } else {
      _messages.add(assistantMessage);
    }
    _lastReply = effectiveReply;
    _isSending = false;
    _notifySafe();

    await _databaseService.insertMessage(userMessage);
    await _databaseService.insertMessage(assistantMessage);
    await _databaseService.upsertSession(
      PromptChatSessionRecord(
        id: _chatId,
        userId: _userId,
        title: sessionTitle,
        lastMessage: effectiveReply.answer,
        pinned: false,
        language: effectiveReply.language,
        createdAt: existingCreatedAt,
        updatedAt: assistantTimestamp,
      ),
    );

    return assistantMessage;
  }

  /// Updates user feedback (`'up'`, `'down'`, or `null` to clear) on
  /// [messageId] and persists it via [PromptDatabaseService] (`US-26`).
  Future<void> setMessageFeedback(String messageId, String? feedback) async {
    final normalized = (feedback == 'up' || feedback == 'down')
        ? feedback
        : null;
    final flagged = normalized == 'down';
    for (var i = 0; i < _messages.length; i++) {
      if (_messages[i].id == messageId) {
        _messages[i] = _messages[i].copyWith(
          flagged: flagged,
          feedback: normalized,
          clearFeedback: normalized == null,
        );
        _notifySafe();
        break;
      }
    }
    await _databaseService.updateMessageFeedback(
      _chatId,
      messageId,
      normalized,
      userId: _userId,
    );
  }

  /// Submits a spoken [transcript] directly as a `live_voice` (`VOICE`) turn.
  Future<PromptMessageRecord?> submitLiveVoicePrompt(
    String transcript, {
    String? preferredLanguage,
  }) async {
    _isLiveVoiceActive = true;
    _isDictating = false;
    _modality = PromptInputModality.liveVoice;
    return submitPrompt(transcript, preferredLanguage);
  }

  /// Submits a voice [transcript] as a voice-modality legal inquiry with
  /// localized Nepali/English empty-input errors and status messages.
  Future<PromptMessageRecord?> submitVoiceTranscript(
    String transcript, {
    PromptInputModality modality = PromptInputModality.liveVoice,
    String? preferredLanguage,
  }) async {
    final resolvedLang = preferredLanguage != null
        ? normalizeLanguageCode(preferredLanguage)
        : _preferredLanguage;
    final clean = transcript.trim();
    if (clean.isEmpty) {
      _lastError = resolvedLang == 'NP'
          ? 'आवाज पहिचान भएन। कृपया पुनः बोल्नुहोस् वा कानुनी प्रश्न लेख्नुहोस्।'
          : 'No spoken legal question detected. Please speak again or type your query.';
      _voicePromptMessage = _lastError;
      _notifySafe();
      return null;
    }

    if (modality == PromptInputModality.liveVoice) {
      _isLiveVoiceActive = true;
      _isDictating = false;
      _modality = PromptInputModality.liveVoice;
    } else {
      _isDictating = false;
      _isLiveVoiceActive = false;
      _modality = PromptInputModality.voiceDictation;
    }
    _voicePromptMessage = resolvedLang == 'NP'
        ? 'आवाज प्रश्न पठाइँदैछ...'
        : 'Submitting spoken legal query...';

    final reply = await submitPrompt(clean, resolvedLang);
    if (reply != null) {
      _voicePromptMessage = resolvedLang == 'NP'
          ? 'नेपाली कानुनी उत्तर तयार भयो।'
          : 'Voice legal response ready.';
      _notifySafe();
    } else if (_lastError != null) {
      _voicePromptMessage = _lastError;
      _notifySafe();
    }
    return reply;
  }

  /// Starts a clean conversation thread and clears any unsent draft.
  Future<void> startNewConversation() async {
    _chatId = _nextId('chat');
    _messages.clear();
    _draft = '';
    _detectedScript = DetectedInputScript.english;
    _modality = PromptInputModality.text;
    _isDictating = false;
    _isLiveVoiceActive = false;
    _isSending = false;
    _voicePromptMessage = null;
    _lastError = null;
    _lastReply = null;
    _notifySafe();
    await _databaseService.clearDraft(userId: _userId);
  }

  /// Loads persisted messages for [sessionId] from [PromptDatabaseService].
  Future<void> loadSession(String sessionId) async {
    final loaded = await _databaseService.getMessages(
      sessionId,
      userId: _userId,
    );
    _chatId = sessionId;
    _messages
      ..clear()
      ..addAll(loaded);
    _lastError = null;
    _notifySafe();
  }

  /// Returns all persisted chat sessions for the active user.
  Future<List<PromptChatSessionRecord>> loadSessions() {
    return _databaseService.getSessions(userId: _userId);
  }

  Future<PromptRagReply> _defaultHttpTransport(
    String query,
    String language,
    PromptInputModality modality,
    List<PromptMessageRecord> history,
  ) async {
    if (_explicitBaseUrl == null &&
        (BackendDiscovery.active == null ||
            BackendDiscovery.isCoolingDown(BackendDiscovery.active!))) {
      await BackendDiscovery.discover(
        timeout: BackendDiscovery.defaultRemoteTimeout,
        scanLocalNetwork: false,
      );
    }
    var currentBase = _baseUrl;
    final tried = <String>{};
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      tried.add(currentBase);
      try {
        return await _postChatJson(
          baseUrl: currentBase,
          query: query,
          language: language,
          modality: modality,
          history: history,
        );
      } catch (err) {
        lastError = err;
        if (_explicitBaseUrl != null || !BackendDiscovery.isFailoverWorthyError(err)) {
          rethrow;
        }
        final nextBase = await BackendDiscovery.failoverFrom(
          currentBase,
          exclude: tried,
          cause: err,
        );
        if (nextBase == null || tried.contains(nextBase)) {
          rethrow;
        }
        debugPrint(
          'Wakil PromptBackendService failing over $currentBase -> $nextBase ($err)',
        );
        currentBase = nextBase;
      }
    }
    if (lastError != null) {
      throw lastError;
    }
    throw const SocketException('No healthy Wakil backend available.');
  }

  Future<PromptRagReply> _postChatJson({
    required String baseUrl,
    required String query,
    required String language,
    required PromptInputModality modality,
    required List<PromptMessageRecord> history,
  }) async {
    final client = WakilHttpClient.instance(connectionTimeout: connectTimeout);
    try {
      final uri = Uri.parse('$baseUrl/api/v1/chat');
      final request = await client.postUrl(uri).timeout(connectTimeout);
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      await BackendAuthHeaders.applyTo(request.headers);
      final payload = buildChatRequestPayload(
        query: query,
        language: language,
        modality: modality,
        history: history,
      );
      request.add(utf8.encode(jsonEncode(payload)));

      // Fail fast waiting for response headers/first handshake (e.g. stale
      // adb-reversed 127.0.0.1:8000) so BackendDiscovery.refresh() kicks in
      // within seconds instead of stalling for 2 minutes.
      final headerTimeout = connectTimeout.inSeconds >= 12
          ? connectTimeout
          : const Duration(seconds: 12);
      final response = await request.close().timeout(headerTimeout);
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(requestTimeout);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'FastAPI /api/v1/chat returned HTTP ${response.statusCode}',
          uri: uri,
        );
      }

      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid JSON object from /api/v1/chat');
      }
      final reply = PromptRagReply.fromChatResponseJson(decoded);
      if (reply.answer.trim().isEmpty) {
        throw const FormatException('Empty answer received from /api/v1/chat');
      }
      return reply;
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  /// Streams SSE events from FastAPI `POST /api/v1/chat/stream`. Shared by
  /// [PromptBackendService] and [ChatHistoryService] so both paths emit
  /// real-time `meta`, `thinking`, `nkp`, `token`, and `done` events.
  static Stream<PromptStreamEvent> streamSseChat({
    required String baseUrl,
    required Map<String, dynamic> payload,
    Duration connectTimeout = defaultConnectTimeout,
    Duration requestTimeout = defaultRequestTimeout,
    void Function(List<Map<String, dynamic>> events)? onMemoryEvents,
    void Function(Map<String, dynamic> doc)? onCanvasDoc,
  }) async* {
    final normalizedBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final client = WakilHttpClient.instance(connectionTimeout: connectTimeout);
    try {
      final uri = Uri.parse('$normalizedBase/api/v1/chat/stream');
      final request = await client.postUrl(uri).timeout(connectTimeout);
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      request.bufferOutput = false;
      await BackendAuthHeaders.applyTo(request.headers);
      request.add(utf8.encode(jsonEncode(payload)));

      // Fail fast waiting for response headers/first handshake (e.g. stale
      // adb-reversed 127.0.0.1:8000) so BackendDiscovery.refresh() kicks in
      // within seconds instead of stalling for 2 minutes.
      final headerTimeout = connectTimeout.inSeconds >= 12
          ? connectTimeout
          : const Duration(seconds: 12);
      final response = await request.close().timeout(headerTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'FastAPI /api/v1/chat/stream returned HTTP ${response.statusCode}',
          uri: uri,
        );
      }

      String currentEvent = 'message';
      final dataLines = <String>[];

      await for (final line in response
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .timeout(requestTimeout)) {
        if (line.isEmpty) {
          if (dataLines.isNotEmpty) {
            final rawData = dataLines.join('\n');
            dataLines.clear();
            final decoded = jsonDecode(rawData);
            if (decoded is Map<String, dynamic>) {
              if (currentEvent == 'meta') {
                final rawCitations = decoded['citations'];
                final citations = <String>[];
                if (rawCitations is List) {
                  for (final item in rawCitations) {
                    if (item is Map) {
                      final label =
                          (item['citation_label'] ??
                              item['citationLabel'] ??
                              item['act_name'] ??
                              '')
                          .toString()
                          .trim();
                      if (label.isNotEmpty) {
                        citations.add(label);
                      }
                    } else if (item is String && item.trim().isNotEmpty) {
                      citations.add(item.trim());
                    }
                  }
                }
                yield PromptStreamEvent(
                  citations: citations,
                  citationDetails: parseStatuteCitationDetails(rawCitations),
                  nkpPrecedents: parseNkpPrecedents(decoded['nkp_precedents']),
                  usedRag: decoded['used_rag'] == true,
                  usedNkp: decoded['used_nkp'] == true,
                  toolSteps: decoded['tool_steps'] is List
                      ? (decoded['tool_steps'] as List)
                            .map((e) => e.toString())
                            .toList()
                      : null,
                  language: decoded['language'] as String?,
                );
              } else if (currentEvent == 'thinking') {
                final delta = decoded['delta'] as String? ?? '';
                if (delta.isNotEmpty) {
                  yield PromptStreamEvent(
                    thinkingDelta: delta,
                    thinkingKind: decoded['kind'] as String? ?? 'thought',
                  );
                }
              } else if (currentEvent == 'nkp') {
                final step = decoded['step'] as String?;
                yield PromptStreamEvent(
                  usedNkp: decoded['used_nkp'] == true,
                  nkpPrecedents: parseNkpPrecedents(decoded['nkp_precedents']),
                  thinkingDelta: (step != null && step.isNotEmpty)
                      ? step
                      : null,
                  thinkingKind: (step != null && step.isNotEmpty)
                      ? 'step'
                      : null,
                );
              } else if (currentEvent == 'canvas_doc') {
                onCanvasDoc?.call(Map<String, dynamic>.from(decoded));
                final title = (decoded['title'] ?? '').toString().trim();
                yield PromptStreamEvent(
                  thinkingDelta: title.isNotEmpty
                      ? 'Drafted Canvas document: $title'
                      : 'Drafted Canvas document',
                  thinkingKind: 'step',
                );
              } else if (currentEvent == 'token') {
                final delta = decoded['delta'] as String? ?? '';
                if (delta.isNotEmpty) {
                  yield PromptStreamEvent(tokenDelta: delta);
                }
              } else if (currentEvent == 'done') {
                final memEventsRaw = decoded['memory_events'];
                if (onMemoryEvents != null &&
                    memEventsRaw is List &&
                    memEventsRaw.isNotEmpty) {
                  final events = memEventsRaw
                      .whereType<Map>()
                      .map((e) => Map<String, dynamic>.from(e))
                      .toList(growable: false);
                  if (events.isNotEmpty) {
                    onMemoryEvents(events);
                  }
                }
                yield PromptStreamEvent(
                  finalReply: PromptRagReply.fromChatResponseJson(decoded),
                );
              } else if (currentEvent == 'error') {
                throw HttpException(
                  decoded['message'] as String? ?? 'Stream error',
                  uri: uri,
                );
              }
            }
          }
          currentEvent = 'message';
          continue;
        }
        if (line.startsWith('event:')) {
          currentEvent = line.substring(6).trim();
        } else if (line.startsWith('data:')) {
          dataLines.add(line.substring(5).trim());
        }
      }
    } finally {
      if (!WakilHttpClient.isShared(client)) {
        client.close(force: true);
      }
    }
  }

  Stream<PromptStreamEvent> _defaultSseStreamTransport(
    String query,
    String language,
    PromptInputModality modality,
    List<PromptMessageRecord> history,
  ) {
    return streamSseChat(
      baseUrl: _baseUrl,
      payload: buildChatRequestPayload(
        query: query,
        language: language,
        modality: modality,
        history: history,
      ),
      connectTimeout: connectTimeout,
      requestTimeout: requestTimeout,
    );
  }

  static String _deriveSessionTitle(String text) {
    final compact = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (compact.length <= 48) {
      return compact;
    }
    return '${compact.substring(0, 45).trimRight()}...';
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
