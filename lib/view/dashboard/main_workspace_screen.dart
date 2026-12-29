import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../constants/app_colors.dart';
import '../../models/canvas_document.dart';
import '../../models/clarifying_choices.dart';
import '../../models/prompt_models.dart';
import '../../services/backend_auth_headers.dart';
import '../../services/backend_discovery.dart';
import '../../services/canvas_service.dart';
import '../../services/chat_history_service.dart';
import '../../services/dictation_service.dart';
import '../../services/gemini_live_service.dart';
import '../../services/interaction_feedback.dart';
import '../../services/prompt_backend_service.dart';
import '../../services/prompt_database_service.dart';
import '../../services/session_service.dart';
import '../../services/user_memory_service.dart';
import '../../widgets/modern_ui.dart';
import '../../widgets/wakil_logo.dart';
import '../canvas/canvas_document_screen.dart';
import '../onboarding/privacy_disclosure_sheet.dart';
import '../chat/widgets/clarifying_choices_card.dart';
import '../chat/widgets/floating_prompt_bar.dart';
import '../chat/widgets/legal_markdown_view.dart';
import '../chat/widgets/statute_citation_bottom_sheet.dart';
import '../chat/widgets/statutory_takeaways_card.dart';
import '../chat/widgets/thinking_disclosure.dart';
import '../settings/memory_personalization_screen.dart';
import '../widgets/bouncy_press.dart';

/// US-14, US-16, US-17, US-19, US-20, US-21: Citizen / Legal Advocate Main
/// Workspace Screen (Swiss / Gemini Light Monochrome).
class MainWorkspaceScreen extends StatefulWidget {
  final String userIdentifier;
  final VoidCallback? onSignOut;
  final VoidCallback? onOpenAdminConsole;
  final ChatHistoryService? chatHistoryService;
  final PromptBackendService? promptBackendService;
  final DictationService? dictationService;
  final String? userId;
  final String initialLanguage;
  final ValueChanged<String>? onLanguageChanged;

  const MainWorkspaceScreen({
    super.key,
    this.userIdentifier = '',
    this.onSignOut,
    this.onOpenAdminConsole,
    this.chatHistoryService,
    this.promptBackendService,
    this.dictationService,
    this.userId,
    this.initialLanguage = 'EN',
    this.onLanguageChanged,
  });

  /// Shows "Open in Canvas" only for genuine standalone drafted documents
  /// (when `<canvas-doc>` was omitted), never for ordinary legal Q&A answers.
  static bool shouldShowOpenInCanvas({
    required bool hasCanvas,
    required String content,
    required List<String> citations,
    required bool usedRag,
    required bool usedNkp,
    required List<NkpPrecedentItem> nkpPrecedents,
  }) => _MainWorkspaceScreenState.shouldShowOpenInCanvas(
    hasCanvas: hasCanvas,
    content: content,
    citations: citations,
    usedRag: usedRag,
    usedNkp: usedNkp,
    nkpPrecedents: nkpPrecedents,
  );

  @override
  State<MainWorkspaceScreen> createState() => _MainWorkspaceScreenState();
}

class _MainWorkspaceScreenState extends State<MainWorkspaceScreen> {
  final TextEditingController _queryController = TextEditingController();
  final TextEditingController _drawerSearchController = TextEditingController();
  final FocusNode _queryFocusNode = FocusNode();
  final ScrollController _chatScrollController = ScrollController();
  final GlobalKey<FloatingPromptBarState> _promptBarKey =
      GlobalKey<FloatingPromptBarState>();
  BuildContext? _scaffoldBodyContext;

  void _closeDrawerSafely() {
    final ctx = _scaffoldBodyContext;
    if (ctx != null && ctx.mounted) {
      final scaffold = Scaffold.maybeOf(ctx);
      if (scaffold != null && scaffold.isDrawerOpen) {
        scaffold.closeDrawer();
        return;
      }
    }
    final nav = Navigator.maybeOf(context);
    if (nav != null && nav.canPop()) {
      nav.pop();
    }
  }

  late final ChatHistoryService _chatService;
  late PromptBackendService _backendService;
  late bool _ownsBackendService;
  late DictationService _dictationService;
  late bool _ownsDictationService;
  late UserMemoryService _memoryService;
  late final CanvasService _canvasService;
  final Map<String, CanvasDocument> _canvasDocsCache =
      <String, CanvasDocument>{};
  String? _pendingLiveCanvasDocId;
  bool _isExtractingDocument = false;
  bool _isGeneratingCanvas = false;
  late String _language;
  bool _isTemporaryChat = false;

  List<ChatThread> _threads = const <ChatThread>[];
  List<ChatMessage> _messages = const <ChatMessage>[];
  List<PromptChatSessionRecord> _recentSessions =
      const <PromptChatSessionRecord>[];
  final Map<String, _InFlightTurn> _inFlightTurns = <String, _InFlightTurn>{};
  String? _activeThreadId;
  String _drawerSearchQuery = '';
  bool _drawerSearchOpen = false;
  bool _drawerPinnedOnly = false;
  bool _hasUserLanguageChange = false;
  int _threadsGeneration = 0;
  Timer? _chatScrollTimer;
  double _drawerDragDx = 0;
  int _lastMessageCount = 0;
  int _lastTailContentLength = 0;
  int _lastTailThinkingLength = 0;
  int _lastTailToolStepCount = 0;
  bool _lastIsSending = false;

  bool get _usesExternalPromptBackend => widget.promptBackendService != null;
  bool get _isNepali => _language == 'NP';

  String get _effectiveUserId {
    final explicit = widget.userId?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return ChatHistoryService.sanitizeId(explicit);
    }
    return ChatHistoryService.deterministicUidFor(widget.userIdentifier);
  }

  String _tr(String en, String np) => _isNepali ? np : en;

  @override
  void initState() {
    super.initState();
    _chatService =
        widget.chatHistoryService ?? ChatHistoryService.localFallback();
    _language = ChatHistoryService.normalizeLanguageCode(
      widget.initialLanguage,
    );
    _ownsDictationService = widget.dictationService == null;
    _dictationService =
        widget.dictationService ??
        DictationService(initialLocale: DictationLocale.fromCode(_language));
    _memoryService = UserMemoryService(userId: _effectiveUserId);
    _canvasService = CanvasService();
    _memoryService.addListener(_onMemoryChanged);
    _chatService.activeMemoryUserId = _effectiveUserId;
    _chatService.onMemoryEvents = (events) {
      if (events.isNotEmpty) {
        _memoryService.recordExternalMemoryEvent(events.last);
      }
    };
    _chatService.onCanvasDoc = (data) => unawaited(_handleToolCanvasDoc(data));
    _initBackendService();
    unawaited(_memoryService.hydrate(language: _language));
    if (_usesExternalPromptBackend) {
      unawaited(_initializeExternalBackendState());
    } else {
      unawaited(_hydrateWorkspace());
    }
  }

  void _onMemoryChanged() {
    if (mounted) setState(() {});
  }

  void _initBackendService() {
    final external = widget.promptBackendService;
    _ownsBackendService = external == null;
    _backendService = external ?? _createBridgedBackendService();
    _backendService.setPreferredLanguage(_language, notify: false);
    _attachBackend(_backendService);
  }

  PromptBackendService _createBridgedBackendService() {
    return PromptBackendService(
      userId: _effectiveUserId,
      initialLanguage: _language,
      databaseService: PromptDatabaseService(
        store: InMemoryKeyValueStore(),
        firestoreProvider: () => null,
        defaultUserId: _effectiveUserId,
      ),
      transport: _bridgePromptTransport,
      streamTransport: _chatService.canStreamFromBackend
          ? _bridgePromptStreamTransport
          : null,
    );
  }

  void _attachBackend(PromptBackendService service) {
    _lastMessageCount = service.messages.length;
    _lastTailContentLength = service.messages.isEmpty
        ? 0
        : service.messages.last.content.length;
    _lastTailThinkingLength = service.messages.isEmpty
        ? 0
        : service.messages.last.thinking.length;
    _lastTailToolStepCount = service.messages.isEmpty
        ? 0
        : service.messages.last.toolSteps.length;
    _lastIsSending = service.isSending;
    if (service.draft.isNotEmpty && _queryController.text.isEmpty) {
      _queryController.value = TextEditingValue(
        text: service.draft,
        selection: TextSelection.collapsed(offset: service.draft.length),
      );
    }
    service.addListener(_onBackendChanged);
  }

  @override
  void didUpdateWidget(covariant MainWorkspaceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialLanguage != oldWidget.initialLanguage) {
      final normalized = ChatHistoryService.normalizeLanguageCode(
        widget.initialLanguage,
      );
      if (normalized != _language) {
        setState(() {
          _hasUserLanguageChange = true;
          _language = normalized;
        });
        unawaited(
          _dictationService.setLocale(
            DictationLocale.fromCode(normalized),
            userIdentifier: _effectiveUserId,
          ),
        );
        _backendService.setPreferredLanguage(normalized, notify: false);
      }
    }
    if (oldWidget.dictationService != widget.dictationService) {
      if (_ownsDictationService) {
        _dictationService.dispose();
      }
      _ownsDictationService = widget.dictationService == null;
      _dictationService =
          widget.dictationService ??
          DictationService(initialLocale: DictationLocale.fromCode(_language));
    }
    if (oldWidget.promptBackendService != widget.promptBackendService) {
      _backendService.removeListener(_onBackendChanged);
      if (_ownsBackendService) {
        _backendService.dispose();
      }
      _inFlightTurns.clear();
      _initBackendService();
      if (_usesExternalPromptBackend) {
        unawaited(_initializeExternalBackendState());
      } else {
        unawaited(_hydrateWorkspace());
      }
    }
  }

  @override
  void dispose() {
    _memoryService.removeListener(_onMemoryChanged);
    _memoryService.dispose();
    _backendService.removeListener(_onBackendChanged);
    if (_ownsBackendService) {
      _backendService.dispose();
    }
    if (_ownsDictationService) {
      _dictationService.dispose();
    }
    _queryController.dispose();
    _drawerSearchController.dispose();
    _queryFocusNode.dispose();
    _chatScrollTimer?.cancel();
    _chatScrollController.dispose();
    super.dispose();
  }

  Future<void> _loadSavedLanguagePreference() async {
    try {
      final savedLang = await _chatService.loadPreferredLanguage(
        _effectiveUserId,
      );
      if (!mounted || savedLang == null || _hasUserLanguageChange) {
        return;
      }
      final normalized = ChatHistoryService.normalizeLanguageCode(savedLang);
      if (normalized != _language) {
        setState(() {
          _language = normalized;
        });
        unawaited(
          _dictationService.setLocale(
            DictationLocale.fromCode(normalized),
            userIdentifier: _effectiveUserId,
          ),
        );
      }
      _backendService.setPreferredLanguage(normalized);
    } catch (error) {
      debugPrint('Wakil language load warning: $error');
    }
  }

  void _showFeedbackSnackBar(String message, {bool isError = false}) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) {
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: AppColors.surfacePure,
            ),
          ),
          backgroundColor: isError
              ? AppColors.crimsonError
              : AppColors.primaryBlack,
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Future<void> _initializeExternalBackendState() async {
    await Future.wait<void>(<Future<void>>[
      _loadSavedLanguagePreference(),
      _backendService.restoreDraft(),
    ]);
    await _refreshRecentSessions();
  }

  Future<void> _refreshRecentSessions() async {
    try {
      final sessions = await _backendService.loadSessions();
      if (!mounted) {
        return;
      }
      setState(() {
        _recentSessions = sessions;
      });
    } catch (_) {
      // Offline-safe no-op if session history lookup is unavailable.
    }
  }

  Future<void> _hydrateWorkspace() async {
    final startGeneration = _threadsGeneration;
    await Future.wait<void>(<Future<void>>[
      _loadSavedLanguagePreference(),
      () async {
        try {
          final loadedThreads = await _chatService.loadThreads(
            _effectiveUserId,
          );
          if (!mounted) {
            return;
          }
          setState(() {
            if (_threadsGeneration == startGeneration) {
              _threads = loadedThreads;
            }
          });
        } catch (error) {
          debugPrint('Wakil MainWorkspaceScreen hydrate warning: $error');
          _showFeedbackSnackBar(
            _tr(
              'Unable to load legal conversations.',
              'कानुनी कुराकानी लोड गर्न सकिएन।',
            ),
            isError: true,
          );
        }
      }(),
    ]);
  }

  Future<void> _refreshThreads() async {
    final refreshGeneration = ++_threadsGeneration;
    try {
      final loaded = await _chatService.loadThreads(_effectiveUserId);
      if (!mounted || _threadsGeneration != refreshGeneration) {
        return;
      }
      setState(() {
        final loadedIds = loaded.map((t) => t.id).toSet();
        final activeOptimistic = <ChatThread>[
          for (final turn in _inFlightTurns.values)
            if (!turn.isTemporary && !loadedIds.contains(turn.threadId))
              ChatThread(
                id: turn.threadId,
                userId: _effectiveUserId,
                title: ChatHistoryService.clampTitle(
                  turn.userMessage.content,
                  language: _language,
                ),
                lastMessage: ChatHistoryService.clampLastMessage(
                  turn.userMessage.content,
                ),
                pinned: false,
                language: _language,
                createdAt: turn.userMessage.createdAt,
                updatedAt: turn.userMessage.createdAt,
              ),
        ];
        _threads = activeOptimistic.isEmpty
            ? loaded
            : <ChatThread>[...activeOptimistic, ...loaded];
      });
    } catch (error) {
      debugPrint('Wakil refresh threads warning: $error');
      _showFeedbackSnackBar(
        _tr(
          'Unable to refresh conversations.',
          'कुराकानी सूची अद्यावधिक गर्न सकिएन।',
        ),
        isError: true,
      );
    }
  }

  void _onBackendChanged() {
    final currentCount = _backendService.messages.length;
    final tail = _backendService.messages.isEmpty
        ? null
        : _backendService.messages.last;
    final currentTailLength = tail?.content.length ?? 0;
    final currentTailThinkingLength = tail?.thinking.length ?? 0;
    final currentTailToolStepCount = tail?.toolSteps.length ?? 0;
    final currentSending = _backendService.isSending;
    final isStreamingTailGrowth =
        currentCount == _lastMessageCount &&
        currentCount > 0 &&
        (currentTailLength > _lastTailContentLength ||
            currentTailThinkingLength > _lastTailThinkingLength ||
            currentTailToolStepCount > _lastTailToolStepCount) &&
        _isNearChatBottom();
    final shouldScroll =
        currentCount > _lastMessageCount ||
        (currentSending && !_lastIsSending) ||
        isStreamingTailGrowth;

    if (_usesExternalPromptBackend && currentCount != _lastMessageCount) {
      unawaited(_refreshRecentSessions());
    }

    _lastMessageCount = currentCount;
    _lastTailContentLength = currentTailLength;
    _lastTailThinkingLength = currentTailThinkingLength;
    _lastTailToolStepCount = currentTailToolStepCount;
    _lastIsSending = currentSending;

    if (mounted) {
      setState(() {});
      if (shouldScroll) {
        _scrollChatToBottom();
      }
    }
  }

  bool _isNearChatBottom() {
    if (!_chatScrollController.hasClients) {
      return true;
    }
    final position = _chatScrollController.position;
    return (position.maxScrollExtent - position.pixels) <= 120.0;
  }

  _InFlightTurn _beginInFlightTurn({
    required String query,
    required String sender,
    required String language,
  }) {
    final isTemp = _isTemporaryChat;
    final currentId = _activeThreadId?.trim();
    final wasNewThread = currentId == null || currentId.isEmpty;
    final targetThreadId = wasNewThread
        ? (isTemp
              ? 'temp_${DateTime.now().microsecondsSinceEpoch}'
              : _chatService.generateChatId())
        : currentId;
    final now = DateTime.now().toUtc();
    final turn = _InFlightTurn(
      threadId: targetThreadId,
      isTemporary: isTemp,
      startedAt: DateTime.now(),
      userMessage: ChatMessage(
        id: 'pending_u_${now.microsecondsSinceEpoch}',
        userId: _effectiveUserId,
        chatId: targetThreadId,
        sender: sender,
        content: query,
        citations: const <String>[],
        hasCanvasDoc: false,
        canvasDocId: '',
        flagged: false,
        createdAt: now,
      ),
      assistantMessage: ChatMessage(
        id: 'pending_a_${now.microsecondsSinceEpoch + 1}',
        userId: _effectiveUserId,
        chatId: targetThreadId,
        sender: 'ASSISTANT',
        content: '',
        citations: const <String>[],
        hasCanvasDoc: false,
        canvasDocId: '',
        flagged: false,
        isStreaming: true,
        createdAt: now.add(const Duration(milliseconds: 1)),
      ),
    );
    if (mounted) {
      setState(() {
        _inFlightTurns[targetThreadId] = turn;
        if (wasNewThread) {
          _activeThreadId = targetThreadId;
        }
        if (!isTemp && wasNewThread) {
          final optimisticThread = ChatThread(
            id: targetThreadId,
            userId: _effectiveUserId,
            title: ChatHistoryService.clampTitle(query, language: language),
            lastMessage: ChatHistoryService.clampLastMessage(query),
            pinned: false,
            language: language,
            createdAt: now,
            updatedAt: now,
          );
          _threads = <ChatThread>[
            optimisticThread,
            ..._threads.where((t) => t.id != targetThreadId),
          ];
        }
      });
      _scrollChatToBottom(immediate: true);
    } else {
      _inFlightTurns[targetThreadId] = turn;
    }
    if (!isTemp) {
      unawaited(
        _chatService.ensureThread(
          _effectiveUserId,
          threadId: targetThreadId,
          initialTitle: query,
          lastMessage: query,
          language: language,
        ),
      );
    }
    return turn;
  }

  Stream<PromptStreamEvent> _bridgePromptStreamTransport(
    String query,
    String language,
    PromptInputModality modality,
    List<PromptMessageRecord> history,
  ) async* {
    final effectiveLang = (_isNepali || language == 'NP') ? 'NP' : 'EN';
    final sender = modality == PromptInputModality.liveVoice ? 'VOICE' : 'USER';
    final priorHistory = List<ChatMessage>.from(_messages);
    final turn = _beginInFlightTurn(
      query: query,
      sender: sender,
      language: effectiveLang,
    );
    final targetThreadId = turn.threadId;

    _chatService.activeMemoryUserId = _effectiveUserId;
    _chatService.activeMemoryChatId = turn.isTemporary ? null : targetThreadId;
    _chatService.activeTemporaryChat = turn.isTemporary;

    final answerBuf = StringBuffer();
    final thinkingBuf = StringBuffer();
    final toolSteps = <String>[];
    var citations = const <String>[];
    var citationDetails = const <StatuteCitationDetail>[];
    var nkpPrecedents = const <NkpPrecedentItem>[];
    var usedRag = false;
    var usedNkp = false;
    var resolvedLang = effectiveLang;
    PromptRagReply? doneReply;
    var emittedContentOrThinking = false;

    try {
      await for (final event in _chatService.streamBackendChat(
        query: query,
        history: priorHistory,
        language: effectiveLang,
      )) {
        var changed = false;
        if (event.citations != null) {
          citations = event.citations!;
          changed = true;
        }
        if (event.citationDetails != null) {
          citationDetails = event.citationDetails!;
          changed = true;
        }
        if (event.nkpPrecedents != null) {
          nkpPrecedents = event.nkpPrecedents!;
          changed = true;
        }
        if (event.usedRag != null) {
          usedRag = event.usedRag!;
          changed = true;
        }
        if (event.usedNkp != null) {
          usedNkp = event.usedNkp!;
          changed = true;
        }
        if (event.language != null && event.language!.isNotEmpty) {
          resolvedLang = ChatHistoryService.normalizeLanguageCode(
            event.language,
          );
        }
        if (event.toolSteps != null) {
          for (final step in event.toolSteps!) {
            final clean = step.trim();
            if (clean.isNotEmpty && !toolSteps.contains(clean)) {
              toolSteps.add(clean);
              changed = true;
            }
          }
        }
        if (event.thinkingDelta != null && event.thinkingDelta!.isNotEmpty) {
          emittedContentOrThinking = true;
          if (event.thinkingKind == 'step') {
            final clean = event.thinkingDelta!.trim();
            if (clean.isNotEmpty && !toolSteps.contains(clean)) {
              toolSteps.add(clean);
            }
          } else {
            thinkingBuf.write(event.thinkingDelta);
          }
          changed = true;
        }
        if (event.tokenDelta != null && event.tokenDelta!.isNotEmpty) {
          emittedContentOrThinking = true;
          answerBuf.write(event.tokenDelta);
          changed = true;
        }
        if (event.finalReply != null) {
          doneReply = event.finalReply;
        } else {
          if (changed && mounted) {
            final isViewingTarget = _activeThreadId == targetThreadId;
            final shouldAutoScroll = isViewingTarget && _isNearChatBottom();
            setState(() {
              turn.assistantMessage = turn.assistantMessage.copyWith(
                content: answerBuf.toString(),
                citations: citations,
                citationDetails: citationDetails,
                nkpPrecedents: nkpPrecedents,
                usedRag: usedRag,
                usedNkp: usedNkp,
                thinking: thinkingBuf.toString(),
                toolSteps: List<String>.from(toolSteps),
                isStreaming: true,
              );
            });
            if (shouldAutoScroll) {
              _scrollChatToBottom();
            }
          }
          yield event;
        }
      }
    } catch (error) {
      if (!emittedContentOrThinking && answerBuf.isEmpty) {
        debugPrint(
          'Wakil SSE stream unavailable ($error); falling back to HTTP /api/v1/chat.',
        );
        final fallback = await _bridgePromptTransport(
          query,
          language,
          modality,
          history,
          existingTurn: turn,
          priorHistoryOverride: priorHistory,
        );
        yield PromptStreamEvent(finalReply: fallback);
        return;
      }
      if (mounted) {
        setState(() {
          if (identical(_inFlightTurns[targetThreadId], turn)) {
            _inFlightTurns.remove(targetThreadId);
          }
        });
      }
      rethrow;
    }

    final finalAnswer = (doneReply?.answer.trim().isNotEmpty == true)
        ? doneReply!.answer
        : answerBuf.toString();
    if (finalAnswer.trim().isEmpty) {
      final fallback = await _bridgePromptTransport(
        query,
        language,
        modality,
        history,
        existingTurn: turn,
        priorHistoryOverride: priorHistory,
      );
      yield PromptStreamEvent(finalReply: fallback);
      return;
    }

    final finalCitations = doneReply != null && doneReply.citations.isNotEmpty
        ? doneReply.citations
        : citations;
    final finalDetails =
        doneReply != null && doneReply.citationDetails.isNotEmpty
        ? doneReply.citationDetails
        : citationDetails;
    final finalNkp = doneReply != null && doneReply.nkpPrecedents.isNotEmpty
        ? doneReply.nkpPrecedents
        : nkpPrecedents;
    final finalThinking = (doneReply?.thinking.trim().isNotEmpty == true)
        ? doneReply!.thinking.trim()
        : thinkingBuf.toString().trim();
    final finalSteps = doneReply != null && doneReply.toolSteps.isNotEmpty
        ? doneReply.toolSteps
        : toolSteps;
    final finalUsedRag =
        (doneReply?.usedRag ?? usedRag) && finalCitations.isNotEmpty;
    final finalUsedNkp = (doneReply?.usedNkp ?? usedNkp) && finalNkp.isNotEmpty;
    final finalLang = doneReply?.language ?? resolvedLang;
    final finalTakeaways = doneReply?.takeaways;

    if (turn.isTemporary) {
      final now = DateTime.now().toUtc();
      final tempUser = ChatMessage(
        id: 'temp_u_${now.microsecondsSinceEpoch}',
        userId: _effectiveUserId,
        chatId: targetThreadId,
        sender: sender,
        content: query,
        citations: const <String>[],
        hasCanvasDoc: false,
        canvasDocId: '',
        flagged: false,
        createdAt: now,
      );
      final tempAssistant = ChatMessage(
        id: 'temp_a_${now.microsecondsSinceEpoch + 1}',
        userId: _effectiveUserId,
        chatId: targetThreadId,
        sender: 'ASSISTANT',
        content: finalAnswer,
        citations: finalCitations,
        citationDetails: finalDetails,
        takeaways: finalTakeaways,
        thinking: finalThinking,
        toolSteps: finalSteps,
        usedRag: finalUsedRag,
        usedNkp: finalUsedNkp,
        nkpPrecedents: finalNkp,
        hasCanvasDoc: false,
        canvasDocId: '',
        flagged: false,
        createdAt: now.add(const Duration(milliseconds: 1)),
      );
      if (mounted) {
        final isViewingTarget = _activeThreadId == targetThreadId;
        setState(() {
          if (identical(_inFlightTurns[targetThreadId], turn)) {
            _inFlightTurns.remove(targetThreadId);
          }
          if (isViewingTarget) {
            _messages = <ChatMessage>[..._messages, tempUser, tempAssistant];
          }
        });
        if (isViewingTarget) {
          _scrollChatToBottom();
        }
      }
      yield PromptStreamEvent(
        finalReply: PromptRagReply(
          answer: finalAnswer,
          language: finalLang,
          citations: finalCitations,
          takeaways: tempAssistant.takeaways,
          citationDetails: finalDetails,
          provider: doneReply?.provider ?? 'fastapi-rag-stream',
          model: doneReply?.model ?? '',
          usedRag: finalUsedRag,
          usedWebSearch: doneReply?.usedWebSearch ?? false,
          usedNkp: finalUsedNkp,
          nkpPrecedents: finalNkp,
          thinking: finalThinking,
          toolSteps: finalSteps,
        ),
      );
      return;
    }

    try {
      final result = await _chatService.appendTurn(
        _effectiveUserId,
        targetThreadId,
        query,
        assistantResponse: finalAnswer,
        citations: finalCitations,
        takeaways: finalTakeaways,
        citationDetails: finalDetails,
        thinking: finalThinking,
        toolSteps: finalSteps,
        usedRag: finalUsedRag,
        usedNkp: finalUsedNkp,
        nkpPrecedents: finalNkp,
        sender: sender,
        language: finalLang,
      );
      final persistedMessages = await _chatService.loadMessages(
        _effectiveUserId,
        targetThreadId,
      );
      final updatedThreads = await _chatService.loadThreads(_effectiveUserId);
      if (mounted) {
        final isViewingTarget = _activeThreadId == targetThreadId;
        setState(() {
          if (identical(_inFlightTurns[targetThreadId], turn)) {
            _inFlightTurns.remove(targetThreadId);
          }
          _threads = updatedThreads;
          if (isViewingTarget) {
            _messages = persistedMessages;
          }
        });
        if (isViewingTarget) {
          _scrollChatToBottom();
        }
      }

      yield PromptStreamEvent(
        finalReply: PromptRagReply(
          answer: result.assistantMessage.content,
          language: result.thread.language,
          citations: result.assistantMessage.citations,
          takeaways: result.assistantMessage.takeaways,
          citationDetails: result.assistantMessage.citationDetails,
          provider: doneReply?.provider ?? 'fastapi-rag-stream',
          model: doneReply?.model ?? '',
          usedRag: result.assistantMessage.usedRag,
          usedWebSearch: doneReply?.usedWebSearch ?? false,
          usedNkp: result.assistantMessage.usedNkp,
          nkpPrecedents: result.assistantMessage.nkpPrecedents,
          thinking: result.assistantMessage.thinking,
          toolSteps: result.assistantMessage.toolSteps,
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          if (identical(_inFlightTurns[targetThreadId], turn)) {
            _inFlightTurns.remove(targetThreadId);
          }
        });
      }
      rethrow;
    }
  }

  Future<PromptRagReply> _bridgePromptTransport(
    String query,
    String language,
    PromptInputModality modality,
    List<PromptMessageRecord> history, {
    _InFlightTurn? existingTurn,
    List<ChatMessage>? priorHistoryOverride,
  }) async {
    final effectiveLang = (_isNepali || language == 'NP') ? 'NP' : 'EN';
    final sender = modality == PromptInputModality.liveVoice ? 'VOICE' : 'USER';
    final turn = existingTurn ??
        _beginInFlightTurn(
          query: query,
          sender: sender,
          language: effectiveLang,
        );
    final targetThreadId = turn.threadId;

    try {
      _chatService.activeMemoryUserId = _effectiveUserId;
      _chatService.activeMemoryChatId = turn.isTemporary ? null : targetThreadId;
      _chatService.activeTemporaryChat = turn.isTemporary;

      if (turn.isTemporary) {
        final tempReply = await _chatService.appendTurn(
          _effectiveUserId,
          targetThreadId,
          query,
          sender: sender,
          language: effectiveLang,
        );
        final tempUser = ChatMessage(
          id: 'temp_u_${DateTime.now().microsecondsSinceEpoch}',
          userId: _effectiveUserId,
          chatId: targetThreadId,
          sender: sender,
          content: query,
          citations: const <String>[],
          hasCanvasDoc: false,
          canvasDocId: '',
          flagged: false,
          createdAt: DateTime.now(),
        );
        if (mounted) {
          final isViewingTarget = _activeThreadId == targetThreadId;
          setState(() {
            if (identical(_inFlightTurns[targetThreadId], turn)) {
              _inFlightTurns.remove(targetThreadId);
            }
            if (isViewingTarget) {
              _messages = <ChatMessage>[
                ...(priorHistoryOverride ?? _messages),
                tempUser,
                tempReply.assistantMessage,
              ];
            }
          });
          if (isViewingTarget) {
            _scrollChatToBottom();
          }
        }
        return PromptRagReply(
          answer: tempReply.assistantMessage.content,
          language: tempReply.thread.language,
          citations: tempReply.assistantMessage.citations,
          takeaways: tempReply.assistantMessage.takeaways,
          citationDetails: tempReply.assistantMessage.citationDetails,
          thinking: tempReply.assistantMessage.thinking,
          toolSteps: tempReply.assistantMessage.toolSteps,
          usedRag: tempReply.assistantMessage.usedRag,
          usedNkp: tempReply.assistantMessage.usedNkp,
          nkpPrecedents: tempReply.assistantMessage.nkpPrecedents,
        );
      }

      final result = await _chatService.appendTurn(
        _effectiveUserId,
        targetThreadId,
        query,
        sender: sender,
        language: effectiveLang,
      );
      final persistedMessages = await _chatService.loadMessages(
        _effectiveUserId,
        targetThreadId,
      );
      final updatedThreads = await _chatService.loadThreads(_effectiveUserId);

      if (mounted) {
        final isViewingTarget = _activeThreadId == targetThreadId;
        setState(() {
          if (identical(_inFlightTurns[targetThreadId], turn)) {
            _inFlightTurns.remove(targetThreadId);
          }
          _threads = updatedThreads;
          if (isViewingTarget) {
            _messages = persistedMessages;
          }
        });
        if (isViewingTarget) {
          _scrollChatToBottom();
        }
      }

      return PromptRagReply(
        answer: result.assistantMessage.content,
        language: result.thread.language,
        citations: result.assistantMessage.citations,
        takeaways: result.assistantMessage.takeaways,
        citationDetails: result.assistantMessage.citationDetails,
        thinking: result.assistantMessage.thinking,
        toolSteps: result.assistantMessage.toolSteps,
        usedRag: result.assistantMessage.usedRag,
        usedNkp: result.assistantMessage.usedNkp,
        nkpPrecedents: result.assistantMessage.nkpPrecedents,
      );
    } catch (error) {
      if (mounted) {
        setState(() {
          if (identical(_inFlightTurns[targetThreadId], turn)) {
            _inFlightTurns.remove(targetThreadId);
          }
        });
      }
      rethrow;
    }
  }

  void _scrollChatToBottom({bool immediate = false}) {
    if (immediate) {
      _chatScrollTimer?.cancel();
      _chatScrollTimer = null;
      _runChatScrollToBottom();
      return;
    }
    if (_chatScrollTimer?.isActive ?? false) return;
    _chatScrollTimer = Timer(const Duration(milliseconds: 90), () {
      _chatScrollTimer = null;
      _runChatScrollToBottom();
    });
  }

  void _runChatScrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_chatScrollController.hasClients) {
        return;
      }
      final maxExtent = _chatScrollController.position.maxScrollExtent;
      final delta = (maxExtent - _chatScrollController.offset).abs();
      if (delta <= 1.5) return;
      _chatScrollController.animateTo(
        maxExtent,
        duration: Duration(milliseconds: delta > 300 ? 280 : 210),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _populatePrompt(String prompt) {
    _queryController
      ..text = prompt
      ..selection = TextSelection.collapsed(offset: prompt.length);
    _queryFocusNode.requestFocus();
    unawaited(_backendService.populateFromStarter(prompt));
  }

  void _startNewLegalInquiry({bool closeDrawer = true}) {
    setState(() {
      _activeThreadId = null;
      _messages = const <ChatMessage>[];
      _queryController.clear();
    });
    unawaited(
      _backendService.startNewConversation().then((_) {
        if (_usesExternalPromptBackend) {
          return _refreshRecentSessions();
        }
        return null;
      }),
    );
    if (closeDrawer) {
      _closeDrawerSafely();
    } else {
      _queryFocusNode.requestFocus();
    }
  }

  Future<void> _selectThread(ChatThread thread) async {
    _closeDrawerSafely();
    try {
      final loadedMessages = await _chatService.loadMessages(
        _effectiveUserId,
        thread.id,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _activeThreadId = thread.id;
        _messages = loadedMessages;
      });
      _scrollChatToBottom(immediate: true);
    } catch (error) {
      debugPrint('Wakil select thread warning: $error');
      _showFeedbackSnackBar(
        _tr('Unable to load this conversation.', 'यो कुराकानी लोड गर्न सकिएन।'),
        isError: true,
      );
    }
  }

  Future<void> _selectExternalSession(String sessionId) async {
    _closeDrawerSafely();
    try {
      await _backendService.loadSession(sessionId);
    } catch (error) {
      debugPrint('Wakil load session warning: $error');
      _showFeedbackSnackBar(
        _tr('Unable to load this conversation.', 'यो कुराकानी लोड गर्न सकिएन।'),
        isError: true,
      );
    }
  }

  Future<void> _handleThreadMenuAction(ChatThread thread, String action) async {
    switch (action) {
      case 'pin':
        try {
          await _chatService.togglePin(_effectiveUserId, thread.id);
          await _refreshThreads();
        } catch (error) {
          debugPrint('Wakil toggle pin warning: $error');
          _showFeedbackSnackBar(
            _tr(
              'Could not update pin status.',
              'पिन स्थिति अद्यावधिक गर्न सकिएन।',
            ),
            isError: true,
          );
        }
        break;
      case 'rename':
        await _showRenameDialog(thread);
        break;
      case 'delete':
        try {
          await _chatService.deleteThread(_effectiveUserId, thread.id);
          if (!mounted) {
            return;
          }
          _inFlightTurns.remove(thread.id);
          if (_activeThreadId == thread.id) {
            setState(() {
              _activeThreadId = null;
              _messages = const <ChatMessage>[];
            });
          }
          await _refreshThreads();
        } catch (error) {
          debugPrint('Wakil delete thread warning: $error');
          _showFeedbackSnackBar(
            _tr('Could not delete conversation.', 'कुराकानी मेटाउन सकिएन।'),
            isError: true,
          );
        }
        break;
    }
  }

  Future<void> _showRenameDialog(ChatThread thread) async {
    final newTitle = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _RenameThreadDialog(
        initialTitle: thread.title,
        titleText: _tr('Rename Conversation', 'कुराकानीको नाम बदल्नुहोस्'),
        hintText: _tr(
          'Enter conversation title',
          'कुराकानीको शीर्षक लेख्नुहोस्',
        ),
        emptyErrorText: _tr('Please enter a title', 'कृपया शीर्षक लेख्नुहोस्'),
        cancelText: _tr('Cancel', 'रद्द गर्नुहोस्'),
        saveText: _tr('Save', 'सुरक्षित गर्नुहोस्'),
      ),
    );
    if (newTitle == null || newTitle.trim().isEmpty) {
      return;
    }
    try {
      await _chatService.renameThread(
        _effectiveUserId,
        thread.id,
        newTitle.trim(),
      );
      await _refreshThreads();
    } catch (error) {
      debugPrint('Wakil rename thread warning: $error');
      _showFeedbackSnackBar(
        _tr('Could not rename conversation.', 'कुराकानीको नाम बदल्न सकिएन।'),
        isError: true,
      );
    }
  }

  Future<void> _switchLanguage(String languageCode) async {
    final normalized = ChatHistoryService.normalizeLanguageCode(languageCode);
    _hasUserLanguageChange = true;
    if (normalized == _language) {
      _backendService.setPreferredLanguage(normalized);
      return;
    }
    setState(() {
      _language = normalized;
    });
    _backendService.setPreferredLanguage(normalized);
    widget.onLanguageChanged?.call(normalized);
    unawaited(
      _dictationService.setLocale(
        DictationLocale.fromCode(normalized),
        userIdentifier: _effectiveUserId,
      ),
    );
    try {
      await _chatService.savePreferredLanguage(_effectiveUserId, normalized);
    } catch (error) {
      debugPrint('Wakil save language warning: $error');
      _showFeedbackSnackBar(
        _tr(
          'Could not save language preference.',
          'भाषा छनोट सुरक्षित गर्न सकिएन।',
        ),
        isError: true,
      );
    }
  }

  List<ChatThread> _filteredThreads({required bool pinned}) {
    final query = _drawerSearchQuery.trim().toLowerCase();
    return _threads.where((thread) {
      if (thread.pinned != pinned) {
        return false;
      }
      if (query.isEmpty) {
        return true;
      }
      return thread.title.toLowerCase().contains(query) ||
          thread.lastMessage.toLowerCase().contains(query);
    }).toList();
  }

  List<PromptChatSessionRecord> _filteredSessions({required bool pinned}) {
    final query = _drawerSearchQuery.trim().toLowerCase();
    return _recentSessions.where((session) {
      if (session.pinned != pinned) {
        return false;
      }
      if (query.isEmpty) {
        return true;
      }
      return session.title.toLowerCase().contains(query) ||
          session.lastMessage.toLowerCase().contains(query);
    }).toList();
  }

  ChatThread? get _activeThread {
    if (_activeThreadId == null) {
      return null;
    }
    for (final thread in _threads) {
      if (thread.id == _activeThreadId) {
        return thread;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final activeInFlight = _activeThreadId == null
        ? null
        : _inFlightTurns[_activeThreadId!];
    final hasActiveConversation = _usesExternalPromptBackend
        ? (_backendService.hasMessages || _backendService.isSending)
        : (_messages.isNotEmpty || activeInFlight != null);

    return Scaffold(
      key: const Key('citizen_workspace_screen'),
      backgroundColor: AppColors.surfacePure,
      drawerScrimColor: Colors.black.withValues(alpha: 0.24),
      drawerEdgeDragWidth: 24.0,
      onDrawerChanged: (isOpened) {
        if (isOpened) {
          _queryFocusNode.unfocus();
          if (_usesExternalPromptBackend) {
            unawaited(_refreshRecentSessions());
          } else {
            unawaited(_refreshThreads());
          }
        }
      },
      drawer: _buildWorkspaceDrawer(),
      body: Builder(
        builder: (scaffoldContext) {
          _scaffoldBodyContext = scaffoldContext;
          return SafeArea(
            child: Column(
              children: [
                _buildFrostedHeader(scaffoldContext),
                AnimatedSize(
                  duration: const Duration(milliseconds: 240),
                  curve: Curves.easeOutCubic,
                  child: _isTemporaryChat
                      ? Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            _tr(
                              'Temporary chat · Not saved to history or memory',
                              'अस्थायी च्याट · इतिहास वा मेमोरीमा सुरक्षित हुँदैन',
                            ),
                            key: const Key('temporary_chat_banner'),
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: AppColors.textMuted,
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onHorizontalDragStart: (_) {
                      _drawerDragDx = 0;
                    },
                    onHorizontalDragUpdate: (details) {
                      _drawerDragDx += details.delta.dx;
                    },
                    onHorizontalDragEnd: (details) {
                      final vx = details.primaryVelocity ?? 0;
                      final shouldOpen =
                          _drawerDragDx > 56 ||
                          (vx > 380 && _drawerDragDx > 20);
                      _drawerDragDx = 0;
                      if (shouldOpen) {
                        final ctx = _scaffoldBodyContext;
                        if (ctx != null && ctx.mounted) {
                          final scaffold = Scaffold.maybeOf(ctx);
                          if (scaffold != null && !scaffold.isDrawerOpen) {
                            scaffold.openDrawer();
                          }
                        }
                      }
                    },
                    onHorizontalDragCancel: () {
                      _drawerDragDx = 0;
                    },
                    child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 340),
                    reverseDuration: const Duration(milliseconds: 220),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    layoutBuilder: (currentChild, previousChildren) {
                      return Stack(
                        alignment: Alignment.topCenter,
                        children: <Widget>[
                          ...previousChildren,
                          ?currentChild,
                        ],
                      );
                    },
                    transitionBuilder: (child, animation) {
                      final fade = CurvedAnimation(
                        parent: animation,
                        curve: Curves.easeOut,
                      );
                      final scale = Tween<double>(
                        begin: 0.975,
                        end: 1.0,
                      ).animate(
                        CurvedAnimation(
                          parent: animation,
                          curve: Curves.easeOutCubic,
                        ),
                      );
                      final slide = Tween<Offset>(
                        begin: const Offset(0, 0.03),
                        end: Offset.zero,
                      ).animate(
                        CurvedAnimation(
                          parent: animation,
                          curve: Curves.easeOutCubic,
                        ),
                      );
                      return FadeTransition(
                        opacity: fade,
                        child: SlideTransition(
                          position: slide,
                          child: ScaleTransition(scale: scale, child: child),
                        ),
                      );
                    },
                    child: KeyedSubtree(
                      key: ValueKey<bool>(hasActiveConversation),
                      child: hasActiveConversation
                          ? _buildActiveConversationView()
                          : _buildEmptyStarterView(),
                    ),
                  ),
                ),
                ),
                if (_memoryService.lastEvent != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                    child: Container(
                      key: const Key('memory_updated_pill'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceLow,
                        borderRadius: BorderRadius.circular(9999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.auto_awesome_outlined,
                            size: 13,
                            color: AppColors.textSecondary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _tr('Memory updated', 'मेमोरी अद्यावधिक'),
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: () =>
                                unawaited(_memoryService.undoLastEvent()),
                            child: Text(
                              _tr('Undo', 'पूर्ववत'),
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          GestureDetector(
                            onTap: _memoryService.dismissLastEvent,
                            child: const Icon(
                              Icons.close_rounded,
                              size: 14,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (_isExtractingDocument || _isGeneratingCanvas)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceLow,
                        borderRadius: BorderRadius.circular(9999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _isGeneratingCanvas
                                ? _tr(
                                    'Drafting document in Canvas…',
                                    'क्यान्भासमा कागजात तयार हुँदै…',
                                  )
                                : _tr(
                                    'Extracting document with Gemini…',
                                    'कागजातबाट पाठ निकालिँदै…',
                                  ),
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                FloatingPromptBar(
                  key: _promptBarKey,
                  controller: _queryController,
                  focusNode: _queryFocusNode,
                  backendService: _backendService,
                  dictationService: _dictationService,
                  preferredLanguage: _language,
                  userId: _effectiveUserId,
                  chatId: _activeThreadId,
                  temporaryChat: _isTemporaryChat,
                  onLiveTurnCompleted: _handleLiveTurnCompleted,
                  onLiveTurnCompletedWithMeta: _handleLiveTurnCompletedWithMeta,
                  onOpenLiveCanvasDoc: (data) =>
                      unawaited(_handleToolCanvasDoc(data, fromLive: false)),
                  chatHistoryProvider: _buildLiveHistorySnapshot,
                  onCreateDocument: () =>
                      unawaited(_openCreateCanvasDialog()),
                  onExtractAttachment: (att) =>
                      unawaited(_handleExtractAttachment(att)),
                  onAttachmentsChanged: (List<LiveAttachment> items) {
                    _chatService.pendingAttachments = items
                        .map(
                          (a) => <String, String>{
                            'name': a.name,
                            'mime_type': a.mimeType,
                            'data': a.base64Data,
                          },
                        )
                        .toList(growable: false);
                  },
                  onMemoryEvent: (ev) =>
                      _memoryService.recordExternalMemoryEvent(ev),
                  onCanvasDoc: (data) =>
                      unawaited(_handleToolCanvasDoc(data, fromLive: true)),
                  onSubmit: () {
                    _chatService.pendingAttachments =
                        const <Map<String, String>>[];
                    _scrollChatToBottom();
                    if (!_isTemporaryChat) {
                      unawaited(
                        _memoryService.refreshSuggestions(language: _language),
                      );
                    }
                  },
                  hintText: _tr('Ask Wakil...', 'वकिललाई सोध्नुहोस्...'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildEmptyStarterView() {
    // Seamless pure white surface eliminates the thin seam above the prompt bar / video preview.
    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxHeight < 420;
        final minBodyHeight = (constraints.maxHeight - 24).clamp(
          0.0,
          double.infinity,
        );
        return ColoredBox(
          color: AppColors.surfacePure,
          child: SingleChildScrollView(
            key: const Key('empty_starter_scroll_view'),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 480,
                  minHeight: minBodyHeight,
                ),
                child: Column(
                  mainAxisAlignment: isCompact
                      ? MainAxisAlignment.center
                      : MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isCompact) const SizedBox(height: 12),
                    FadeSlideIn(child: _buildHeroSection()),
                    const SizedBox(height: 24),
                    FadeSlideIn(
                      delay: const Duration(milliseconds: 100),
                      child: _buildSuggestedTopicsSection(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildActiveConversationView() {
    final isSending = _backendService.isSending;
    final streamingAssistants = _backendService.messages.where(
      (msg) => msg.sender == 'ASSISTANT' && msg.isStreaming,
    );
    final hasStreamingAssistant = streamingAssistants.isNotEmpty;
    final activeInFlight = _activeThreadId == null
        ? null
        : _inFlightTurns[_activeThreadId!];

    final List<Widget> threadItems;
    if (_usesExternalPromptBackend) {
      final msgs = _backendService.messages;
      threadItems = [
        for (var i = 0; i < msgs.length; i++)
          _buildPromptMessageBubble(
            msgs[i],
            hasLaterUserMessage: msgs
                .skip(i + 1)
                .any((m) => m.sender != 'ASSISTANT'),
          ),
        if (isSending && !hasStreamingAssistant)
          _buildAssistantLoadingBubble(),
      ];
    } else {
      threadItems = [
        for (var i = 0; i < _messages.length; i++)
          _buildChatMessageBubble(
            _messages[i],
            hasLaterUserMessage:
                activeInFlight != null ||
                _messages.skip(i + 1).any((m) => m.sender != 'ASSISTANT'),
          ),
        if (activeInFlight != null) ...[
          _buildChatMessageBubble(activeInFlight.userMessage),
          _buildChatMessageBubble(
            activeInFlight.assistantMessage,
            startedAtOverride: activeInFlight.startedAt,
          ),
        ],
      ];
    }

    // Clean Gemini active thread view: NO redundant double headers or static badges.
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: KeyedSubtree(
          key: const Key('chat_thread_list'),
          child: ListView.separated(
            key: const Key('us17_conversation_thread'),
            controller: _chatScrollController,
            scrollCacheExtent: const ScrollCacheExtent.pixels(2400),
            keyboardDismissBehavior:
                ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            itemCount: threadItems.length,
            separatorBuilder: (_, _) => const SizedBox(height: 16),
            itemBuilder: (context, index) => threadItems[index],
          ),
        ),
      ),
    );
  }

  Widget _buildPromptMessageBubble(
    PromptMessageRecord message, {
    bool hasLaterUserMessage = false,
  }) {
    if (message.sender == 'ASSISTANT') {
      return _buildAssistantBubble(
        bubbleKey: ValueKey<String>('us17_assistant_message_${message.id}'),
        messageId: message.id,
        content: message.content,
        citations: message.citations,
        feedback: message.feedback ?? (message.flagged ? 'down' : null),
        isStreaming: message.isStreaming,
        explicitTakeaways: message.takeaways,
        citationDetails: message.citationDetails,
        thinking: message.thinking,
        toolSteps: message.toolSteps,
        usedRag: message.usedRag,
        usedNkp: message.usedNkp,
        nkpPrecedents: message.nkpPrecedents,
        hasCanvasDoc: message.hasCanvasDoc,
        canvasDocId: message.canvasDocId,
        hasLaterUserMessage: hasLaterUserMessage,
      );
    }
    final isVoice =
        message.sender == 'VOICE' ||
        message.modality == PromptInputModality.liveVoice;
    final isDictation = message.modality == PromptInputModality.voiceDictation;
    return _buildUserBubble(
      bubbleKey: ValueKey<String>('us17_user_message_${message.id}'),
      content: message.content,
      isVoice: isVoice,
      isDictation: isDictation,
    );
  }

  Widget _buildChatMessageBubble(
    ChatMessage message, {
    DateTime? startedAtOverride,
    bool hasLaterUserMessage = false,
  }) {
    if (message.sender == 'ASSISTANT') {
      return _buildAssistantBubble(
        bubbleKey: ValueKey<String>('chat_assistant_message_${message.id}'),
        messageId: message.id,
        content: message.content,
        citations: message.citations,
        feedback: message.feedback ?? (message.flagged ? 'down' : null),
        isStreaming: message.isStreaming,
        explicitTakeaways: message.takeaways,
        citationDetails: message.citationDetails,
        thinking: message.thinking,
        toolSteps: message.toolSteps,
        usedRag: message.usedRag,
        usedNkp: message.usedNkp,
        nkpPrecedents: message.nkpPrecedents,
        hasCanvasDoc: message.hasCanvasDoc,
        canvasDocId: message.canvasDocId,
        startedAtOverride: startedAtOverride,
        hasLaterUserMessage: hasLaterUserMessage,
      );
    }
    return _buildUserBubble(
      bubbleKey: ValueKey<String>('chat_user_message_${message.id}'),
      content: message.content,
      isVoice: message.sender == 'VOICE',
      isDictation: false,
    );
  }

  Widget _buildUserBubble({
    required Key bubbleKey,
    required String content,
    required bool isVoice,
    required bool isDictation,
  }) {
    // Gemini-style soft right-aligned user pill (no heavy black box/shadow).
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 330),
        child: Container(
          key: bubbleKey,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          decoration: BoxDecoration(
            color: AppColors.surfaceLow,
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(22),
              topRight: Radius.circular(22),
              bottomLeft: Radius.circular(22),
              bottomRight: Radius.circular(6),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isVoice || isDictation) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isVoice ? Icons.graphic_eq : Icons.mic,
                      size: 12,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isVoice
                          ? _tr('VOICE', 'आवाज')
                          : _tr('DICTATION', 'डिक्टेसन'),
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
              ],
              Text(
                content,
                style: const TextStyle(
                  fontSize: 15,
                  height: 1.48,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Map<String, String>> _buildLiveHistorySnapshot() {
    if (_messages.isEmpty) {
      return const <Map<String, String>>[];
    }
    final recent = _messages.length > 40
        ? _messages.sublist(_messages.length - 40)
        : _messages;
    final out = <Map<String, String>>[];
    for (final m in recent) {
      final text = m.content.trim();
      if (text.isEmpty) continue;
      final role = m.sender.toUpperCase() == 'ASSISTANT' ? 'assistant' : 'user';
      out.add(<String, String>{'role': role, 'text': text});
    }
    return out;
  }

  Future<void> _handleLiveTurnCompleted(
    String userText,
    String assistantText,
  ) =>
      _handleLiveTurnCompletedWithMeta(
        userText,
        assistantText,
        const LiveTurnMeta(),
      );

  Future<void> _handleLiveTurnCompletedWithMeta(
    String userText,
    String assistantText,
    LiveTurnMeta meta,
  ) async {
    final u = userText.trim();
    final a = assistantText.trim();
    String? linkedDocId;
    if (meta.canvasDocs.isNotEmpty) {
      linkedDocId = (meta.canvasDocs.last['doc_id'] ?? '').toString().trim();
      if (linkedDocId.isEmpty) linkedDocId = null;
    }
    linkedDocId ??= _pendingLiveCanvasDocId;
    final hasCanvas = linkedDocId != null && linkedDocId.isNotEmpty;
    if (hasCanvas) {
      _pendingLiveCanvasDocId = null;
    }
    if (u.isEmpty && a.isEmpty && !hasCanvas && meta.citations.isEmpty) return;
    if (!mounted) return;
    final parsedDetails = parseStatuteCitationDetails(meta.citationDetails);
    final parsedNkp = parseNkpPrecedents(meta.nkpPrecedents);
    final effectiveCitations = <String>[
      ...meta.citations,
      for (final w in meta.webResults)
        if ((w['url'] ?? '').toString().trim().isNotEmpty &&
            !meta.citations.contains((w['title'] ?? w['url']).toString()))
          (w['title'] ?? w['url']).toString().trim(),
    ];
    final effectiveHasRag = meta.usedRag || parsedDetails.isNotEmpty;
    final effectiveHasNkp = meta.usedNkp || parsedNkp.isNotEmpty;
    if (_isTemporaryChat) {
      final now = DateTime.now().toUtc();
      setState(() {
        _messages = <ChatMessage>[
          ..._messages,
          if (u.isNotEmpty)
            ChatMessage(
              id: 'live_u_${now.microsecondsSinceEpoch}',
              userId: _effectiveUserId,
              chatId: 'temp',
              sender: 'VOICE',
              content: u,
              citations: const <String>[],
              hasCanvasDoc: false,
              canvasDocId: '',
              flagged: false,
              createdAt: now,
            ),
          if (a.isNotEmpty || hasCanvas)
            ChatMessage(
              id: 'live_a_${now.microsecondsSinceEpoch + 1}',
              userId: _effectiveUserId,
              chatId: 'temp',
              sender: 'ASSISTANT',
              content: a.isNotEmpty ? a : 'Drafted a document in Canvas.',
              citations: effectiveCitations,
              citationDetails: parsedDetails,
              toolSteps: meta.toolSteps,
              usedRag: effectiveHasRag,
              usedNkp: effectiveHasNkp,
              nkpPrecedents: parsedNkp,
              hasCanvasDoc: hasCanvas,
              canvasDocId: linkedDocId ?? '',
              flagged: false,
              createdAt: now.add(const Duration(milliseconds: 1)),
            ),
        ];
      });
      _scrollChatToBottom();
      return;
    }
    try {
      final result = await _chatService.recordCompletedTurn(
        _effectiveUserId,
        _activeThreadId ?? '',
        userText: u,
        assistantText: a.isNotEmpty ? a : (hasCanvas ? 'Drafted a document in Canvas.' : ''),
        sender: 'VOICE',
        language: _language,
        citations: effectiveCitations,
        citationDetails: parsedDetails,
        toolSteps: meta.toolSteps,
        usedRag: effectiveHasRag,
        usedNkp: effectiveHasNkp,
        nkpPrecedents: parsedNkp,
        hasCanvasDoc: hasCanvas,
        canvasDocId: linkedDocId ?? '',
      );
      if (hasCanvas) {
        final cachedDoc = _canvasDocsCache[linkedDocId];
        if (cachedDoc != null && cachedDoc.chatId != result.thread.id) {
          final updatedDoc = cachedDoc.copyWith(chatId: result.thread.id);
          _canvasDocsCache[updatedDoc.id] = updatedDoc;
          unawaited(_canvasService.saveDocument(_effectiveUserId, updatedDoc));
        }
      }
      final persisted = await _chatService.loadMessages(
        _effectiveUserId,
        result.thread.id,
      );
      final updatedThreads = await _chatService.loadThreads(_effectiveUserId);
      if (!mounted) return;
      setState(() {
        _activeThreadId = result.thread.id;
        _messages = persisted;
        _threads = updatedThreads;
      });
      _scrollChatToBottom();
    } catch (e) {
      debugPrint('Wakil live turn persist warning: $e');
    }
  }

  Future<void> _openSavedCanvasById(String docId) async {
    final cleanId = docId.trim();
    if (cleanId.isEmpty) return;
    var doc = _canvasDocsCache[cleanId];
    doc ??= await _canvasService.getDocument(_effectiveUserId, cleanId);
    if (doc != null) {
      _canvasDocsCache[doc.id] = doc;
      await _openCanvasDocument(doc);
    }
  }

  Future<void> _handleToolCanvasDoc(
    Map<String, dynamic> data, {
    bool fromLive = false,
  }) async {
    if (!mounted) return;
    final content = (data['content_markdown'] ?? '').toString().trim();
    if (content.isEmpty) return;
    final now = DateTime.now().toUtc();
    final title =
        (data['title'] ?? 'Untitled Document').toString().trim().isEmpty
        ? 'Untitled Document'
        : (data['title']).toString().trim();
    final doc = CanvasDocument(
      id: (data['doc_id'] ?? 'doc_${now.microsecondsSinceEpoch}').toString(),
      title: title,
      docType: (data['doc_type'] ?? 'document').toString(),
      language: (data['language'] ?? _language).toString(),
      contentMarkdown: content,
      summary: (data['summary'] ?? '').toString(),
      citations: data['citations'] is List
          ? (data['citations'] as List).map((e) => e.toString()).toList()
          : const <String>[],
      versions: <CanvasVersion>[
        CanvasVersion(
          version: 1,
          title: title,
          contentMarkdown: content,
          note: 'Drafted by Wakil',
          createdAt: now,
        ),
      ],
      chatId: _activeThreadId ?? '',
      updatedAt: now,
    );
    _canvasDocsCache[doc.id] = doc;
    await _canvasService.saveDocument(_effectiveUserId, doc);
    if (!mounted) return;
    if (fromLive) {
      // Keep the Live call open; link the doc into the active turn so the card appears in chat & library.
      _pendingLiveCanvasDocId = doc.id;
      setState(() {});
      return;
    }
    await _openCanvasDocument(doc);
  }

  Future<void> _openCanvasDocument(CanvasDocument doc) async {
    await _canvasService.saveDocument(_effectiveUserId, doc);
    if (!mounted) return;
    await Navigator.of(context).push<CanvasDocument>(
      PageRouteBuilder<CanvasDocument>(
        transitionDuration: const Duration(milliseconds: 260),
        reverseTransitionDuration: const Duration(milliseconds: 210),
        pageBuilder: (_, _, _) => CanvasDocumentScreen(
          initialDocument: doc,
          canvasService: _canvasService,
          userId: _effectiveUserId,
          isNepali: _isNepali,
        ),
        transitionsBuilder: (_, animation, _, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.08),
              end: Offset.zero,
            ).animate(curved),
            child: FadeTransition(opacity: curved, child: child),
          );
        },
      ),
    );
  }

  Future<void> _openOrCreateCanvasFromMessage({
    required String messageId,
    required String title,
    required String docType,
    required String contentMarkdown,
    List<String> citations = const <String>[],
  }) async {
    final docId = ChatHistoryService.sanitizeId('canvas_$messageId');
    final existing = await _canvasService.getDocument(_effectiveUserId, docId);
    if (existing != null) {
      await _openCanvasDocument(existing);
      return;
    }
    final now = DateTime.now().toUtc();
    final created = CanvasDocument(
      id: docId,
      title: title,
      docType: docType,
      language: RegExp(r'[\u0900-\u097F]').hasMatch(contentMarkdown)
          ? 'NP'
          : 'EN',
      contentMarkdown: contentMarkdown,
      citations: citations,
      versions: <CanvasVersion>[
        CanvasVersion(
          version: 1,
          title: title,
          contentMarkdown: contentMarkdown,
          note: 'Initial draft',
          createdAt: now,
        ),
      ],
      chatId: _activeThreadId ?? '',
      updatedAt: now,
    );
    await _openCanvasDocument(created);
  }

  Future<String?> _pickOfficialTemplate({required String docType}) async {
    final searchCtrl = TextEditingController();
    var local = await _canvasService.listTemplates(docType: docType);
    var web = const <Map<String, dynamic>>[];
    var busy = false;
    if (!mounted) {
      searchCtrl.dispose();
      return null;
    }
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfacePure,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.72,
          minChildSize: 0.45,
          maxChildSize: 0.92,
          builder: (_, scrollCtrl) => Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              14,
              16,
              16 + MediaQuery.viewInsetsOf(ctx).bottom,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _tr('Official Nepal Templates', 'आधिकारिक नेपाली ढाँचाहरू'),
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: searchCtrl,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: _tr(
                            'Search local & .gov.np forms…',
                            'स्थानीय र .gov.np ढाँचा खोज्नुहोस्…',
                          ),
                          prefixIcon: const Icon(Icons.search, size: 18),
                        ),
                        onSubmitted: (q) async {
                          final trimmed = q.trim();
                          if (trimmed.isEmpty) return;
                          setSheet(() => busy = true);
                          final found = await _canvasService.searchTemplates(
                            query: trimmed,
                            docType: docType,
                          );
                          setSheet(() {
                            local = found.localTemplates;
                            web = found.webResults;
                            busy = false;
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      onPressed: busy
                          ? null
                          : () async {
                              final trimmed = searchCtrl.text.trim();
                              if (trimmed.isEmpty) return;
                              setSheet(() => busy = true);
                              final found = await _canvasService
                                  .searchTemplates(
                                    query: trimmed,
                                    docType: docType,
                                  );
                              setSheet(() {
                                local = found.localTemplates;
                                web = found.webResults;
                                busy = false;
                              });
                            },
                      icon: busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.arrow_forward_rounded, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: ListView(
                    controller: scrollCtrl,
                    children: [
                      for (final item in local)
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 2,
                          ),
                          leading: Icon(
                            item['is_official_download'] == true
                                ? Icons.verified_outlined
                                : Icons.description_outlined,
                            size: 20,
                            color: AppColors.textPrimary,
                          ),
                          title: Text(
                            (item['title'] ?? 'Template').toString(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          subtitle: Text(
                            '${item['language'] ?? 'EN'} · ${item['authority'] ?? ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          onTap: () => Navigator.of(ctx).pop(
                            'Use official template "${item['title']}" (${item['authority']}) and draft a complete ready-to-sign document.',
                          ),
                        ),
                      if (web.isNotEmpty) ...[
                        const Divider(height: 18),
                        Text(
                          _tr('Live .gov.np Forms (tap to download & use)', '.gov.np बाट डाउनलोड गरी प्रयोग गर्नुहोस्'),
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textSecondary,
                          ),
                        ),
                        for (final item in web)
                          ListTile(
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 2,
                            ),
                            leading: const Icon(
                              Icons.cloud_download_outlined,
                              size: 20,
                              color: AppColors.textPrimary,
                            ),
                            title: Text(
                              (item['title'] ?? '').toString(),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13),
                            ),
                            subtitle: Text(
                              (item['authority'] ?? item['url'] ?? '')
                                  .toString(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 11),
                            ),
                            onTap: busy
                                ? null
                                : () async {
                                    setSheet(() => busy = true);
                                    try {
                                      final downloaded = await _canvasService
                                          .downloadOfficialTemplate(
                                            url: (item['url'] ?? '').toString(),
                                            title: (item['title'] ?? '')
                                                .toString(),
                                            docType:
                                                (item['doc_type'] ?? docType)
                                                    .toString(),
                                            authority: (item['authority'] ?? '')
                                                .toString(),
                                          );
                                      if (ctx.mounted) {
                                        Navigator.of(ctx).pop(
                                          'Use downloaded official template "${downloaded['title'] ?? item['title']}" and customize cleanly for Nepal law.',
                                        );
                                      }
                                    } catch (e) {
                                      setSheet(() => busy = false);
                                      _showFeedbackSnackBar(
                                        e.toString().replaceFirst(
                                          'Exception: ',
                                          '',
                                        ),
                                        isError: true,
                                      );
                                    }
                                  },
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    searchCtrl.dispose();
    return result;
  }

  Future<void> _openCreateCanvasDialog() async {
    final ctrl = TextEditingController();
    var docType = 'agreement';
    final submitted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 20,
          ),
          backgroundColor: AppColors.surfacePure,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: Text(
            _tr('Create in Canvas', 'क्यान्भासमा बनाउनुहोस्'),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final t in const <(String, String)>[
                      ('agreement', 'Agreement'),
                      ('notice', 'Notice'),
                      ('letter', 'Letter'),
                      ('petition', 'Petition'),
                      ('contract', 'Contract'),
                      ('policy', 'Policy'),
                    ])
                      ChoiceChip(
                        label: Text(t.$2, style: const TextStyle(fontSize: 12)),
                        selected: docType == t.$1,
                        onSelected: (_) => setDialogState(() => docType = t.$1),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: ctrl,
                  minLines: 2,
                  maxLines: 4,
                  autofocus: false,
                  decoration: InputDecoration(
                    hintText: _tr(
                      'Describe the document (official Nepal templates apply automatically)…',
                      'कागजातको विवरण लेख्नुहोस् (आधिकारिक ढाँचा स्वतः प्रयोग हुन्छ)…',
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () async {
                      final picked = await _pickOfficialTemplate(
                        docType: docType,
                      );
                      if (picked != null && picked.isNotEmpty) {
                        ctrl.text = picked;
                      }
                    },
                    icon: const Icon(Icons.library_books_outlined, size: 17),
                    label: Text(
                      _tr('Browse official templates', 'आधिकारिक ढाँचाहरू'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(_tr('Cancel', 'रद्द')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.ink,
                shape: const StadiumBorder(),
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(_tr('Draft', 'तयार गर्नुहोस्')),
            ),
          ],
        ),
      ),
    );
    final prompt = ctrl.text.trim();
    ctrl.dispose();
    if (submitted != true || prompt.isEmpty || !mounted) return;
    setState(() => _isGeneratingCanvas = true);
    try {
      final doc = await _canvasService.generateDocument(
        userId: _effectiveUserId,
        prompt: prompt,
        docType: docType,
        language: _language,
        chatId: _activeThreadId ?? '',
      );
      if (!mounted) return;
      setState(() => _isGeneratingCanvas = false);
      final wrapped =
          '${doc.summary}\n\n<canvas-doc title="${doc.title}" type="${doc.docType}">\n${doc.contentMarkdown}\n</canvas-doc>';
      if (!_isTemporaryChat) {
        final turn = await _chatService.recordCompletedTurn(
          _effectiveUserId,
          _activeThreadId ?? '',
          userText: 'Draft $docType: $prompt',
          assistantText: wrapped,
          sender: 'USER',
          language: doc.language,
          citations: doc.citations,
          hasCanvasDoc: true,
          canvasDocId: doc.id,
        );
        final persisted = await _chatService.loadMessages(
          _effectiveUserId,
          turn.thread.id,
        );
        final updatedThreads = await _chatService.loadThreads(_effectiveUserId);
        if (mounted) {
          setState(() {
            _activeThreadId = turn.thread.id;
            _messages = persisted;
            _threads = updatedThreads;
          });
          _scrollChatToBottom();
        }
      }
      await _openCanvasDocument(doc);
    } catch (e) {
      if (mounted) {
        setState(() => _isGeneratingCanvas = false);
        _showFeedbackSnackBar(
          e.toString().replaceFirst('Exception: ', ''),
          isError: true,
        );
      }
    }
  }

  Future<void> _handleExtractAttachment(LiveAttachment attachment) async {
    if (_isExtractingDocument) return;
    setState(() => _isExtractingDocument = true);
    try {
      final res = await _canvasService.extractDocument(
        name: attachment.name,
        mimeType: attachment.mimeType,
        base64Data: attachment.base64Data,
        language: _language,
      );
      final now = DateTime.now().toUtc();
      final doc = CanvasDocument(
        id: 'ext_${now.microsecondsSinceEpoch}',
        title: res.title,
        docType: res.docType,
        language: res.language,
        contentMarkdown: res.extractedMarkdown,
        summary: res.summary,
        versions: <CanvasVersion>[
          CanvasVersion(
            version: 1,
            title: res.title,
            contentMarkdown: res.extractedMarkdown,
            note: res.usedMultimodalOcr
                ? 'Extracted with multimodal OCR'
                : 'Extracted from document',
            createdAt: now,
          ),
        ],
        chatId: _activeThreadId ?? '',
        updatedAt: now,
      );
      await _canvasService.saveDocument(_effectiveUserId, doc);

      final fieldsMd = res.keyFields.isEmpty
          ? ''
          : '\n\n## Key Details\n| Field | Value |\n| --- | --- |\n'
                '${res.keyFields.map((f) => '| ${f.label} | ${f.value} |').join('\n')}';
      final ocrBadge = res.usedMultimodalOcr ? ' *(Multimodal OCR)*' : '';
      final answerBody =
          '${res.summary}$ocrBadge$fieldsMd\n\n'
          '<canvas-doc title="${res.title}" type="${res.docType}">\n'
          '${res.extractedMarkdown}\n</canvas-doc>';
      final userPrompt = 'Extract ${attachment.name}';

      if (_isTemporaryChat) {
        if (mounted) {
          setState(() {
            _isExtractingDocument = false;
            _messages = <ChatMessage>[
              ..._messages,
              ChatMessage(
                id: 'ext_u_${now.microsecondsSinceEpoch}',
                userId: _effectiveUserId,
                chatId: 'temp',
                sender: 'USER',
                content: userPrompt,
                citations: const <String>[],
                hasCanvasDoc: false,
                canvasDocId: '',
                flagged: false,
                createdAt: now,
              ),
              ChatMessage(
                id: 'ext_a_${now.microsecondsSinceEpoch + 1}',
                userId: _effectiveUserId,
                chatId: 'temp',
                sender: 'ASSISTANT',
                content: answerBody,
                citations: const <String>[],
                hasCanvasDoc: true,
                canvasDocId: doc.id,
                flagged: false,
                createdAt: now.add(const Duration(milliseconds: 1)),
              ),
            ];
          });
          _scrollChatToBottom();
        }
      } else {
        final turn = await _chatService.recordCompletedTurn(
          _effectiveUserId,
          _activeThreadId ?? '',
          userText: userPrompt,
          assistantText: answerBody,
          sender: 'USER',
          language: res.language,
          hasCanvasDoc: true,
          canvasDocId: doc.id,
        );
        final persisted = await _chatService.loadMessages(
          _effectiveUserId,
          turn.thread.id,
        );
        final updatedThreads = await _chatService.loadThreads(_effectiveUserId);
        if (mounted) {
          setState(() {
            _isExtractingDocument = false;
            _activeThreadId = turn.thread.id;
            _messages = persisted;
            _threads = updatedThreads;
          });
          _scrollChatToBottom();
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isExtractingDocument = false);
        _showFeedbackSnackBar(
          e.toString().replaceFirst('Exception: ', ''),
          isError: true,
        );
      }
    }
  }

  Future<void> _handleCopyOpinion(
    String content,
    List<String> citations,
  ) async {
    final cleanContent = ClarifyingChoicesParser.stripRawTag(content);
    final buffer = StringBuffer(cleanContent);
    if (citations.isNotEmpty) {
      buffer.writeln('\n\nCitations: ${citations.join(' • ')}');
    }
    await Clipboard.setData(ClipboardData(text: buffer.toString()));
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _tr(
            'Legal opinion copied to clipboard',
            'कानुनी राय क्लिपबोर्डमा कपी गरियो',
          ),
        ),
      ),
    );
  }

  Future<void> _handleShareOpinion(
    String content,
    List<String> citations,
  ) async {
    final cleanContent = ClarifyingChoicesParser.stripRawTag(content);
    final buffer = StringBuffer()
      ..writeln('WakilAI — Legal Assessment (Nepal)')
      ..writeln(cleanContent);
    if (citations.isNotEmpty) {
      buffer.writeln('\nStatutory Sources: ${citations.join(' | ')}');
    }
    await Clipboard.setData(ClipboardData(text: buffer.toString()));
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _tr(
            'Legal opinion copied and ready to share',
            'कानुनी राय सेयर गर्नका लागि कपी गरियो',
          ),
        ),
      ),
    );
  }

  static final RegExp _draftBoilerplateRegex = RegExp(
    r'\b(?:whereas|hereinafter|witnesseth|in\s+witness\s+whereof|'
    r'now\s+therefore|party\s+of\s+the\s+first\s+part|'
    r'party\s+of\s+the\s+second\s+part)\b|'
    r'(?:प्रथम\s+पक्ष|दोस्रो\s+पक्ष|देहाय\s+बमोजिम|तपसिल\s*[:：])',
    caseSensitive: false,
  );
  static final RegExp _draftHeaderRegex = RegExp(
    r'(?:^|\n)\s*(?:subject\s*:|dear\s+(?:sir|madam|mr|ms)|to,\s*(?:\n|$)|'
    r'विषय\s*:|श्रीमान्|महोदय|इति\s+सम्वत्)',
    caseSensitive: false,
  );
  static final RegExp _draftClosingRegex = RegExp(
    r'\b(?:signature|signed\s+by|sincerely|faithfully|witness(?:es)?|'
    r'hereby\s+(?:give|agree|demand|declare))\b|'
    r'(?:हस्ताक्षर|साक्षी|निवेदक|भवदीय|दस्तखत)',
    caseSensitive: false,
  );
  static final RegExp _draftHeadingRegex = RegExp(
    r'(?:^|\n)#{1,3}\s+(?!what\b|how\b|why\b|when\b|rules?\b|overview\b|guide\b)'
    r'[^\n]*\b(?:agreement|lease\s+deed|deed|nda|affidavit|petition|'
    r'legal\s+notice|demand\s+notice|termination\s+notice|formal\s+letter|'
    r'power\s+of\s+attorney|memorandum\s+of\s+association|'
    r'articles\s+of\s+association)\b|'
    r'(?:^|\n)#{1,3}\s+[^\n]*(?:फिरादपत्र|प्रतिउत्तर|सम्झौतापत्र|करारनामा|'
    r'वारेसनामा|प्रबन्धपत्र|नियमावली|शपथपत्र|लिखित\s*जवाफ)',
    caseSensitive: false,
  );
  static final RegExp _citationBracketStripRegex = RegExp(
    r'\[[^\]]*(?:\d{4}|Sec\.|Art\.|Rule|Web:|दफा|धारा|नियम|नि\.नं\.)[^\]]*\]',
    caseSensitive: false,
  );
  static final RegExp _placeholderBlankRegex = RegExp(
    r'\[[A-Za-z\u0900-\u097F][A-Za-z0-9\u0900-\u097F\s/.,_\-]{2,40}\]',
  );

  /// Shows "Open in Canvas" only for genuine standalone drafted documents
  /// (when `<canvas-doc>` was omitted), never for ordinary legal Q&A answers.
  static bool shouldShowOpenInCanvas({
    required bool hasCanvas,
    required String content,
    required List<String> citations,
    required bool usedRag,
    required bool usedNkp,
    required List<NkpPrecedentItem> nkpPrecedents,
  }) {
    if (hasCanvas) return false;
    final trimmed = content.trim();
    if (trimmed.length < 280) return false;

    final withoutCitations = trimmed.replaceAll(_citationBracketStripRegex, '');
    final blankCount = _placeholderBlankRegex.allMatches(withoutCitations).length;

    if (_draftBoilerplateRegex.hasMatch(withoutCitations)) {
      return true;
    }
    final hasHeader = _draftHeaderRegex.hasMatch(withoutCitations);
    final hasClosing = _draftClosingRegex.hasMatch(withoutCitations);
    if (hasHeader && (hasClosing || blankCount >= 1)) {
      return true;
    }
    if (blankCount >= 2) {
      return true;
    }
    if (_draftHeadingRegex.hasMatch(withoutCitations) &&
        (hasClosing || hasHeader || blankCount >= 1)) {
      return true;
    }
    return false;
  }

  void _handleClarifyingReply(String reply) {
    final trimmed = reply.trim();
    if (trimmed.isEmpty || _backendService.isSending) return;
    _scrollChatToBottom(immediate: true);
    unawaited(
      _backendService.submitPrompt(trimmed, _language).then((result) {
        if (result != null && mounted) {
          _scrollChatToBottom();
          if (!_isTemporaryChat) {
            unawaited(_memoryService.refreshSuggestions(language: _language));
          }
        }
      }),
    );
  }

  static final RegExp _nkpLabelRegex = RegExp(
    r'\bNKP\b|ने\.?\s*का\.?\s*प\.?|नि\.?\s*नं\.?|निर्णय\s*(?:नं|नम्बर|पुस्तिका)|'
    r'\bDecision\s*#?\s*[0-9\u0966-\u096F]+',
    caseSensitive: false,
  );

  static String _toAsciiDigits(String text) {
    const devZero = 0x0966;
    final buf = StringBuffer();
    for (final unit in text.codeUnits) {
      if (unit >= devZero && unit <= devZero + 9) {
        buf.writeCharCode(0x0030 + (unit - devZero));
      } else {
        buf.writeCharCode(unit);
      }
    }
    return buf.toString();
  }

  final Map<String, StatuteCitationDetail> _statuteLookupCache =
      <String, StatuteCitationDetail>{};
  final Map<String, Map<String, dynamic>> _nkpLookupCache =
      <String, Map<String, dynamic>>{};

  Future<String?> _resolveLookupBaseUrl() async {
    final override = BackendDiscovery.configuredOverride;
    if (override != null && override.isNotEmpty) {
      return override;
    }
    final active = BackendDiscovery.active;
    if (active != null && active.isNotEmpty) {
      return active;
    }
    return BackendDiscovery.discover(timeout: const Duration(milliseconds: 900));
  }

  Future<StatuteCitationDetail?> _lookupStatuteCitation(String label) async {
    final key = label.trim().toLowerCase();
    if (key.isEmpty) return null;
    final cached = _statuteLookupCache[key];
    if (cached != null) return cached;
    final base = await _resolveLookupBaseUrl();
    if (base == null || base.isEmpty) return null;
    final uri = Uri.parse(base).replace(
      path: '/api/v1/citations/lookup',
      queryParameters: <String, String>{'label': label.trim()},
    );
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 5));
      await BackendAuthHeaders.applyTo(req.headers);
      final res = await req.close().timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return null;
      final body = await res.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map || decoded['found'] != true) return null;
      final rawCit = decoded['citation'];
      if (rawCit is! Map) return null;
      final detail = StatuteCitationDetail.fromJson(rawCit);
      _statuteLookupCache[key] = detail;
      return detail;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>?> _lookupNkpPrecedent(String decisionNo) async {
    final key = decisionNo.trim().toLowerCase();
    if (key.isEmpty) return null;
    final cached = _nkpLookupCache[key];
    if (cached != null) return cached;
    final base = await _resolveLookupBaseUrl();
    if (base == null || base.isEmpty) return null;
    final uri = Uri.parse(base).replace(
      path: '/api/v1/nkp/lookup',
      queryParameters: <String, String>{'decision_no': decisionNo.trim()},
    );
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 5));
      await BackendAuthHeaders.applyTo(req.headers);
      final res = await req.close().timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return null;
      final body = await res.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map || decoded['found'] != true) return null;
      final raw = decoded['precedent'];
      if (raw is! Map) return null;
      final map = Map<String, dynamic>.from(raw);
      _nkpLookupCache[key] = map;
      return map;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static final RegExp _inlineBracketRegex = RegExp(r'\[([^\[\]]+)\](?!\()');

  static List<NkpPrecedentItem> _mergeInlineNkpPrecedents(
    String content,
    List<NkpPrecedentItem> existing,
  ) {
    final merged = <NkpPrecedentItem>[...existing];
    final seenNumbers = <String>{};
    for (final item in existing) {
      final digits = RegExp(r'\d{3,6}')
          .allMatches(_toAsciiDigits('${item.decisionId} ${item.title}'))
          .map((m) => m.group(0)!)
          .where((d) => d.length >= 4);
      seenNumbers.addAll(digits);
    }
    for (final match in _inlineBracketRegex.allMatches(content)) {
      final label = (match.group(1) ?? '').trim();
      if (!_nkpLabelRegex.hasMatch(label)) continue;
      final digits = RegExp(r'\d{3,6}')
          .allMatches(_toAsciiDigits(label))
          .map((m) => m.group(0)!)
          .where((d) => d.length >= 4)
          .toList();
      final decisionKey = digits.isNotEmpty ? digits.last : label.toLowerCase();
      if (!seenNumbers.add(decisionKey)) continue;
      merged.add(
        NkpPrecedentItem(
          decisionId: label,
          title: label,
          snippet: '',
          url: '',
          domain: 'nkp.gov.np',
          source: 'inline_citation',
        ),
      );
    }
    return merged;
  }

  /// Opens the copyable NKP sheet for precedent pills, or the verbatim statute
  /// bottom sheet for statutory corpus citation pills (`US-32`).
  void _showStatuteCitationForLabel(
    String label,
    List<StatuteCitationDetail> citationDetails, {
    List<NkpPrecedentItem> nkpPrecedents = const <NkpPrecedentItem>[],
  }) {
    if (_nkpLabelRegex.hasMatch(label)) {
      final labelDigits = RegExp(r'\d{3,6}')
          .allMatches(_toAsciiDigits(label))
          .map((m) => m.group(0)!)
          .where((d) => d.length >= 4)
          .toSet();
      final targetNum = labelDigits.isNotEmpty ? labelDigits.last : '';
      NkpPrecedentItem? matched;
      for (final item in nkpPrecedents) {
        final itemHay = _toAsciiDigits(
          '${item.decisionId} ${item.title} ${item.url}',
        );
        if (targetNum.isNotEmpty && itemHay.contains(targetNum)) {
          matched = item;
          break;
        }
      }
      matched ??= NkpPrecedentItem(
        decisionId: label.trim(),
        title: label.trim(),
        snippet: '',
        url: '',
        domain: 'nkp.gov.np',
      );
      _showNkpPrecedentSheet(matched);
      return;
    }
    final detail = StatuteCitationDetail.resolveForLabel(
      citationDetails,
      label,
    );
    unawaited(
      showStatuteCitationBottomSheet(
        context,
        detail,
        isNepali: _isNepali,
        onLoadDetail: () => _lookupStatuteCitation(label),
      ),
    );
  }

  void _handleVerifyOpinion(
    List<String> citations,
    List<NkpPrecedentItem> nkpPrecedents,
  ) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surfacePure,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            child: Column(
              key: const Key('verify_citations_sheet'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.verified_outlined,
                      size: 18,
                      color: AppColors.primaryBlack,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _tr('Verified Sources', 'प्रमाणित स्रोतहरू'),
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                if (citations.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text(
                    _tr(
                      'STATUTORY RAG (${citations.length})',
                      'कानुनी स्रोत (${citations.length})',
                    ),
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.55,
                      color: AppColors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final cite in citations)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.gavel_outlined,
                            size: 14,
                            color: AppColors.textPrimary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              cite,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                if (nkpPrecedents.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text(
                    _tr(
                      'NKP PRECEDENTS (${nkpPrecedents.length})',
                      'नेकाप नजिरहरू (${nkpPrecedents.length})',
                    ),
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.55,
                      color: AppColors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final item in nkpPrecedents)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.displayLabel,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          if (item.snippet.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              item.snippet,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                height: 1.4,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                          const SizedBox(height: 2),
                          Text(
                            item.domain,
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  void _showNkpPrecedentSheet(NkpPrecedentItem item) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfacePure,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetCtx) => _NkpPrecedentSheet(
        item: item,
        isNepali: _isNepali,
        onLoadFull: () => _lookupNkpPrecedent(item.displayLabel),
      ),
    );
  }

  Future<void> _handleFeedback(
    String messageId,
    String targetFeedback,
    String? currentFeedback,
  ) async {
    final nextFeedback = currentFeedback == targetFeedback
        ? null
        : targetFeedback;
    if (_usesExternalPromptBackend) {
      await _backendService.setMessageFeedback(messageId, nextFeedback);
      return;
    }
    final threadId = _activeThread?.id;
    setState(() {
      _messages = _messages
          .map(
            (m) => m.id == messageId
                ? m.copyWith(
                    flagged: nextFeedback == 'down',
                    feedback: nextFeedback,
                    clearFeedback: nextFeedback == null,
                  )
                : m,
          )
          .toList(growable: false);
    });
    if (threadId != null) {
      await _chatService.setMessageFeedback(
        _effectiveUserId,
        threadId,
        messageId,
        nextFeedback,
      );
    }
  }

  Widget _buildAssistantBubbleHeader({required String tagLabel}) {
    return Row(
      children: [
        const WakilLogo(size: 20),
        const SizedBox(width: 8),
        Text(
          _tr('Wakil', 'वकिल'),
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _buildAssistantBubble({
    required Key bubbleKey,
    required String messageId,
    required String content,
    required List<String> citations,
    String? feedback,
    bool isStreaming = false,
    List<StatutoryTakeaway>? explicitTakeaways,
    List<StatuteCitationDetail> citationDetails =
        const <StatuteCitationDetail>[],
    String thinking = '',
    List<String> toolSteps = const <String>[],
    bool usedRag = false,
    bool usedNkp = false,
    List<NkpPrecedentItem> nkpPrecedents = const <NkpPrecedentItem>[],
    bool hasCanvasDoc = false,
    String canvasDocId = '',
    DateTime? startedAtOverride,
    bool hasLaterUserMessage = false,
  }) {
    final canvasParsed = CanvasDocParser.parse(content);
    final choicesParsed = ClarifyingChoicesParser.parse(
      canvasParsed.surroundingText,
      allowFallbackParsing: !isStreaming && !canvasParsed.hasCanvas,
    );
    final displayContent = choicesParsed.cleanedText;
    final effectiveNkpPrecedents = _mergeInlineNkpPrecedents(
      displayContent,
      nkpPrecedents,
    );
    final filteredExplicitTakeaways =
        explicitTakeaways == null || !choicesParsed.hasChoices
        ? explicitTakeaways
        : explicitTakeaways
              .where(
                (item) => !ClarifyingChoicesParser.isClarifyingQuestionText(
                  item.summary,
                ),
              )
              .toList(growable: false);
    final hasThinking = thinking.trim().isNotEmpty || toolSteps.isNotEmpty;
    final showThinking = hasThinking || isStreaming;
    final isVerified =
        (usedRag && citations.isNotEmpty) ||
        (usedNkp && effectiveNkpPrecedents.isNotEmpty);
    final parsed = canvasParsed.hasCanvas
        ? (
            leadSummary: displayContent.trim(),
            takeaways: const <StatutoryTakeaway>[],
            disclaimerNote: null,
          )
        : StatutoryTakeawayParser.splitContent(
            displayContent,
            citations: citations,
            explicitTakeaways: filteredExplicitTakeaways,
          );
    final sections = LegalAssessmentSections.parse(
      displayContent,
      citations: citations,
    );
    final leadSummary = parsed.leadSummary.trim();
    final takeaways = parsed.takeaways;
    final disclaimerNote = parsed.disclaimerNote?.trim();
    final hasDisclaimer = disclaimerNote != null && disclaimerNote.isNotEmpty;
    final hasFallbackBody =
        leadSummary.isEmpty &&
        takeaways.isEmpty &&
        !hasDisclaimer &&
        displayContent.trim().isNotEmpty;

    // Gemini-style open editorial response directly on canvas (no outer card box).
    return Container(
      key: bubbleKey,
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
      child: KeyedSubtree(
        key: ValueKey<String>('legal_assessment_card_$messageId'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildAssistantBubbleHeader(
              tagLabel: isStreaming
                  ? _tr('Streaming...', 'प्रसारण हुँदै...')
                  : _tr('Nepali Law V2.4', 'नेपाली कानुन'),
            ),
            if (showThinking) ...[
              const SizedBox(height: 8),
              ThinkingDisclosure(
                key: ValueKey<String>('thinking_block_$messageId'),
                thinking: thinking,
                toolSteps: toolSteps,
                isStreaming: isStreaming,
                isNepali: _isNepali,
                startedAt: startedAtOverride,
              ),
            ],
            if (leadSummary.isNotEmpty || hasFallbackBody) ...[
              const SizedBox(height: 10),
              LegalMarkdownView(
                markdown: leadSummary.isNotEmpty
                    ? leadSummary
                    : displayContent.trim(),
                onCitationTap: (label) => _showStatuteCitationForLabel(
                  label,
                  citationDetails,
                  nkpPrecedents: effectiveNkpPrecedents,
                ),
                onOpenInCanvas: (title, body) => unawaited(
                  _openOrCreateCanvasFromMessage(
                    messageId: messageId,
                    title: title,
                    docType: 'document',
                    contentMarkdown: body,
                    citations: citations,
                  ),
                ),
                baseStyle: const TextStyle(
                  fontSize: 15.2,
                  height: 1.62,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
            if (canvasParsed.hasCanvas) ...[
              const SizedBox(height: 12),
              CanvasDocumentCard(
                title: canvasParsed.title ?? 'Drafted Document',
                docType: canvasParsed.docType,
                wordCount: (canvasParsed.contentMarkdown ?? '').trim().isEmpty
                    ? 0
                    : canvasParsed.contentMarkdown!
                          .trim()
                          .split(RegExp(r'\s+'))
                          .length,
                isStreaming: canvasParsed.isUnclosedStreaming && isStreaming,
                onOpen: () => unawaited(
                  _openOrCreateCanvasFromMessage(
                    messageId: messageId,
                    title: canvasParsed.title ?? 'Drafted Document',
                    docType: canvasParsed.docType,
                    contentMarkdown: canvasParsed.contentMarkdown ?? '',
                    citations: citations,
                  ),
                ),
              ),
            ] else if (hasCanvasDoc && canvasDocId.isNotEmpty) ...[
              const SizedBox(height: 12),
              CanvasDocumentCard(
                key: ValueKey<String>('saved_canvas_card_$canvasDocId'),
                title: _canvasDocsCache[canvasDocId]?.title ??
                    _tr('Drafted Document', 'तयार पारिएको कागजात'),
                docType: _canvasDocsCache[canvasDocId]?.docType ?? 'document',
                wordCount: _canvasDocsCache[canvasDocId]?.wordCount ?? 0,
                isStreaming: false,
                onOpen: () => unawaited(_openSavedCanvasById(canvasDocId)),
              ),
            ],
            if (takeaways.isNotEmpty) ...[
              const SizedBox(height: 14),
              StatutoryTakeawaysSection(
                messageId: messageId,
                takeaways: takeaways,
                isNepali: _isNepali,
                onCitationTap: (label) => _showStatuteCitationForLabel(
                  label,
                  citationDetails,
                  nkpPrecedents: effectiveNkpPrecedents,
                ),
              ),
            ],
            if (sections.nepaliSummary.isNotEmpty) ...[
              const SizedBox(height: 14),
              Container(
                key: ValueKey<String>('nepali_legal_summary_box_$messageId'),
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLow.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'नेपाली कानुनी सार',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      sections.nepaliSummary,
                      style: const TextStyle(
                        fontSize: 13.5,
                        height: 1.52,
                        color: AppColors.textOnVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (hasDisclaimer) ...[
              const SizedBox(height: 10),
              StatutoryDisclaimerCallout(
                messageId: messageId,
                note: disclaimerNote,
                isNepali: _isNepali,
              ),
            ],
            if (!isStreaming && choicesParsed.hasChoices) ...[
              const SizedBox(height: 12),
              ClarifyingChoicesCard(
                key: ValueKey<String>('choices_card_host_$messageId'),
                messageId: messageId,
                questions: choicesParsed.questions,
                isNepali: _isNepali,
                isSuperseded: hasLaterUserMessage,
                isBusy: _backendService.isSending,
                onSubmitReply: _handleClarifyingReply,
              ),
            ],
            if (citations.isNotEmpty) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  const Icon(
                    Icons.menu_book_outlined,
                    size: 13,
                    color: AppColors.textMuted,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    _tr(
                      'STATUTORY SOURCES (${citations.length})',
                      'कानुनी स्रोतहरू (${citations.length})',
                    ),
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.55,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (bounds) => const LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: <Color>[
                    Colors.white,
                    Colors.white,
                    Color(0x00FFFFFF),
                  ],
                  stops: <double>[0.0, 0.9, 1.0],
                ).createShader(bounds),
                child: SingleChildScrollView(
                  key: ValueKey<String>('statutory_sources_scroll_$messageId'),
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  padding: const EdgeInsets.only(right: 18),
                  child: Row(
                    children: [
                      for (int i = 0; i < citations.length; i++) ...[
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _showStatuteCitationForLabel(
                            citations[i],
                            citationDetails,
                          ),
                          child: Container(
                            key: ValueKey<String>(
                              'us17_citation_${messageId}_$i',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.surfaceLow,
                              borderRadius: BorderRadius.circular(9999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.link_rounded,
                                  size: 12,
                                  color: AppColors.textSecondary,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  citations[i],
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (i < citations.length - 1) const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
              ),
            ],
            if (effectiveNkpPrecedents.isNotEmpty) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  const Icon(
                    Icons.balance_outlined,
                    size: 13,
                    color: AppColors.textMuted,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    _tr(
                      'NKP PRECEDENTS (${effectiveNkpPrecedents.length})',
                      'नेकाप नजिरहरू (${effectiveNkpPrecedents.length})',
                    ),
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.55,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (bounds) => const LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: <Color>[
                    Colors.white,
                    Colors.white,
                    Color(0x00FFFFFF),
                  ],
                  stops: <double>[0.0, 0.9, 1.0],
                ).createShader(bounds),
                child: SingleChildScrollView(
                  key: ValueKey<String>('nkp_precedents_scroll_$messageId'),
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  padding: const EdgeInsets.only(right: 18),
                  child: Row(
                    children: [
                      for (int i = 0; i < effectiveNkpPrecedents.length; i++) ...[
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _showNkpPrecedentSheet(
                            effectiveNkpPrecedents[i],
                          ),
                          child: Container(
                            key: ValueKey<String>(
                              'nkp_precedent_${messageId}_$i',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.surfaceLow,
                              borderRadius: BorderRadius.circular(9999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.gavel_outlined,
                                  size: 12,
                                  color: AppColors.textSecondary,
                                ),
                                const SizedBox(width: 5),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 200,
                                  ),
                                  child: Text(
                                    effectiveNkpPrecedents[i].displayLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                      color: AppColors.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (i < effectiveNkpPrecedents.length - 1)
                          const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
              ),
            ],
            if (!isStreaming) ...[
              const SizedBox(height: 10),
              // Gemini-style quiet borderless icon/label action bar.
              Wrap(
                key: ValueKey<String>('assistant_action_bar_$messageId'),
                spacing: 2,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _buildActionIconButton(
                    buttonKey: ValueKey<String>('action_thumbs_up_$messageId'),
                    icon: feedback == 'up'
                        ? Icons.thumb_up
                        : Icons.thumb_up_outlined,
                    active: feedback == 'up',
                    tooltip: _tr('Helpful', 'उपयोगी'),
                    onTap: () => _handleFeedback(messageId, 'up', feedback),
                  ),
                  const SizedBox(width: 2),
                  _buildActionIconButton(
                    buttonKey: ValueKey<String>(
                      'action_thumbs_down_$messageId',
                    ),
                    icon: feedback == 'down'
                        ? Icons.thumb_down
                        : Icons.thumb_down_outlined,
                    active: feedback == 'down',
                    tooltip: _tr('Flag error', 'त्रुटि रिपोर्ट'),
                    onTap: () => _handleFeedback(messageId, 'down', feedback),
                  ),
                  const SizedBox(width: 2),
                  _buildActionChipButton(
                    buttonKey: ValueKey<String>('action_copy_$messageId'),
                    icon: Icons.copy_outlined,
                    label: _tr('Copy', 'कपी'),
                    onTap: () => _handleCopyOpinion(content, citations),
                  ),
                  _buildActionChipButton(
                    buttonKey: ValueKey<String>('action_share_$messageId'),
                    icon: Icons.share_outlined,
                    label: _tr('Share', 'सेयर'),
                    onTap: () => _handleShareOpinion(content, citations),
                  ),
                  if (shouldShowOpenInCanvas(
                    hasCanvas: canvasParsed.hasCanvas,
                    content: displayContent,
                    citations: citations,
                    usedRag: usedRag,
                    usedNkp: usedNkp,
                    nkpPrecedents: nkpPrecedents,
                  ))
                    _buildActionChipButton(
                      buttonKey: ValueKey<String>('action_canvas_$messageId'),
                      icon: Icons.description_outlined,
                      label: _tr('Open in Canvas', 'क्यान्भासमा खोल्नुहोस्'),
                      onTap: () => unawaited(
                        _openOrCreateCanvasFromMessage(
                          messageId: messageId,
                          title: _tr('Legal Draft', 'कानुनी मस्यौदा'),
                          docType: 'document',
                          contentMarkdown: displayContent.trim(),
                          citations: citations,
                        ),
                      ),
                    ),
                  if (isVerified)
                    _buildActionChipButton(
                      buttonKey: ValueKey<String>('action_verify_$messageId'),
                      icon: Icons.verified_outlined,
                      label: _tr('Verified', 'प्रमाणित'),
                      onTap: () => _handleVerifyOpinion(
                        citations,
                        effectiveNkpPrecedents,
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildActionChipButton({
    required Key buttonKey,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: label,
      child: InkWell(
        key: buttonKey,
        borderRadius: BorderRadius.circular(9999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(icon, size: 17, color: AppColors.textSecondary),
        ),
      ),
    );
  }

  Widget _buildActionIconButton({
    required Key buttonKey,
    required IconData icon,
    required bool active,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: buttonKey,
        borderRadius: BorderRadius.circular(9999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(
            icon,
            size: 16,
            color: active ? AppColors.textPrimary : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildAssistantLoadingBubble() {
    return Container(
      key: const Key('us17_assistant_loading_bubble'),
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildAssistantBubbleHeader(
            tagLabel: _tr('Streaming...', 'प्रसारण हुँदै...'),
          ),
          const SizedBox(height: 8),
          ThinkingDisclosure(
            key: const Key('chat_loading_indicator'),
            thinking: '',
            toolSteps: const <String>[],
            isStreaming: true,
            isNepali: _isNepali,
          ),
        ],
      ),
    );
  }

  Future<void> _confirmSignOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        key: const Key('sign_out_confirm_dialog'),
        backgroundColor: AppColors.surfacePure,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: Text(
          _tr('Sign out?', 'साइन आउट गर्ने?'),
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
        content: Text(
          _tr(
            'You can sign back in anytime to access your chats and saved info.',
            'तपाईंको कुराकानी र सुरक्षित जानकारी हेर्न जुनसुकै बेला पुनः साइन इन गर्न सक्नुहुन्छ।',
          ),
          style: const TextStyle(
            fontSize: 14,
            height: 1.45,
            color: AppColors.textSecondary,
          ),
        ),
        actions: [
          TextButton(
            key: const Key('sign_out_cancel_button'),
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(_tr('Cancel', 'रद्द')),
          ),
          FilledButton(
            key: const Key('sign_out_confirm_button'),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.ink,
              foregroundColor: AppColors.surfacePure,
              shape: const StadiumBorder(),
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(_tr('Sign out', 'साइन आउट')),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      InteractionFeedback.destructive();
      _closeDrawerSafely();
      widget.onSignOut?.call();
    }
  }

  void _openPersonalizationScreen() {
    _closeDrawerSafely();
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 280),
        reverseTransitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (_, _, _) => MemoryPersonalizationScreen(
          memoryService: _memoryService,
          isNepali: _isNepali,
        ),
        transitionsBuilder: (_, animation, _, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0.08, 0),
              end: Offset.zero,
            ).animate(curved),
            child: FadeTransition(opacity: curved, child: child),
          );
        },
      ),
    );
  }

  void _openSettingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surfacePure,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildDrawerUserProfileRow(),
                const SizedBox(height: 12),
                const Divider(color: AppColors.hairline, height: 1),
                const SizedBox(height: 6),
                ListTile(
                  key: const Key('drawer_personalization_button'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.auto_awesome_outlined,
                    size: 20,
                    color: AppColors.textPrimary,
                  ),
                  title: Text(
                    _tr('Personalization', 'निजीकरण'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    _openPersonalizationScreen();
                  },
                ),
                ListTile(
                  key: const Key('drawer_privacy_button'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.privacy_tip_outlined,
                    size: 20,
                    color: AppColors.textPrimary,
                  ),
                  title: Text(
                    _tr('Privacy & Data', 'गोपनीयता र डेटा'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    unawaited(
                      PrivacyDisclosureSheet.show(
                        context,
                        isNepali: _isNepali,
                      ),
                    );
                  },
                ),
                if (widget.onOpenAdminConsole != null)
                  ListTile(
                    key: const Key('drawer_admin_console_button'),
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(
                      Icons.admin_panel_settings_outlined,
                      size: 20,
                      color: AppColors.accentDeep,
                    ),
                    title: Text(
                      _tr('Admin Console', 'प्रशासन कन्सोल'),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.accentDeep,
                      ),
                    ),
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      widget.onOpenAdminConsole?.call();
                    },
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: _buildLanguageToggleFooter(),
                ),
                const SizedBox(height: 4),
                ListTile(
                  key: const Key('drawer_sign_out_button'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.logout_rounded,
                    size: 20,
                    color: AppColors.crimsonError,
                  ),
                  title: Text(
                    _tr('Sign out', 'साइन आउट'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: AppColors.crimsonError,
                    ),
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    unawaited(_confirmSignOut());
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showThreadOptionsSheet(ChatThread thread) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surfacePure,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: Icon(
                    thread.pinned
                        ? Icons.push_pin_rounded
                        : Icons.push_pin_outlined,
                    color: AppColors.textPrimary,
                  ),
                  title: Text(
                    thread.pinned
                        ? _tr('Unpin', 'पिन हटाउनुहोस्')
                        : _tr('Pin', 'पिन गर्नुहोस्'),
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    unawaited(_handleThreadMenuAction(thread, 'pin'));
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.drive_file_rename_outline_rounded,
                    color: AppColors.textPrimary,
                  ),
                  title: Text(_tr('Rename', 'नाम बदल्नुहोस्')),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    unawaited(_handleThreadMenuAction(thread, 'rename'));
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.delete_outline_rounded,
                    color: AppColors.crimsonError,
                  ),
                  title: Text(
                    _tr('Delete', 'मेटाउनुहोस्'),
                    style: const TextStyle(color: AppColors.crimsonError),
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    unawaited(_handleThreadMenuAction(thread, 'delete'));
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildWorkspaceDrawer() {
    final pinnedThreads = _filteredThreads(pinned: true);
    final recentThreads = _filteredThreads(pinned: false);
    final pinnedSessions = _filteredSessions(pinned: true);
    final recentSessions = _filteredSessions(pinned: false);

    final shownThreads = _drawerPinnedOnly
        ? pinnedThreads
        : <ChatThread>[...pinnedThreads, ...recentThreads];
    final shownSessions = _drawerPinnedOnly
        ? pinnedSessions
        : <PromptChatSessionRecord>[...pinnedSessions, ...recentSessions];

    // Full-screen Gemini Recent Chats layout matching reference screenshot 1:1.
    return Drawer(
      backgroundColor: AppColors.surfacePure,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      width: MediaQuery.sizeOf(context).width,
      shape: const RoundedRectangleBorder(),
      child: SafeArea(
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Top bar: "Wakil" + Search toggle + Close (×)
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 10, 10, 6),
                  child: _drawerSearchOpen
                      ? Row(
                          children: [
                            Expanded(
                              child: TextField(
                                key: const Key('drawer_chat_search_input'),
                                controller: _drawerSearchController,
                                autofocus: true,
                                onChanged: (value) {
                                  setState(() {
                                    _drawerSearchQuery = value;
                                  });
                                },
                                style: const TextStyle(
                                  fontSize: 16,
                                  color: AppColors.textPrimary,
                                ),
                                decoration: InputDecoration(
                                  hintText: _tr(
                                    'Search chats',
                                    'कुराकानी खोज्नुहोस्',
                                  ),
                                  hintStyle: const TextStyle(
                                    fontSize: 16,
                                    color: AppColors.textMuted,
                                  ),
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  filled: false,
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(
                                    vertical: 10,
                                  ),
                                ),
                              ),
                            ),
                            IconButton(
                              key: const Key('drawer_chat_search_clear'),
                              tooltip: _tr('Close search', 'खोजी बन्द'),
                              icon: const Icon(
                                Icons.close_rounded,
                                size: 22,
                                color: AppColors.textPrimary,
                              ),
                              onPressed: () {
                                _drawerSearchController.clear();
                                setState(() {
                                  _drawerSearchQuery = '';
                                  _drawerSearchOpen = false;
                                });
                              },
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            Expanded(
                              child: Text(
                                _tr('Wakil', 'वकिल'),
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w500,
                                  color: AppColors.textPrimary,
                                  letterSpacing: -0.3,
                                ),
                              ),
                            ),
                            IconButton(
                              key: const Key('drawer_search_toggle_button'),
                              tooltip: _tr('Search', 'खोज्नुहोस्'),
                              icon: const Icon(
                                Icons.search_rounded,
                                size: 24,
                                color: AppColors.textPrimary,
                              ),
                              onPressed: () {
                                setState(() {
                                  _drawerSearchOpen = true;
                                });
                              },
                            ),
                            IconButton(
                              key: const Key('drawer_close_button'),
                              tooltip: _tr('Close', 'बन्द'),
                              icon: const Icon(
                                Icons.close_rounded,
                                size: 24,
                                color: AppColors.textPrimary,
                              ),
                              onPressed: _closeDrawerSafely,
                            ),
                          ],
                        ),
                ),
                // Filter header row: "All" / "Pinned" + funnel icon
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 6, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _drawerPinnedOnly
                              ? _tr('Pinned', 'पिन गरिएका')
                              : _tr('All', 'सबै'),
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w400,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                      IconButton(
                        key: const Key('drawer_filter_button'),
                        tooltip: _drawerPinnedOnly
                            ? _tr('Show all', 'सबै देखाउनुहोस्')
                            : _tr('Pinned only', 'पिन मात्र'),
                        icon: Icon(
                          _drawerPinnedOnly
                              ? Icons.filter_alt_rounded
                              : Icons.filter_alt_outlined,
                          size: 22,
                          color: _drawerPinnedOnly
                              ? AppColors.textPrimary
                              : AppColors.textSecondary,
                        ),
                        onPressed: () {
                          setState(() {
                            _drawerPinnedOnly = !_drawerPinnedOnly;
                          });
                        },
                      ),
                    ],
                  ),
                ),
                // Pure clean title-only chat list (long-press for Pin / Rename / Delete)
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(22, 2, 18, 108),
                    children: [
                      if (_usesExternalPromptBackend) ...[
                        if (shownSessions.isEmpty)
                          _drawerEmptyNote(
                            _drawerSearchQuery.trim().isNotEmpty
                                ? _tr('No matches', 'मिल्दो कुराकानी छैन')
                                : _tr('No chats yet', 'अहिलेसम्म कुराकानी छैन'),
                          )
                        else
                          for (final session in shownSessions)
                            _buildSessionPreviewTile(session),
                      ] else ...[
                        if (shownThreads.isEmpty)
                          _drawerEmptyNote(
                            _drawerSearchQuery.trim().isNotEmpty
                                ? _tr('No matches', 'मिल्दो कुराकानी छैन')
                                : _tr('No chats yet', 'अहिलेसम्म कुराकानी छैन'),
                          )
                        else
                          for (final thread in shownThreads)
                            _buildChatThreadTile(thread),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            // Soft bottom fade gradient matching Gemini screenshot
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 96,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[
                        AppColors.surfacePure.withValues(alpha: 0.0),
                        AppColors.surfacePure.withValues(alpha: 0.92),
                        AppColors.surfacePure,
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // Floating bottom-left Settings gear button
            Positioned(
              left: 20,
              bottom: 18,
              child: BouncyPress(
                child: Material(
                  color: AppColors.surfaceLow,
                  shape: const CircleBorder(),
                  elevation: 0,
                  child: InkWell(
                    key: const Key('drawer_settings_button'),
                    customBorder: const CircleBorder(),
                    onTap: () {
                      InteractionFeedback.tap();
                      _openSettingsSheet();
                    },
                    child: const SizedBox(
                      width: 48,
                      height: 48,
                      child: Icon(
                        Icons.settings_outlined,
                        size: 22,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Floating bottom-right "Chat" compose pill button
            Positioned(
              right: 20,
              bottom: 18,
              child: KeyedSubtree(
                key: const Key('us17_drawer_new_chat_button'),
                child: BouncyPress(
                  pressedScale: 0.94,
                  child: Material(
                    color: AppColors.ink,
                    borderRadius: BorderRadius.circular(9999),
                    elevation: 0,
                    child: InkWell(
                      key: const Key('new_legal_inquiry_button'),
                      borderRadius: BorderRadius.circular(9999),
                      onTap: () {
                        InteractionFeedback.tap();
                        _startNewLegalInquiry();
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 13,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.edit_square,
                              size: 19,
                              color: AppColors.surfacePure,
                            ),
                            const SizedBox(width: 9),
                            Text(
                              _tr('Chat', 'च्याट'),
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                                color: AppColors.surfacePure,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _drawerEmptyNote(String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Text(
        text,
        style: const TextStyle(fontSize: 15, color: AppColors.textMuted),
      ),
    );
  }

  String _cleanPreviewText(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'#{1,6}\s*'), '')
        .replaceAll(RegExp(r'\*\*|__|`'), '')
        .replaceAll(RegExp(r'^\s*[-*•]\s+', multiLine: true), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned;
  }

  String _formatRelativeTime(DateTime timestamp) {
    final now = DateTime.now();
    final local = timestamp.toLocal();
    final diff = now.difference(local);
    if (diff.inMinutes < 1) return _tr('Now', 'अहिले');
    if (diff.inHours < 1) return '${diff.inMinutes}m';
    if (diff.inDays < 1 && now.day == local.day) return '${diff.inHours}h';
    if (diff.inDays < 2 &&
        now.subtract(const Duration(days: 1)).day == local.day) {
      return _tr('Yesterday', 'हिजो');
    }
    const months = <String>[
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${months[(local.month - 1).clamp(0, 11)]} ${local.day}';
  }

  Widget _buildRecentPreviewTile({
    Key? tileKey,
    required String title,
    required String lastMessage,
    required DateTime updatedAt,
    required bool pinned,
    required bool isSelected,
    bool isStreaming = false,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
  }) {
    final cleanPreview = _cleanPreviewText(lastMessage);
    final showPreview =
        cleanPreview.isNotEmpty &&
        cleanPreview.toLowerCase() != title.trim().toLowerCase();
    return BouncyPress(
      pressedScale: 0.985,
      child: InkWell(
        key: tileKey,
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          InteractionFeedback.tap();
          onTap();
        },
        onLongPress: onLongPress == null
            ? null
            : () {
                InteractionFeedback.toggle();
                onLongPress();
              },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: isSelected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  if (isStreaming) ...[
                    const SizedBox(width: 6),
                    const SizedBox(
                      width: 10,
                      height: 10,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                  if (pinned) ...[
                    const SizedBox(width: 6),
                    const Icon(
                      Icons.push_pin_outlined,
                      size: 14,
                      color: AppColors.textSecondary,
                    ),
                  ],
                  const SizedBox(width: 8),
                  Text(
                    _formatRelativeTime(updatedAt),
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ),
              if (showPreview) ...[
                const SizedBox(height: 3),
                Text(
                  cleanPreview,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.34,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSessionPreviewTile(PromptChatSessionRecord session) {
    final isSelected = session.id == _backendService.chatId;
    return _buildRecentPreviewTile(
      title: session.title,
      lastMessage: session.lastMessage,
      updatedAt: session.updatedAt,
      pinned: session.pinned,
      isSelected: isSelected,
      onTap: () => unawaited(_selectExternalSession(session.id)),
    );
  }

  Widget _buildChatThreadTile(ChatThread thread) {
    final isSelected = thread.id == _activeThreadId;
    final isStreaming = _inFlightTurns.containsKey(thread.id);
    return _buildRecentPreviewTile(
      tileKey: Key('chat_thread_tile_${thread.id}'),
      title: thread.title,
      lastMessage: thread.lastMessage,
      updatedAt: thread.updatedAt,
      pinned: thread.pinned,
      isSelected: isSelected,
      isStreaming: isStreaming,
      onTap: () => unawaited(_selectThread(thread)),
      onLongPress: () => _showThreadOptionsSheet(thread),
    );
  }

  ({String initials, String displayName, String identifier})
  _resolveUserIdentity() {
    final raw = widget.userIdentifier.trim();
    if (raw.isEmpty) {
      return (initials: '', displayName: '', identifier: '');
    }
    final localPart = raw.contains('@') ? raw.split('@').first : raw;
    final letterTokens = localPart
        .split(RegExp(r'[.\s_\-+]+'))
        .map((t) => t.replaceAll(RegExp(r'[^a-zA-Z]'), ''))
        .where((t) => t.isNotEmpty)
        .toList();
    final String initials;
    if (letterTokens.length >= 2) {
      initials = '${letterTokens[0][0]}${letterTokens[1][0]}'.toUpperCase();
    } else if (letterTokens.isNotEmpty) {
      final single = letterTokens.first;
      initials = (single.length >= 2 ? single.substring(0, 2) : single)
          .toUpperCase();
    } else {
      initials = raw.startsWith('+') && raw.length > 1
          ? raw[1].toUpperCase()
          : raw[0].toUpperCase();
    }
    final displayName = letterTokens.isNotEmpty
        ? letterTokens
              .map(
                (w) => '${w[0].toUpperCase()}${w.substring(1).toLowerCase()}',
              )
              .join(' ')
        : raw;
    return (initials: initials, displayName: displayName, identifier: raw);
  }

  Widget _buildDrawerUserProfileRow() {
    final identity = _resolveUserIdentity();
    return Row(
      key: const Key('drawer_user_profile_row'),
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: const BoxDecoration(
            color: Color(0xFFE4E4E8),
            shape: BoxShape.circle,
          ),
          alignment: Alignment.center,
          child: Text(
            identity.initials,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                identity.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              if (identity.identifier != identity.displayName)
                Text(
                  identity.identifier,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLanguageToggleFooter() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Text(
            _tr('Language', 'भाषा'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          key: const Key('language_toggle_pill'),
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: AppColors.surfaceContainer,
            borderRadius: BorderRadius.circular(9999),
            border: Border.all(color: AppColors.surfaceHighest),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildLanguageOption(
                optionKey: const Key('lang_option_en'),
                label: 'EN',
                selected: !_isNepali,
                onTap: () => unawaited(_switchLanguage('EN')),
              ),
              Container(
                width: 1,
                height: 16,
                margin: const EdgeInsets.symmetric(horizontal: 2),
                color: AppColors.outlineVariant.withValues(alpha: 0.7),
              ),
              _buildLanguageOption(
                optionKey: const Key('lang_option_np'),
                label: 'ने',
                selected: _isNepali,
                onTap: () => unawaited(_switchLanguage('NP')),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLanguageOption({
    required Key optionKey,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: optionKey,
        borderRadius: BorderRadius.circular(9999),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minWidth: 40, minHeight: 36),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? AppColors.primaryBlack : Colors.transparent,
            borderRadius: BorderRadius.circular(9999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? AppColors.surfacePure : AppColors.textOnVariant,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFrostedHeader(BuildContext scaffoldContext) {
    return Container(
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      color: AppColors.surfacePure,
      child: Row(
        children: [
          BouncyPress(
            child: IconButton(
              key: const Key('workspace_menu_button'),
              icon: const Icon(
                Icons.menu_rounded,
                color: AppColors.textPrimary,
                size: 22,
              ),
              tooltip: _tr('Menu', 'मेनु'),
              onPressed: () {
                InteractionFeedback.tap();
                if (_usesExternalPromptBackend) {
                  unawaited(_refreshRecentSessions());
                } else {
                  unawaited(_refreshThreads());
                }
                Scaffold.of(scaffoldContext).openDrawer();
              },
            ),
          ),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const WakilLogo(size: 22),
                const SizedBox(width: 7),
                Text(
                  _tr('Wakil', 'वकिल'),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.35,
                  ),
                ),
              ],
            ),
          ),
          BouncyPress(
            child: IconButton(
              key: const Key('temporary_chat_toggle_button'),
              tooltip: _isTemporaryChat
                  ? _tr('Exit temporary chat', 'अस्थायी च्याट बन्द')
                  : _tr('Temporary chat', 'अस्थायी च्याट'),
              icon: Icon(
                _isTemporaryChat
                    ? Icons.chat_bubble_rounded
                    : Icons.chat_bubble_outline_rounded,
                size: 19,
                color: _isTemporaryChat
                    ? AppColors.textPrimary
                    : AppColors.textSecondary,
              ),
              onPressed: () {
                InteractionFeedback.toggle();
                setState(() {
                  _isTemporaryChat = !_isTemporaryChat;
                  if (_isTemporaryChat) {
                    _activeThreadId = null;
                    _messages = const <ChatMessage>[];
                  }
                });
              },
            ),
          ),
          BouncyPress(
            child: IconButton(
              key: const Key('us17_new_chat_button'),
              tooltip: _tr('New chat', 'नयाँ च्याट'),
              icon: const Icon(
                Icons.edit_square,
                size: 20,
                color: AppColors.textPrimary,
              ),
              onPressed: () {
                InteractionFeedback.tap();
                _startNewLegalInquiry(closeDrawer: false);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroSection() {
    final identity = _resolveUserIdentity();
    final firstName = identity.displayName.trim().isNotEmpty
        ? identity.displayName.trim().split(RegExp(r'\s+')).first
        : '';
    final greeting = firstName.isNotEmpty
        ? _tr('Namaste, $firstName', 'नमस्ते, $firstName')
        : _tr('Namaste', 'नमस्ते');
    final isCompact = MediaQuery.sizeOf(context).height < 520;
    return Padding(
      padding: EdgeInsets.only(top: isCompact ? 6 : 24),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: AppColors.surfacePure,
              shape: BoxShape.circle,
              boxShadow: const <BoxShadow>[
                BoxShadow(
                  color: Color(0x181B2440),
                  blurRadius: 28,
                  spreadRadius: 2,
                  offset: Offset(0, 8),
                ),
              ],
              border: Border.all(color: AppColors.hairline),
            ),
            child: const WakilLogo(size: 34),
          ),
          const SizedBox(height: 20),
          ShaderMask(
            shaderCallback: (bounds) => const LinearGradient(
              colors: <Color>[
                Color(0xFF0E1016),
                Color(0xFF2B3556),
                Color(0xFF56607A),
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ).createShader(bounds),
            child: Text(
              greeting,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 34,
                height: 40 / 34,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                letterSpacing: -1.0,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _tr('Where should we start?', 'कहाँबाट सुरु गरौं?'),
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 20,
              height: 26 / 20,
              fontWeight: FontWeight.w400,
              color: AppColors.textMuted,
              letterSpacing: -0.3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSuggestedTopicsSection() {
    final prefs = _memoryService.prefs;
    final topics = _memoryService.suggestions;
    if (prefs.hideSuggestedTopics || topics.isEmpty) {
      if (prefs.hideSuggestedTopics) {
        return Align(
          alignment: Alignment.center,
          child: TextButton(
            key: const Key('restore_suggested_topics_button'),
            onPressed: () => unawaited(
              _memoryService.setHideSuggestedTopics(false, language: _language),
            ),
            child: Text(
              _tr('Show suggested topics', 'सुझाव विषय देखाउनुहोस्'),
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
          ),
        );
      }
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _tr('Suggested', 'सुझावहरू'),
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
              TextButton(
                key: const Key('hide_suggested_topics_button'),
                onPressed: () => unawaited(
                  _memoryService.setHideSuggestedTopics(
                    true,
                    language: _language,
                  ),
                ),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(0, 24),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  _tr('Hide', 'लुकाउनुहोस्'),
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (int i = 0; i < topics.length; i++)
              _buildPromptChip(
                cardKey: Key('starter_suggestion_card_$i'),
                prompt: topics[i].prompt,
                onDismiss: () => unawaited(
                  _memoryService.dismissSuggestion(
                    topics[i].key,
                    language: _language,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildPromptChip({
    required Key cardKey,
    required String prompt,
    required VoidCallback onDismiss,
  }) {
    return Material(
      key: cardKey,
      color: AppColors.surfaceLow,
      shape: const StadiumBorder(
        side: BorderSide(color: AppColors.hairline, width: 0.8),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () => _populatePrompt(prompt),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: Text(
                    prompt,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      height: 1.25,
                      fontWeight: FontWeight.w400,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Semantics(
                button: true,
                label: _tr('Remove', 'हटाउनुहोस्'),
                child: InkResponse(
                  radius: 14,
                  onTap: onDismiss,
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(
                      Icons.close_rounded,
                      size: 13,
                      color: AppColors.textMuted,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InFlightTurn {
  final String threadId;
  final bool isTemporary;
  final DateTime startedAt;
  final ChatMessage userMessage;
  ChatMessage assistantMessage;

  _InFlightTurn({
    required this.threadId,
    required this.isTemporary,
    required this.startedAt,
    required this.userMessage,
    required this.assistantMessage,
  });
}

class _NkpPrecedentSheet extends StatefulWidget {
  final NkpPrecedentItem item;
  final bool isNepali;
  final Future<Map<String, dynamic>?> Function() onLoadFull;

  const _NkpPrecedentSheet({
    required this.item,
    required this.isNepali,
    required this.onLoadFull,
  });

  @override
  State<_NkpPrecedentSheet> createState() => _NkpPrecedentSheetState();
}

class _NkpPrecedentSheetState extends State<_NkpPrecedentSheet> {
  late String _decisionLabel;
  late String _title;
  late String _domain;
  late String _snippet;
  late String _url;
  String _caseNo = '';
  String _decisionDate = '';
  String _judges = '';
  String _parties = '';
  String _relatedLaws = '';
  bool _isLoading = false;

  String _tr(String en, String np) => widget.isNepali ? np : en;

  @override
  void initState() {
    super.initState();
    _decisionLabel = widget.item.displayLabel;
    _title = widget.item.title.trim();
    _domain = widget.item.domain.trim().isNotEmpty
        ? widget.item.domain.trim()
        : 'nkp.gov.np';
    _snippet = widget.item.snippet.trim();
    _url = widget.item.url.trim();
    if (_snippet.isEmpty || _url.isEmpty) {
      _hydrate();
    }
  }

  Future<void> _hydrate() async {
    setState(() => _isLoading = true);
    try {
      final full = await widget.onLoadFull();
      if (!mounted || full == null) return;
      setState(() {
        final dec = (full['decision_id'] ?? '').toString().trim();
        final t = (full['title'] ?? '').toString().trim();
        final d = (full['domain'] ?? '').toString().trim();
        final s = (full['snippet'] ?? '').toString().trim();
        final u = (full['url'] ?? '').toString().trim();
        if (dec.isNotEmpty) _decisionLabel = dec;
        if (t.isNotEmpty) _title = t;
        if (d.isNotEmpty) _domain = d;
        if (s.isNotEmpty) _snippet = s;
        if (u.isNotEmpty) _url = u;
        _caseNo = (full['case_no'] ?? '').toString().trim();
        _decisionDate = (full['decision_date'] ?? '').toString().trim();
        _judges = (full['judges'] ?? '').toString().trim();
        _parties = (full['parties'] ?? '').toString().trim();
        _relatedLaws = (full['related_laws'] ?? '').toString().trim();
      });
    } catch (_) {
      // Keep graceful offline state.
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  String _formattedCopy() {
    final buf = StringBuffer()..writeln('Precedent: $_decisionLabel');
    if (_title.isNotEmpty && _title != _decisionLabel) {
      buf.writeln('Title: $_title');
    }
    if (_caseNo.isNotEmpty) buf.writeln('Case No.: $_caseNo');
    if (_decisionDate.isNotEmpty) buf.writeln('Decision Date: $_decisionDate');
    if (_judges.isNotEmpty) buf.writeln('Bench / Judges: $_judges');
    if (_parties.isNotEmpty) buf.writeln('Parties: $_parties');
    if (_relatedLaws.isNotEmpty) buf.writeln('Related Laws: $_relatedLaws');
    buf.writeln('Source: $_domain');
    if (_snippet.isNotEmpty) {
      buf.writeln('\nSummary / Principle:\n$_snippet');
    }
    if (_url.isNotEmpty) {
      buf.writeln('\nReference: $_url');
    }
    return buf.toString().trim();
  }

  @override
  Widget build(BuildContext context) {
    final metaLines = <String>[
      if (_caseNo.isNotEmpty) '${_tr('Case No.', 'मुद्दा नं.')}: $_caseNo',
      if (_decisionDate.isNotEmpty)
        '${_tr('Decision Date', 'फैसला मिति')}: $_decisionDate',
      if (_judges.isNotEmpty) '${_tr('Judges', 'इजलास')}: $_judges',
      if (_parties.isNotEmpty) '${_tr('Parties', 'पक्षहरू')}: $_parties',
      if (_relatedLaws.isNotEmpty)
        '${_tr('Related Laws', 'सम्बद्ध कानून')}: $_relatedLaws',
    ];
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.84,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(
            key: const Key('nkp_precedent_bottom_sheet'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: AppColors.surfaceLow,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: const Icon(
                      Icons.gavel_outlined,
                      size: 17,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SelectableText(
                          _decisionLabel,
                          key: const Key('nkp_sheet_title'),
                          style: const TextStyle(
                            fontSize: 15.5,
                            height: 1.3,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        SelectableText(
                          _domain,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: _tr('Close', 'बन्द गर्नुहोस्'),
                    icon: const Icon(Icons.close, size: 20),
                    color: AppColors.textOnVariant,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              if (_title.isNotEmpty && _title != _decisionLabel) ...[
                const SizedBox(height: 12),
                SelectableText(
                  _title,
                  style: const TextStyle(
                    fontSize: 13.5,
                    height: 1.45,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ],
              if (metaLines.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceLow,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: SelectableText(
                    metaLines.join('\n'),
                    style: const TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ],
              if (_snippet.isNotEmpty) ...[
                const SizedBox(height: 12),
                SelectableText(
                  _snippet,
                  key: const Key('nkp_sheet_snippet'),
                  style: const TextStyle(
                    fontSize: 14,
                    height: 1.55,
                    color: AppColors.textPrimary,
                  ),
                ),
              ] else if (_isLoading) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _tr(
                          'Loading Supreme Court decision details…',
                          'सर्वोच्च अदालतको नजिर विवरण लोड हुँदैछ…',
                        ),
                        style: const TextStyle(
                          fontSize: 13.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ] else ...[
                const SizedBox(height: 10),
                Text(
                  _tr(
                    'Full decision details are not available offline yet. Tap below to copy this citation.',
                    'पूर्ण फैसला विवरण हाल अफलाइनमा उपलब्ध छैन। तलको बटन थिचेर उद्धरण कपी गर्नुहोस्।',
                  ),
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
              if (_url.isNotEmpty) ...[
                const SizedBox(height: 12),
                SelectableText(
                  _url,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.accentDeep,
                  ),
                ),
              ],
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  key: const Key('nkp_sheet_copy_button'),
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: _formattedCopy()),
                    );
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          _tr(
                            'Precedent citation copied',
                            'नजिर उद्धरण कपी गरियो',
                          ),
                        ),
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                  icon: const Icon(Icons.copy_outlined, size: 16),
                  label: Text(
                    _tr(
                      'Copy Precedent & Citation',
                      'नजिर र उद्धरण कपी गर्नुहोस्',
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.ink,
                    foregroundColor: AppColors.surfacePure,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9999),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RenameThreadDialog extends StatefulWidget {
  final String initialTitle;
  final String titleText;
  final String hintText;
  final String emptyErrorText;
  final String cancelText;
  final String saveText;

  const _RenameThreadDialog({
    required this.initialTitle,
    required this.titleText,
    required this.hintText,
    required this.emptyErrorText,
    required this.cancelText,
    required this.saveText,
  });

  @override
  State<_RenameThreadDialog> createState() => _RenameThreadDialogState();
}

class _RenameThreadDialogState extends State<_RenameThreadDialog> {
  late final TextEditingController _controller;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text.trim();
    if (value.isEmpty) {
      setState(() {
        _validationError = widget.emptyErrorText;
      });
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
      backgroundColor: AppColors.surfacePure,
      surfaceTintColor: Colors.transparent,
      title: Text(
        widget.titleText,
        style: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
      ),
      content: TextField(
        key: const Key('rename_chat_input'),
        controller: _controller,
        autofocus: true,
        maxLength: 200,
        decoration: InputDecoration(
          hintText: widget.hintText,
          errorText: _validationError,
          filled: true,
          fillColor: AppColors.surfaceLow,
        ),
        onChanged: (value) {
          if (_validationError != null && value.trim().isNotEmpty) {
            setState(() {
              _validationError = null;
            });
          }
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          key: const Key('rename_chat_cancel_button'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.cancelText),
        ),
        ElevatedButton(
          key: const Key('rename_chat_confirm_button'),
          onPressed: _submit,
          child: Text(widget.saveText),
        ),
      ],
    );
  }
}
