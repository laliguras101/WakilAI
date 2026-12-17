import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/prompt_models.dart';
import '../models/statute_citation.dart';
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

/// Incremental event emitted by `/api/v1/chat/stream` (`US-24`, `US-29`).
@immutable
class PromptStreamEvent {
  final String? tokenDelta;
  final List<String>? citations;
  final List<StatuteCitationDetail>? citationDetails;
  final List<GroundingCitationChip>? groundingChips;
  final String? language;
  final PromptRagReply? finalReply;

  const PromptStreamEvent({
    this.tokenDelta,
    this.citations,
    this.citationDetails,
    this.groundingChips,
    this.language,
    this.finalReply,
  });
}

/// Coordinates prompt bar state, multilingual script detection, microphone
/// dictation, live voice sessions, FastAPI RAG dispatch with offline Nepal Law
/// fallback, and [PromptDatabaseService] persistence (`US-17`).
class PromptBackendService extends ChangeNotifier {
  /// Default request timeout when calling the local FastAPI RAG backend.
  static const Duration defaultRequestTimeout = Duration(seconds: 2);

  final PromptDatabaseService _databaseService;
  final PromptRagTransport? _customTransport;
  final PromptRagStreamTransport? _customStreamTransport;
  final HttpClient Function()? _customHttpClientFactory;
  final String _userId;
  final String _baseUrl;

  /// Timeout applied to FastAPI `/api/v1/chat` requests.
  final Duration requestTimeout;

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
    HttpClient Function()? httpClientFactory,
    String userId = 'local_citizen_user',
    String? baseUrl,
    this.requestTimeout = defaultRequestTimeout,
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
        _customHttpClientFactory = httpClientFactory,
        _baseUrl = (baseUrl ?? defaultBackendBaseUrl()).replaceAll(
          RegExp(r'/+$'),
          '',
        ),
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

  /// Resolves the platform-aware FastAPI base URL (`10.0.2.2:8000` on Android
  /// emulators, `127.0.0.1:8000` on desktop/iOS/test VMs).
  static String defaultBackendBaseUrl() {
    if (!kIsWeb && Platform.isAndroid) {
      return 'http://10.0.2.2:8000';
    }
    return 'http://127.0.0.1:8000';
  }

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

  /// Most recent [PromptRagReply] returned by backend or local statutory fallback.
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
  /// with automatic offline fallback to grounded Nepal Law intelligence, and
  /// persists both turns + session state into [PromptDatabaseService].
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
    await _databaseService.insertMessage(userMessage);
    await _databaseService.upsertSession(
      PromptChatSessionRecord(
        id: _chatId,
        userId: _userId,
        title: sessionTitle,
        lastMessage: rawText,
        pinned: false,
        language: language,
        createdAt: existingCreatedAt,
        updatedAt: now,
      ),
    );

    final assistantId = _nextId('msg');
    final assistantTimestamp = DateTime.now().toUtc();
    PromptRagReply? reply;
    int streamingIndex = -1;

    Future<void> handleStream(PromptRagStreamTransport streamFn) async {
      final buffer = StringBuffer();
      List<String> metaCitations = const <String>[];
      List<StatuteCitationDetail> metaCitationDetails =
          const <StatuteCitationDetail>[];
      List<GroundingCitationChip> metaGroundingChips =
          const <GroundingCitationChip>[];
      String streamLanguage = language;

      await for (final event in streamFn(
        rawText,
        language,
        activeModality,
        priorHistory,
      )) {
        if (event.citations != null) {
          metaCitations = event.citations!;
        }
        if (event.citationDetails != null) {
          metaCitationDetails = event.citationDetails!;
        }
        if (event.groundingChips != null) {
          metaGroundingChips = event.groundingChips!;
        }
        if (event.language != null) {
          streamLanguage = event.language!;
        }
        if (event.tokenDelta != null && event.tokenDelta!.isNotEmpty) {
          buffer.write(event.tokenDelta);
          final streamingContent = buffer.toString();
          final streamingChips = metaGroundingChips.isNotEmpty
              ? GroundingCitationExtractor.extract(
                  content: streamingContent,
                  citations: metaCitations,
                  explicitChips: metaGroundingChips,
                  language: streamLanguage,
                )
              : null;
          final streamingRecord = PromptMessageRecord(
            id: assistantId,
            userId: _userId,
            chatId: _chatId,
            sender: 'ASSISTANT',
            content: streamingContent,
            modality: activeModality,
            detectedScript: PromptScriptDetector.detect(streamingContent),
            citations: metaCitations,
            citationDetails: metaCitationDetails,
            groundingChips: streamingChips,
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
        if (event.finalReply != null) {
          final doneReply = event.finalReply!;
          final mergedCitations = doneReply.citations.isNotEmpty
              ? doneReply.citations
              : metaCitations;
          final mergedCitationDetails = doneReply.citationDetails.isNotEmpty
              ? doneReply.citationDetails
              : metaCitationDetails;
          final combinedExplicitChips = <GroundingCitationChip>[
            ...doneReply.groundingChips,
            ...metaGroundingChips,
          ];
          final mergedChips = combinedExplicitChips.isNotEmpty
              ? GroundingCitationExtractor.extract(
                  content: doneReply.answer,
                  citations: mergedCitations,
                  takeaways: doneReply.takeaways,
                  explicitChips: combinedExplicitChips,
                  language: doneReply.language,
                )
              : doneReply.groundingChips;
          reply = (listEquals(mergedCitations, doneReply.citations) &&
                  listEquals(
                    mergedCitationDetails,
                    doneReply.citationDetails,
                  ) &&
                  listEquals(mergedChips, doneReply.groundingChips))
              ? doneReply
              : doneReply.copyWith(
                  citations: mergedCitations,
                  citationDetails: mergedCitationDetails,
                  groundingChips: mergedChips,
                );
        }
      }

      if (reply == null && buffer.isNotEmpty) {
        final streamedAnswer = buffer.toString();
        reply = PromptRagReply(
          answer: streamedAnswer,
          language: streamLanguage,
          citations: metaCitations,
          citationDetails: metaCitationDetails,
          groundingChips: metaGroundingChips.isNotEmpty
              ? GroundingCitationExtractor.extract(
                  content: streamedAnswer,
                  citations: metaCitations,
                  explicitChips: metaGroundingChips,
                  language: streamLanguage,
                )
              : null,
          provider: 'fastapi-rag-stream',
          usedRag: metaCitations.isNotEmpty,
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
      debugPrint(
        'Wakil PromptBackendService using offline Nepal statutory fallback: $error',
      );
      reply = null;
    }

    reply ??= buildGroundedFallbackReply(
      query: rawText,
      language: language,
      modality: activeModality,
      detectedScript: script,
    );

    final resolvedReply = reply!;
    final inlineTakeaways = StatutoryTakeawayParser.parse(
      resolvedReply.answer,
      citations: resolvedReply.citations,
    );
    final resolvedTakeaways = resolvedReply.takeaways.isNotEmpty
        ? resolvedReply.takeaways
        : inlineTakeaways;
    var resolvedAnswer = resolvedReply.answer;
    if (resolvedTakeaways.isNotEmpty && inlineTakeaways.isEmpty) {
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
    final extractedChips = GroundingCitationExtractor.extract(
      content: resolvedAnswer,
      citations: resolvedReply.citations,
      takeaways: resolvedTakeaways,
      explicitChips: resolvedReply.groundingChips.isEmpty
          ? null
          : resolvedReply.groundingChips,
      language: resolvedReply.language,
    );
    final verifiedLabels =
        await _databaseService.loadVerifiedCitationLabels(_userId);
    final verifiedKeySet = verifiedLabels
        .map(GroundingCitationExtractor.normalizeKey)
        .toSet();
    final hydratedChips = verifiedKeySet.isEmpty
        ? extractedChips
        : List<GroundingCitationChip>.unmodifiable(
            extractedChips.map(
              (chip) =>
                  verifiedKeySet.contains(
                        GroundingCitationExtractor.normalizeKey(chip.label),
                      ) &&
                      !chip.verified
                  ? chip.copyWith(verified: true)
                  : chip,
            ),
          );

    final effectiveReply = (resolvedAnswer == resolvedReply.answer &&
            listEquals(resolvedTakeaways, resolvedReply.takeaways) &&
            listEquals(hydratedChips, resolvedReply.groundingChips))
        ? resolvedReply
        : resolvedReply.copyWith(
            answer: resolvedAnswer,
            takeaways: resolvedTakeaways,
            groundingChips: hydratedChips,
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
      groundingChips: effectiveReply.groundingChips,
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

    await _databaseService.insertMessage(assistantMessage);
    await _databaseService.saveCitationMetadata(
      _chatId,
      assistantId,
      effectiveReply.groundingChips,
      userId: _userId,
    );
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

  /// Records local verification for [chipLabel] (`US-29`) in
  /// [PromptDatabaseService] and marks matching citation chips on in-memory
  /// messages and [lastReply] as verified with a UTC timestamp.
  Future<void> recordCitationVerification(
    String chipLabel, {
    String? messageId,
  }) async {
    final clean = chipLabel.trim();
    if (clean.isEmpty) {
      return;
    }
    await _databaseService.recordCitationVerification(_userId, clean);
    final targetKey = GroundingCitationExtractor.normalizeKey(clean);
    final now = DateTime.now().toUtc();
    var anyChanged = false;

    for (var i = 0; i < _messages.length; i++) {
      final msg = _messages[i];
      if (messageId != null && msg.id != messageId) {
        continue;
      }
      if (msg.groundingChips.isEmpty) {
        continue;
      }
      var chipChanged = false;
      final nextChips = msg.groundingChips.map((chip) {
        if (GroundingCitationExtractor.normalizeKey(chip.label) == targetKey) {
          chipChanged = true;
          return chip.copyWith(
            verified: true,
            verifiedAt: chip.verifiedAt ?? now,
          );
        }
        return chip;
      }).toList();
      if (chipChanged) {
        anyChanged = true;
        _messages[i] = msg.copyWith(groundingChips: nextChips);
        await _databaseService.saveCitationMetadata(
          _chatId,
          msg.id,
          nextChips,
          userId: _userId,
        );
      }
    }

    final currentLastReply = _lastReply;
    if (currentLastReply != null && currentLastReply.groundingChips.isNotEmpty) {
      var replyChanged = false;
      final nextReplyChips = currentLastReply.groundingChips.map((chip) {
        if (GroundingCitationExtractor.normalizeKey(chip.label) == targetKey) {
          replyChanged = true;
          return chip.copyWith(
            verified: true,
            verifiedAt: chip.verifiedAt ?? now,
          );
        }
        return chip;
      }).toList();
      if (replyChanged) {
        anyChanged = true;
        _lastReply = currentLastReply.copyWith(groundingChips: nextReplyChips);
      }
    }

    if (anyChanged) {
      _notifySafe();
    }
  }

  /// Returns all citation labels verified locally for the active user.
  Future<List<String>> loadVerifiedCitationLabels() {
    return _databaseService.loadVerifiedCitationLabels(_userId);
  }

  /// Formats and persists a statutory copy audit entry (`US-33`) to
  /// [PromptDatabaseService].
  ///
  /// Uses [StatuteCitationDetail.formatVerbatimCopyPayload] directly when the
  /// detail already holds text for [isNepali]. If the text body is absent,
  /// optionally queries FastAPI `POST /api/v1/rag/statute-copy` and degrades
  /// cleanly to [StatuteCitationDetail.formatVerbatimCopyPayload] (`''` -> `null`).
  Future<StatuteCopyRecord?> recordStatuteCopy(
    StatuteCitationDetail detail, {
    required bool isNepali,
    String messageId = '',
    bool includeAttribution = true,
  }) async {
    var effectiveDetail = detail;
    var copiedText = effectiveDetail.formatVerbatimCopyPayload(
      isNepali: isNepali,
      includeAttribution: includeAttribution,
    );

    if (copiedText.trim().isEmpty &&
        (effectiveDetail.citationLabel.trim().isNotEmpty ||
            effectiveDetail.actName.trim().isNotEmpty)) {
      final remote = await _fetchRemoteStatuteCopy(
        effectiveDetail,
        isNepali: isNepali,
        includeAttribution: includeAttribution,
      );
      if (remote != null) {
        effectiveDetail = remote.detail;
        copiedText = remote.formattedText;
      } else {
        copiedText = effectiveDetail.formatVerbatimCopyPayload(
          isNepali: isNepali,
          includeAttribution: includeAttribution,
        );
      }
    }

    if (copiedText.trim().isEmpty) {
      return null;
    }

    final safeUid = PromptDatabaseService.sanitizeUserId(_userId);
    final record = StatuteCopyRecord(
      id: _nextId('copy'),
      userId: safeUid,
      messageId: messageId.trim(),
      citationLabel: PromptDatabaseService.resolveStatuteCopyLabel(
        effectiveDetail,
      ),
      actName: effectiveDetail.actName.trim(),
      sectionNum: effectiveDetail.sectionNum.trim(),
      language: isNepali ? 'NP' : 'EN',
      copiedText: copiedText,
      copiedAt: DateTime.now().toUtc(),
    );

    await _databaseService.saveStatuteCopyRecord(record, userId: safeUid);
    _notifySafe();
    return record;
  }

  /// Loads recent locally persisted [StatuteCopyRecord] entries for the active
  /// user from [PromptDatabaseService].
  Future<List<StatuteCopyRecord>> loadRecentStatuteCopies({int limit = 20}) {
    return _databaseService.loadRecentStatuteCopies(
      userId: _userId,
      limit: limit,
    );
  }

  /// Returns whether [citationLabel] (optionally filtered by [language]) has
  /// been copied locally by the active user.
  Future<bool> hasCopiedStatute(String citationLabel, {String? language}) {
    return _databaseService.hasCopiedStatute(
      citationLabel,
      userId: _userId,
      language: language,
    );
  }

  Future<({StatuteCitationDetail detail, String formattedText})?>
  _fetchRemoteStatuteCopy(
    StatuteCitationDetail detail, {
    required bool isNepali,
    required bool includeAttribution,
  }) async {
    if (_baseUrl.isEmpty) {
      return null;
    }
    final uri = Uri.tryParse('$_baseUrl/api/v1/rag/statute-copy');
    if (uri == null || !uri.hasScheme) {
      return null;
    }
    final client =
        (_customHttpClientFactory != null
                ? _customHttpClientFactory()
                : HttpClient())
          ..connectionTimeout = requestTimeout;
    try {
      final request = await client.postUrl(uri).timeout(requestTimeout);
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final payload = <String, dynamic>{
        'citation_label': detail.citationLabel.trim(),
        'act_name': detail.actName.trim(),
        if (detail.sectionNum.trim().isNotEmpty)
          'section_num': detail.sectionNum.trim(),
        'language': isNepali ? 'NP' : 'EN',
        if (detail.textNp.trim().isNotEmpty) 'text_np': detail.textNp.trim(),
        if (detail.textEn.trim().isNotEmpty) 'text_en': detail.textEn.trim(),
        if (detail.text.trim().isNotEmpty) 'text': detail.text.trim(),
        'include_attribution': includeAttribution,
      };
      request.add(utf8.encode(jsonEncode(payload)));

      final response = await request.close().timeout(requestTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(requestTimeout);
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        return null;
      }
      final map = Map<String, dynamic>.from(decoded);
      final verbatim = (map['verbatim_text'] ?? '').toString().trim();
      final formatted = (map['formatted_copy_text'] ?? '').toString().trim();
      final remoteLabel = (map['citation_label'] ?? '').toString().trim();
      final remoteAct = (map['act_name'] ?? '').toString().trim();
      final remoteSection = (map['section_num'] ?? '').toString().trim();
      final remoteTitle = (map['section_title'] ?? '').toString().trim();

      final resolvedLabel = remoteLabel.isNotEmpty
          ? remoteLabel
          : detail.citationLabel.trim();
      final resolvedAct = remoteAct.isNotEmpty
          ? remoteAct
          : detail.actName.trim();
      final resolvedSection = remoteSection.isNotEmpty
          ? normalizeCitationSection(remoteSection)
          : detail.sectionNum.trim();
      final resolvedTitle = remoteTitle.isNotEmpty
          ? remoteTitle
          : detail.sectionTitle;

      final enrichedDetail = StatuteCitationDetail(
        citationLabel: resolvedLabel,
        actName: resolvedAct,
        sectionNum: resolvedSection,
        sectionTitle: resolvedTitle,
        chapter: detail.chapter,
        category: detail.category,
        text: detail.text.trim().isNotEmpty ? detail.text : verbatim,
        textNp: isNepali && verbatim.isNotEmpty ? verbatim : detail.textNp,
        textEn: !isNepali && verbatim.isNotEmpty ? verbatim : detail.textEn,
        precedentNotes: detail.precedentNotes,
      );

      final finalFormatted = formatted.isNotEmpty
          ? formatted
          : enrichedDetail.formatVerbatimCopyPayload(
              isNepali: isNepali,
              includeAttribution: includeAttribution,
            );
      if (finalFormatted.trim().isEmpty) {
        return null;
      }
      return (detail: enrichedDetail, formattedText: finalFormatted);
    } catch (error) {
      debugPrint(
        'Wakil PromptBackendService /api/v1/rag/statute-copy fallback: $error',
      );
      return null;
    } finally {
      client.close(force: true);
    }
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
    final client = HttpClient()..connectionTimeout = requestTimeout;
    try {
      final uri = Uri.parse('$_baseUrl/api/v1/chat');
      final request = await client.postUrl(uri).timeout(requestTimeout);
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final payload = buildChatRequestPayload(
        query: query,
        language: language,
        modality: modality,
        history: history,
      );
      request.add(utf8.encode(jsonEncode(payload)));

      final response = await request.close().timeout(requestTimeout);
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
      client.close(force: true);
    }
  }

  Stream<PromptStreamEvent> _defaultSseStreamTransport(
    String query,
    String language,
    PromptInputModality modality,
    List<PromptMessageRecord> history,
  ) async* {
    final client = HttpClient()..connectionTimeout = requestTimeout;
    try {
      final uri = Uri.parse('$_baseUrl/api/v1/chat/stream');
      final request = await client.postUrl(uri).timeout(requestTimeout);
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      final payload = buildChatRequestPayload(
        query: query,
        language: language,
        modality: modality,
        history: history,
      );
      request.add(utf8.encode(jsonEncode(payload)));

      final response = await request.close().timeout(requestTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'FastAPI /api/v1/chat/stream returned HTTP ${response.statusCode}',
          uri: uri,
        );
      }

      String currentEvent = 'message';
      final dataLines = <String>[];

      await for (final line
          in response.transform(utf8.decoder).transform(const LineSplitter())) {
        if (line.isEmpty) {
          if (dataLines.isNotEmpty) {
            final rawData = dataLines.join('\n');
            dataLines.clear();
            final decoded = jsonDecode(rawData);
            if (decoded is Map<String, dynamic>) {
              if (currentEvent == 'meta') {
                final rawCitations = decoded['citations'];
                final citations = <String>[];
                final citationMapChips = <GroundingCitationChip>[];
                if (rawCitations is List) {
                  for (final item in rawCitations) {
                    if (item is Map<String, dynamic>) {
                      final label = (item['citation_label'] ??
                              item['citationLabel'] ??
                              item['act_name'] ??
                              '')
                          .toString()
                          .trim();
                      if (label.isNotEmpty) {
                        citations.add(label);
                      }
                      final chip = GroundingCitationChip.fromJson(item);
                      if (chip.label.isNotEmpty ||
                          (chip.url != null && chip.url!.isNotEmpty)) {
                        citationMapChips.add(chip);
                      }
                    } else if (item is Map) {
                      final mapItem = Map<String, dynamic>.from(item);
                      final label = (mapItem['citation_label'] ??
                              mapItem['citationLabel'] ??
                              mapItem['act_name'] ??
                              '')
                          .toString()
                          .trim();
                      if (label.isNotEmpty) {
                        citations.add(label);
                      }
                      final chip = GroundingCitationChip.fromJson(mapItem);
                      if (chip.label.isNotEmpty ||
                          (chip.url != null && chip.url!.isNotEmpty)) {
                        citationMapChips.add(chip);
                      }
                    } else if (item is String && item.trim().isNotEmpty) {
                      citations.add(item.trim());
                    }
                  }
                }
                final explicitMetaChips = _parseSseChipList(
                  decoded['citation_chips'] ??
                      decoded['groundingChips'] ??
                      decoded['grounding_chips'],
                );
                final chunkMetaChips = _parseSseChipList(decoded['chunks']);
                final webMetaChips = _parseSseChipList(decoded['web_results']);
                final combinedMeta = <GroundingCitationChip>[
                  ...explicitMetaChips,
                  ...chunkMetaChips,
                  ...citationMapChips,
                  ...webMetaChips,
                ];
                final resolvedMetaChips = combinedMeta.isEmpty &&
                        citations.isEmpty
                    ? null
                    : GroundingCitationExtractor.extract(
                        content: '',
                        citations: citations,
                        explicitChips:
                            combinedMeta.isEmpty ? null : combinedMeta,
                        language: decoded['language'] as String? ?? language,
                      );
                yield PromptStreamEvent(
                  citations: citations,
                  citationDetails: parseStatuteCitationDetails(rawCitations),
                  groundingChips: resolvedMetaChips,
                  language: decoded['language'] as String?,
                );
              } else if (currentEvent == 'token') {
                final delta = decoded['delta'] as String? ?? '';
                if (delta.isNotEmpty) {
                  yield PromptStreamEvent(tokenDelta: delta);
                }
              } else if (currentEvent == 'done') {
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
      client.close(force: true);
    }
  }

  /// Deterministic grounded Nepal statutory legal intelligence fallback when
  /// the local FastAPI backend is offline or unreachable.
  static PromptRagReply buildGroundedFallbackReply({
    required String query,
    required String language,
    PromptInputModality modality = PromptInputModality.text,
    DetectedInputScript? detectedScript,
  }) {
    final normalizedLang = normalizeLanguageCode(language);
    final lower = query.toLowerCase();
    final script = detectedScript ?? PromptScriptDetector.detect(query);

    if (normalizedLang == 'NP') {
      return _buildNepaliFallback(query: query, lower: lower);
    }
    return _buildEnglishFallback(
      query: query,
      lower: lower,
      isNepglish: script == DetectedInputScript.nepglish,
    );
  }

  static List<GroundingCitationChip> _parseSseChipList(Object? raw) {
    if (raw is! List || raw.isEmpty) {
      return const <GroundingCitationChip>[];
    }
    final parsed = <GroundingCitationChip>[];
    for (final entry in raw) {
      if (entry is Map<String, dynamic>) {
        final chip = GroundingCitationChip.fromJson(entry);
        if (chip.label.isNotEmpty || (chip.url != null && chip.url!.isNotEmpty)) {
          parsed.add(chip);
        }
      } else if (entry is Map) {
        final chip = GroundingCitationChip.fromJson(
          Map<String, dynamic>.from(entry),
        );
        if (chip.label.isNotEmpty || (chip.url != null && chip.url!.isNotEmpty)) {
          parsed.add(chip);
        }
      }
    }
    return parsed;
  }

  static const Map<String, String> _offlineFallbackSnippets = <String, String>{
    'muluki civil code 2074, sec. 386':
        'Residential or commercial leases exceeding NPR 20,000 per month require a written agreement specifying rent, duration, and deposit terms.',
    'muluki civil code 2074, sec. 391':
        'Landlords must refund refundable security deposits (dharauti) upon lawful handover after deducting verified dues or damages.',
    'muluki civil code 2074, sec. 394':
        'Prior 35-day written notice (and agreed cure window where stipulated) governs tenancy termination and eviction.',
    'nkp 2078 decision #10245':
        'Supreme Court of Nepal (NKP 2078, Decision #10245): Eviction and security deposit withholding require strict compliance with written lease notice periods under Chapter 9.',
    'मुलुकी देवानी संहिता, २०७४, दफा ३८६':
        'मासिक रु. २०,००० वा सोभन्दा बढी घरबहालमा लिखित सम्झौता अनिवार्य हुने व्यवस्था।',
    'मुलुकी देवानी संहिता, २०७४, दफा ३९१':
        'घर खाली गरेपछि प्रमाणित बक्यौता बाहेकको धरौटी रकम फिर्ता गर्नुपर्ने व्यवस्था।',
    'मुलुकी देवानी संहिता, २०७४, दफा ३९४':
        'बहाल अन्त्य र खाली गराउन ३५ दिनको पूर्व लिखित सूचना तथा सुधार म्यादसम्बन्धी व्यवस्था।',
    'नेकाप २०७८, नि.नं. १०२४५':
        'सर्वोच्च अदालत नजीर (नेकाप २०७८, नि.नं. १०२४५): घरबहाल खाली गराउँदा र धरौटी कटौती गर्दा दफा ३९१–३९४ बमोजिम लिखित सूचना र प्रमाण अनिवार्य हुन्छ।',
    'nkp 2077 decision #10512':
        'Supreme Court of Nepal (NKP 2077, Decision #10512): Equal ancestral coparcenary shares apply without gender or marital-status discrimination.',
    'नेकाप २०७७, नि.नं. १०५१२':
        'सर्वोच्च अदालत नजीर (नेकाप २०७७, नि.नं. १०५१२): पैतृक सम्पत्ति र अंशबन्डामा छोरासरह छोरीको समान हक स्थापित हुने।',
    'nkp 2076 decision #10205':
        'Supreme Court of Nepal (NKP 2076, Decision #10205): Fundamental rights to equality, fair hearing, and privacy under Part 3 are enforceable via constitutional writ.',
    'नेकाप २०७६, नि.नं. १०२०५':
        'सर्वोच्च अदालत नजीर (नेकाप २०७६, नि.नं. १०२०५): संविधानको भाग ३ द्वारा प्रदत्त समानता, न्याय र गोपनीयताको हक रिट क्षेत्राधिकारबाट प्रचलन हुने।',
    'nkp 2079 decision #10841':
        'Supreme Court of Nepal (NKP 2079, Decision #10841): Detention and bail orders under Sec. 67–68 must record reasoned evaluation of prima facie evidence and flight risk.',
    'नेकाप २०७९, नि.नं. १०८४१':
        'सर्वोच्च अदालत नजीर (नेकाप २०७९, नि.नं. १०८४१): थुनछेक वा धरौटी आदेशमा तत्काल प्राप्त प्रमाण र फरार जोखिमको वस्तुनिष्ठ विवेचना आवश्यक हुने।',
  };

  static PromptRagReply _buildFallbackReply({
    required String answer,
    required String language,
    required List<String> citations,
  }) {
    final takeaways = StatutoryTakeawayParser.parse(
      answer,
      citations: citations,
    );
    final extractedChips = GroundingCitationExtractor.extract(
      content: answer,
      citations: citations,
      takeaways: takeaways,
      language: language,
    );
    final enrichedChips = extractedChips
        .map((chip) {
          final key = GroundingCitationExtractor.normalizeKey(chip.label);
          final snippet = chip.snippet ?? _offlineFallbackSnippets[key];
          final sources = chip.retrievalSources.isNotEmpty
              ? chip.retrievalSources
              : const <String>['offline_statute_index'];
          return chip.copyWith(
            snippet: snippet,
            retrievalSources: sources,
          );
        })
        .toList(growable: false);
    return PromptRagReply(
      answer: answer,
      language: language,
      citations: citations,
      takeaways: takeaways,
      groundingChips: enrichedChips,
      isFallback: true,
    );
  }

  static PromptRagReply _buildNepaliFallback({
    required String query,
    required String lower,
  }) {
    if (query.contains('भाडा') ||
        query.contains('घरबहाल') ||
        query.contains('धरौटी') ||
        lower.contains('tenancy') ||
        lower.contains('tenant') ||
        lower.contains('lease') ||
        lower.contains('deposit') ||
        lower.contains('landlord') ||
        lower.contains('gharbahal') ||
        lower.contains('gharbeti') ||
        lower.contains('gharbheti') ||
        lower.contains('bhada') ||
        lower.contains('bahal') ||
        lower.contains('rent') ||
        lower.contains('ghar')) {
      return _buildFallbackReply(
        answer:
            'नेपालको प्रचलित **मुलुकी देवानी संहिता, २०७४ (भाग ४, परिच्छेद ९ — घरबहाल सम्बन्धी व्यवस्था)** अनुसार:\n'
            '०१. **लिखित सम्झौता**: मासिक रु. २०,००० वा सोभन्दा बढी भाडा हुने आवासीय वा व्यावसायिक बहालमा लिखित सम्झौता अनिवार्य हुन्छ [मुलुकी देवानी संहिता, २०७४, दफा ३८६]।\n'
            '०२. **बहाल भुक्तानी र धरौटी**: बहालवाला (टेनेन्ट) ले समयमै भाडा बुझाउनुपर्छ र घरधनीले बहाल अवधि समाप्त भई घर खाली गरेपछि धरौटी रकम नियमअनुसार फिर्ता गर्नुपर्छ [मुलुकी देवानी संहिता, २०७४, दफा ३९१]।\n'
            '०३. **३५ दिनको लिखित सूचना**: सम्झौता अगावै खाली गराउनुपर्दा कम्तीमा ३५ दिन वा सम्झौतामा उल्लेखित म्यादको लिखित सूचना आवश्यक पर्छ [मुलुकी देवानी संहिता, २०७४, दफा ३९४]।\n'
            '०४. **१५ दिनको सुधार म्याद**: भाडा बक्यौता वा सम्झौता उल्लंघन भएमा सम्झौताअनुसार सुधार म्याद (सामान्यतया १५ दिनको लिखित सूचना) दिएर मात्र निष्कासन प्रक्रिया अघि बढाउनुपर्दछ [मुलुकी देवानी संहिता, २०७४, दफा ३९४]।\n\n'
            'नोट: यो सामान्य कानूनी जानकारी मात्र हो, औपचारिक कानूनी सल्लाह होइन।',
        language: 'NP',
        citations: const <String>[
          'मुलुकी देवानी संहिता, २०७४, दफा ३८६',
          'मुलुकी देवानी संहिता, २०७४, दफा ३९१',
          'मुलुकी देवानी संहिता, २०७४, दफा ३९४',
          'नेकाप २०७८, नि.नं. १०२४५',
        ],
      );
    }

    if (query.contains('अंश') ||
        query.contains('सम्पत्ति') ||
        query.contains('विरासत') ||
        query.contains('अपुताली') ||
        query.contains('उत्तराधिकार') ||
        lower.contains('inheritance') ||
        lower.contains('ansha') ||
        lower.contains('property') ||
        lower.contains('sampatti') ||
        lower.contains('partition')) {
      return _buildFallbackReply(
        answer:
            '**मुलुकी देवानी संहिता, २०७४ (भाग ३, परिच्छेद १० र ११)** अनुसार पैतृक सम्पत्ति र अंशबन्डा सम्बन्धी मुख्य प्रावधानहरू:\n'
            '०१. **समान अंश हक**: पति, पत्नी, बाबु, आमा, छोरा र छोरी सबै अंशियार समान अंशका हकदार हुन्छन् [मुलुकी देवानी संहिता, २०७४, दफा २०५–२०६]।\n'
            '०२. **विवाहित छोरीको हक**: विद्यमान कानूनले छोरासरह छोरीलाई पनि पैतृक सम्पत्तिमा समान अधिकार सुनिश्चित गरेको छ [मुलुकी देवानी संहिता, २०७४, दफा २०५]।\n'
            '०३. **अपुताली व्यवस्था**: मृतकको हकवाला क्रम (पति/पत्नी, छोराछोरी, आमाबाबु) अनुसार अपुताली सम्पत्ति सर्ने व्यवस्था छ [मुलुकी देवानी संहिता, २०७४, दफा २३९]।\n\n'
            'नोट: यो सामान्य कानूनी जानकारी मात्र हो, औपचारिक कानूनी सल्लाह होइन।',
        language: 'NP',
        citations: const <String>[
          'मुलुकी देवानी संहिता, २०७४, दफा २०५',
          'मुलुकी देवानी संहिता, २०७४, दफा २०६',
          'मुलुकी देवानी संहिता, २०७४, दफा २३९',
          'नेकाप २०७७, नि.नं. १०५१२',
        ],
      );
    }

    if (query.contains('कम्पनी') ||
        query.contains('दर्ता') ||
        lower.contains('company') ||
        lower.contains('incorporat') ||
        lower.contains('private limited') ||
        lower.contains('pvt') ||
        lower.contains('ocr')) {
      return _buildFallbackReply(
        answer:
            '**कम्पनी ऐन, २०६३** अनुसार नेपालमा प्राइभेट कम्पनी दर्ता प्रक्रिया:\n'
            '०१. **नाम स्वीकृति**: कम्पनी रजिष्ट्रारको कार्यालय (OCR) को अनलाइन पोर्टलमार्फत प्रस्तावित कम्पनीको नाम जाँच गरी स्वीकृति लिनुपर्दछ [कम्पनी ऐन, २०६३, दफा ५–६]।\n'
            '०२. **कागजात पेश**: प्रबन्धपत्र (MOA), नियमावली (AOA), संस्थापकको नागरिकता प्रतिलिपि र तोकिएको दस्तुर बुझाई दर्ता प्रमाणपत्र प्राप्त गर्नुपर्छ [कम्पनी ऐन, २०६३, दफा ३–४, ९]।\n'
            '०३. **दर्ता पछिको अनुपालन**: आन्तरिक राजस्व कार्यालयबाट PAN/VAT र स्थानीय वडा कार्यालयबाट व्यवसाय दर्ता गर्नुपर्दछ [कम्पनी ऐन, २०६३, दफा ५]।\n\n'
            'नोट: यो सामान्य कानूनी जानकारी मात्र हो, औपचारिक कानूनी सल्लाह होइन।',
        language: 'NP',
        citations: const <String>[
          'कम्पनी ऐन, २०६३, दफा ३',
          'कम्पनी ऐन, २०६३, दफा ५',
          'कम्पनी ऐन, २०६३, दफा ९',
        ],
      );
    }

    if (query.contains('संविधान') ||
        query.contains('मौलिक हक') ||
        query.contains('नागरिकता') ||
        query.contains('धारा') ||
        lower.contains('constitution') ||
        lower.contains('samvidhan') ||
        lower.contains('sambidhan') ||
        lower.contains('citizenship') ||
        lower.contains('nagarikta') ||
        lower.contains('fundamental') ||
        lower.contains('privacy')) {
      return _buildFallbackReply(
        answer:
            '**नेपालको संविधान, २०७२** अनुसार नागरिक अधिकार र संवैधानिक उपचार:\n'
            '०१. **नागरिकता (भाग २, धारा १०–१५)**: कुनै पनि नेपाली नागरिकलाई नागरिकता प्राप्त गर्ने हकबाट वञ्चित गरिने छैन [नेपालको संविधान, २०७२, धारा १०]।\n'
            '०२. **समानता र न्याय (धारा १८, २०)**: कानूनको अगाडि सबै समान छन् र स्वच्छ सुनुवाइ तथा कानूनी सहायताको हक सुनिश्चित छ [नेपालको संविधान, २०७२, धारा १८, २०]।\n'
            '०३. **गोपनीयता र संवैधानिक उपचार (धारा २८, ४६, १३३)**: मौलिक हक हनन भएमा सर्वोच्च अदालतमा रिट निवेदन दिन सकिन्छ [नेपालको संविधान, २०७२, धारा २८, १३३]।\n\n'
            'नोट: यो सामान्य कानूनी जानकारी मात्र हो, औपचारिक कानूनी सल्लाह होइन।',
        language: 'NP',
        citations: const <String>[
          'नेपालको संविधान, २०७२, धारा १०',
          'नेपालको संविधान, २०७२, धारा १८',
          'नेपालको संविधान, २०७२, धारा २८',
          'नेपालको संविधान, २०७२, धारा १३३',
          'नेकाप २०७६, नि.नं. १०२०५',
        ],
      );
    }

    if (query.contains('साइबर') ||
        query.contains('विद्युतीय') ||
        query.contains('थुनछेक') ||
        lower.contains('cyber') ||
        lower.contains('bail') ||
        lower.contains('electronic') ||
        lower.contains('criminal') ||
        lower.contains('apradh')) {
      return _buildFallbackReply(
        answer:
            '**विद्युतीय कारोबार ऐन, २०६३** र **मुलुकी फौजदारी कार्यविधि संहिता, २०७४** अनुसार साइबर कसुर तथा धरौटी व्यवस्था:\n'
            '०१. **अधिकारक्षेत्र र साइबर कसुर**: अनलाइन मानहानी वा विद्युतीय कसुरसम्बन्धी मुद्दा काठमाडौं जिल्ला अदालत वा अधिकारप्राप्त अदालतमा दायर हुन्छन् [विद्युतीय कारोबार ऐन, २०६३, दफा ४७]।\n'
            '०२. **धरौटी र तारेख मूल्याङ्कन**: कसुरको गम्भीरता, प्रमाण नष्ट हुने जोखिम र अभियुक्तको पृष्ठभूमि हेरी तारेख वा धरौटीमा रिहा गर्ने आदेश गरिन्छ [मुलुकी फौजदारी कार्यविधि संहिता, २०७४, दफा ६७–६८]।\n'
            '०३. **कार्यविधि र पुनरावेदन समीक्षा**: थुनछेक वा धरौटी आदेशउपर प्रचलित फौजदारी कार्यविधि म्यादभित्र माथिल्लो अदालतमा समीक्षा खोज्न सकिन्छ [मुलुकी फौजदारी कार्यविधि संहिता, २०७४, दफा ६७–६८]।\n\n'
            'नोट: यो सामान्य कानूनी जानकारी मात्र हो, औपचारिक कानूनी सल्लाह होइन।',
        language: 'NP',
        citations: const <String>[
          'विद्युतीय कारोबार ऐन, २०६३, दफा ४७',
          'मुलुकी फौजदारी कार्यविधि संहिता, २०७४, दफा ६७–६८',
          'नेकाप २०७९, नि.नं. १०८४१',
        ],
      );
    }

    return _buildFallbackReply(
      answer:
          'तपाईंको प्रश्न ("$query") सम्बन्धमा नेपालको प्रचलित कानूनी आधार:\n'
          '०१. **देवानी विवाद तथा करार**: सम्पत्ति, करार, घरबहाल र लेनदेन विषयमा मुलुकी देवानी संहिता, २०७४ लागू हुन्छ [मुलुकी देवानी संहिता, २०७४]।\n'
          '०२. **मौलिक हक र सर्वोच्च कानून**: संवैधानिक तथा मौलिक हकसम्बन्धी विषयमा नेपालको संविधान, २०७२ सर्वोच्च कानून हो [नेपालको संविधान, २०७२, धारा १]।\n'
          '०३. **विस्तृत दफा विश्लेषण**: थप सटीक दफा विश्लेषणका लागि स्थानीय FastAPI RAG सेवा जडान भएको अवस्थामा पुनः सोध्न सक्नुहुन्छ [नेपालको संविधान, २०७२, धारा १]।\n\n'
          'नोट: यो सामान्य कानूनी जानकारी मात्र हो, औपचारिक कानूनी सल्लाह होइन।',
      language: 'NP',
      citations: const <String>[
        'नेपालको संविधान, २०७२, धारा १',
        'मुलुकी देवानी संहिता, २०७४',
      ],
    );
  }

  static PromptRagReply _buildEnglishFallback({
    required String query,
    required String lower,
    required bool isNepglish,
  }) {
    final nepglishNote = isNepglish
        ? '\n*Nepglish Query Grounding*: Responding in plain English with key Nepali statutory terms preserved.\n'
        : '\n';

    if (lower.contains('tenancy') ||
        lower.contains('tenant') ||
        lower.contains('rent') ||
        lower.contains('landlord') ||
        lower.contains('deposit') ||
        lower.contains('gharbahal') ||
        lower.contains('gharbeti') ||
        lower.contains('gharbheti') ||
        lower.contains('bhada') ||
        lower.contains('bahal') ||
        lower.contains('ghar')) {
      return _buildFallbackReply(
        answer:
            '**Residential Tenancy & House Rent (Gharbahal) under Nepal Law**:$nepglishNote'
            '01. **Written Agreement**: Leases exceeding NPR 20,000/month require a written contract specifying rent, duration, and deposit terms [Muluki Civil Code 2074, Sec. 386].\n'
            '02. **Rent & Security Deposit**: Tenants must pay agreed rent (*bahal*) on time; landlords must refund security deposits (*dharauti*) upon lawful handover after deducting verified dues or damages [Muluki Civil Code 2074, Sec. 391].\n'
            '03. **35-Day Notice to Vacate**: Early termination or eviction requires prior 35-day written notice (or as stipulated in the agreement) [Muluki Civil Code 2074, Sec. 394].\n'
            '04. **15-Day Cure Window**: Where a lease provides a 15-day cure window for rent arrears or curable breach, written cure notice should precede termination or municipal mediation [Muluki Civil Code 2074, Sec. 394].\n\n'
            'Note: This is general legal information under Nepalese statutes, not formal legal representation.',
        language: 'EN',
        citations: const <String>[
          'Muluki Civil Code 2074, Sec. 386',
          'Muluki Civil Code 2074, Sec. 391',
          'Muluki Civil Code 2074, Sec. 394',
          'NKP 2078 Decision #10245',
        ],
      );
    }

    if (lower.contains('inheritance') ||
        lower.contains('ansha') ||
        lower.contains('property') ||
        lower.contains('sampatti') ||
        lower.contains('dewani') ||
        lower.contains('partition')) {
      return _buildFallbackReply(
        answer:
            '**Property Partition (Anshabanda) & Inheritance under Muluki Civil Code 2074**:$nepglishNote'
            '01. **Equal Coparcenary Rights**: Husband, wife, father, mother, sons, and daughters are equal statutory coparceners (*anshiyar*) entitled to equal shares in ancestral property [Muluki Civil Code 2074, Sec. 205–206].\n'
            '02. **Non-Discrimination**: Daughters hold equal inheritance rights regardless of marital status under prevailing civil code provisions [Muluki Civil Code 2074, Sec. 205].\n'
            '03. **Succession (Aputali)**: When a person passes away without an heir in the immediate tier, succession passes along statutory priority tiers [Muluki Civil Code 2074, Sec. 239].\n\n'
            'Note: This is general legal information under Nepalese statutes, not formal legal representation.',
        language: 'EN',
        citations: const <String>[
          'Muluki Civil Code 2074, Sec. 205',
          'Muluki Civil Code 2074, Sec. 206',
          'Muluki Civil Code 2074, Sec. 239',
          'NKP 2077 Decision #10512',
        ],
      );
    }

    if (lower.contains('company') ||
        lower.contains('incorporat') ||
        lower.contains('private limited') ||
        lower.contains('pvt') ||
        lower.contains('business') ||
        lower.contains('ocr')) {
      return _buildFallbackReply(
        answer:
            '**Private Company Incorporation Procedure in Nepal (Companies Act 2063)**:$nepglishNote'
            '01. **Name Reservation**: Apply online via the Office of the Company Registrar (OCR) portal to verify and reserve a unique company name [Companies Act 2063, Sec. 5–6].\n'
            '02. **Filing Documents**: Submit the Memorandum of Association (MOA), Articles of Association (AOA), shareholder citizenship/ID copies, and prescribed registration fee (a Pvt. Ltd. may be incorporated by 1 to 101 shareholders) [Companies Act 2063, Sec. 3–4, 9].\n'
            '03. **Post-Registration Compliance**: Obtain Certificate of Incorporation, register for PAN/VAT at the Inland Revenue Department, and register the business at the local Ward Office [Companies Act 2063, Sec. 5].\n\n'
            'Note: This is general legal information under Nepalese statutes, not formal legal representation.',
        language: 'EN',
        citations: const <String>[
          'Companies Act 2063, Sec. 3',
          'Companies Act 2063, Sec. 5',
          'Companies Act 2063, Sec. 9',
        ],
      );
    }

    if (lower.contains('constitution') ||
        lower.contains('samvidhan') ||
        lower.contains('sambidhan') ||
        lower.contains('citizenship') ||
        lower.contains('nagarikta') ||
        lower.contains('fundamental') ||
        lower.contains('article') ||
        lower.contains('privacy')) {
      return _buildFallbackReply(
        answer:
            '**Constitutional Framework & Citizenship (Constitution of Nepal 2072)**:$nepglishNote'
            '01. **Citizenship (Part 2)**: No Nepali citizen may be deprived of the right to acquire citizenship; citizenship by descent and naturalization are governed by Part 2 [Constitution of Nepal 2072, Art. 10–14].\n'
            '02. **Fundamental Rights (Part 3)**: Guarantees equality before law (Art. 18), right to justice and legal aid (Art. 20), and inviolability of privacy (Art. 28) [Constitution of Nepal 2072, Art. 18, 20, 28].\n'
            '03. **Constitutional Remedies**: Citizens may petition the Supreme Court or High Courts for enforcement of violated fundamental rights [Constitution of Nepal 2072, Art. 46, 133, 144].\n\n'
            'Note: This is general legal information under Nepalese statutes, not formal legal representation.',
        language: 'EN',
        citations: const <String>[
          'Constitution of Nepal 2072, Art. 10',
          'Constitution of Nepal 2072, Art. 18',
          'Constitution of Nepal 2072, Art. 28',
          'Constitution of Nepal 2072, Art. 133',
          'NKP 2076 Decision #10205',
        ],
      );
    }

    if (lower.contains('loan') ||
        lower.contains('interest') ||
        lower.contains('karja') ||
        lower.contains('byaj') ||
        lower.contains('usury') ||
        lower.contains('tamasuk')) {
      return _buildFallbackReply(
        answer:
            '**Monetary Loans (Karja) & Interest Caps (Byaj) under Nepal Law**:$nepglishNote'
            '01. **Written Deed (Len-Den)**: Private monetary transactions above statutory thresholds require a valid written deed (*kapali tamasuk*) and adherence to ward certification rules [Muluki Civil Code 2074, Sec. 476].\n'
            '02. **Maximum Interest Rate**: Interest between private individuals cannot exceed 10% per annum, and charging compound interest (*byaj ko byaj*) or predatory *meter-byaj* is prohibited [Muluki Civil Code 2074, Sec. 478–480].\n\n'
            'Note: This is general legal information under Nepalese statutes, not formal legal representation.',
        language: 'EN',
        citations: const <String>[
          'Muluki Civil Code 2074, Sec. 476',
          'Muluki Civil Code 2074, Sec. 478',
          'Muluki Civil Code 2074, Sec. 480',
        ],
      );
    }

    if (lower.contains('labor') ||
        lower.contains('labour') ||
        lower.contains('salary') ||
        lower.contains('talab') ||
        lower.contains('jyala') ||
        lower.contains('employment')) {
      return _buildFallbackReply(
        answer:
            '**Employment & Wage Protections (Labor Act 2074)**:$nepglishNote'
            '01. **Employment Contract & Remuneration**: Employers must issue written terms for regular employment and pay at least the Government-notified minimum wage (*talab/jyala*) [Labor Act 2074, Sec. 10, 34].\n'
            '02. **Working Hours & Social Security**: Standard hours are capped at 8 hours/day and 48 hours/week with overtime at 1.5x basic pay [Labor Act 2074, Sec. 28, 31].\n\n'
            'Note: This is general legal information under Nepalese statutes, not formal legal representation.',
        language: 'EN',
        citations: const <String>[
          'Labor Act 2074, Sec. 10',
          'Labor Act 2074, Sec. 28',
          'Labor Act 2074, Sec. 34',
        ],
      );
    }

    if (lower.contains('cyber') ||
        lower.contains('bail') ||
        lower.contains('electronic') ||
        lower.contains('criminal') ||
        lower.contains('apradh')) {
      return _buildFallbackReply(
        answer:
            '**Cyber Offences & Bail Proceedings under Nepal Law**:$nepglishNote'
            '01. **Electronic Offences Forum**: Online defamation and cyber charges are prosecuted before the Kathmandu District Court or designated court [Electronic Transactions Act 2063, Sec. 47].\n'
            '02. **Bail & Detention Criteria**: Courts assess bail (*dharauti*) or release on date (*tarekh*) based on sentence severity, prima facie evidence, and flight or tampering risk [Muluki Criminal Procedure Code 2074, Sec. 67–68].\n'
            '03. **Procedural Review**: Detention and bail orders remain subject to statutory procedural deadlines and higher-court judicial review [Muluki Criminal Procedure Code 2074, Sec. 67–68].\n\n'
            'Note: This is general legal information under Nepalese statutes, not formal legal representation.',
        language: 'EN',
        citations: const <String>[
          'Electronic Transactions Act 2063, Sec. 47',
          'Muluki Criminal Procedure Code 2074, Sec. 67–68',
          'NKP 2079 Decision #10841',
        ],
      );
    }

    return _buildFallbackReply(
      answer:
          '**Nepal Statutory Reference (Offline Grounded Fallback)**:$nepglishNote'
          '01. **Constitutional & Statutory Scope**: Your inquiry ("$query") falls under prevailing Nepalese frameworks including the **Constitution of Nepal 2072** and **Muluki Civil Code 2074 / Muluki Criminal Code 2074** [Constitution of Nepal 2072, Art. 1].\n'
          '02. **Documentary & Limitation Verification**: Verify supporting contracts, identity records, and applicable statutory limitation periods prior to formal filing [Muluki Civil Code 2074].\n'
          '03. **Full RAG Retrieval**: Connect the local FastAPI RAG backend (`POST /api/v1/chat`) for full vector + BM25 statute retrieval across NKP volumes [Muluki Civil Code 2074].\n\n'
          'Note: This is general legal information under Nepalese statutes, not formal legal representation.',
      language: 'EN',
      citations: const <String>[
        'Constitution of Nepal 2072, Art. 1',
        'Muluki Civil Code 2074',
      ],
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
