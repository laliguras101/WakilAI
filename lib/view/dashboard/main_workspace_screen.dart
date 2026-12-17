import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';

import '../../constants/app_colors.dart';
import '../../models/prompt_models.dart';
import '../../services/chat_history_service.dart';
import '../../services/dictation_service.dart';
import '../../services/prompt_backend_service.dart';
import '../../services/prompt_database_service.dart';
import '../../services/session_service.dart';
import '../chat/widgets/floating_prompt_bar.dart';
import '../chat/widgets/grounding_citation_chip.dart';
import '../chat/widgets/grounding_citation_inspector_sheet.dart';
import '../chat/widgets/statute_citation_bottom_sheet.dart';
import '../chat/widgets/statutory_takeaways_card.dart';

/// US-14, US-16, US-17, US-19, US-20, US-21: Citizen / Legal Advocate Main
/// Workspace Screen (Swiss / Gemini Light Monochrome).
class MainWorkspaceScreen extends StatefulWidget {
  final String userIdentifier;
  final VoidCallback? onSignOut;
  final ChatHistoryService? chatHistoryService;
  final PromptBackendService? promptBackendService;
  final DictationService? dictationService;
  final String? userId;
  final String initialLanguage;
  final ValueChanged<String>? onLanguageChanged;

  const MainWorkspaceScreen({
    super.key,
    this.userIdentifier = 'citizen@wakil.gov.np',
    this.onSignOut,
    this.chatHistoryService,
    this.promptBackendService,
    this.dictationService,
    this.userId,
    this.initialLanguage = 'EN',
    this.onLanguageChanged,
  });

  @override
  State<MainWorkspaceScreen> createState() => _MainWorkspaceScreenState();
}

class _MainWorkspaceScreenState extends State<MainWorkspaceScreen> {
  final TextEditingController _queryController = TextEditingController();
  final TextEditingController _drawerSearchController = TextEditingController();
  final FocusNode _queryFocusNode = FocusNode();
  final ScrollController _chatScrollController = ScrollController();

  late final ChatHistoryService _chatService;
  late PromptBackendService _backendService;
  late bool _ownsBackendService;
  late DictationService _dictationService;
  late bool _ownsDictationService;
  late String _language;

  List<ChatThread> _threads = const <ChatThread>[];
  List<ChatMessage> _messages = const <ChatMessage>[];
  List<PromptChatSessionRecord> _recentSessions =
      const <PromptChatSessionRecord>[];
  PromptMessageRecord? _pendingBridgeUserMessage;
  String? _activeThreadId;
  String _drawerSearchQuery = '';
  bool _hasUserLanguageChange = false;
  int _threadsGeneration = 0;
  int _lastMessageCount = 0;
  int _lastTailContentLength = 0;
  bool _lastIsSending = false;
  Set<String> _verifiedCitationKeys = <String>{};
  Set<String> _copiedStatuteKeys = <String>{};
  String? _selectedCitationKey;

  static const List<({IconData icon, String enPrompt, String npPrompt})>
  _suggestedTopics = [
    (
      icon: Icons.home_work_outlined,
      enPrompt: 'Analyze a residential tenancy agreement in Nepal',
      npPrompt: 'नेपालमा आवासीय घरबहाल सम्झौताको विश्लेषण गर्नुहोस्',
    ),
    (
      icon: Icons.account_balance_outlined,
      enPrompt: 'Muluki Dewani Samhita guidelines on inheritance',
      npPrompt:
          'अंशबन्डा र उत्तराधिकारसम्बन्धी मुलुकी देवानी संहिता मार्गदर्शन',
    ),
    (
      icon: Icons.domain_add_outlined,
      enPrompt: 'Procedure to register a private company in Kathmandu',
      npPrompt: 'काठमाडौंमा प्राइभेट कम्पनी दर्ता गर्ने कानुनी प्रक्रिया',
    ),
  ];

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
    _initBackendService();
    if (_usesExternalPromptBackend) {
      unawaited(_initializeExternalBackendState());
    } else {
      unawaited(_hydrateWorkspace());
    }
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
    );
  }

  void _attachBackend(PromptBackendService service) {
    _lastMessageCount = service.messages.length;
    _lastTailContentLength = service.messages.isEmpty
        ? 0
        : service.messages.last.content.length;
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
      _pendingBridgeUserMessage = null;
      _verifiedCitationKeys = <String>{};
      _copiedStatuteKeys = <String>{};
      _selectedCitationKey = null;
      _initBackendService();
      if (_usesExternalPromptBackend) {
        unawaited(_initializeExternalBackendState());
      } else {
        unawaited(_hydrateWorkspace());
      }
    } else if (oldWidget.userId != widget.userId ||
        oldWidget.userIdentifier != widget.userIdentifier ||
        oldWidget.chatHistoryService != widget.chatHistoryService) {
      _verifiedCitationKeys = <String>{};
      _copiedStatuteKeys = <String>{};
      _selectedCitationKey = null;
      unawaited(_loadVerifiedCitations());
      unawaited(_loadCopiedStatutes());
    }
  }

  @override
  void dispose() {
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

  Future<void> _loadVerifiedCitations() async {
    try {
      final labels = _usesExternalPromptBackend
          ? await _backendService.loadVerifiedCitationLabels()
          : await _chatService.loadVerifiedCitationLabels(_effectiveUserId);
      if (!mounted || labels.isEmpty) {
        return;
      }
      setState(() {
        _verifiedCitationKeys = <String>{
          ..._verifiedCitationKeys,
          for (final label in labels)
            GroundingCitationExtractor.normalizeKey(label),
        };
      });
    } catch (error) {
      debugPrint('Wakil verified citations load warning: $error');
    }
  }

  Future<void> _loadCopiedStatutes() async {
    try {
      final records = _usesExternalPromptBackend
          ? await _backendService.loadRecentStatuteCopies(
              limit: PromptDatabaseService.defaultMaxStatuteCopyEntries,
            )
          : await _chatService.loadRecentStatuteCopies(
              _effectiveUserId,
              limit: PromptDatabaseService.defaultMaxStatuteCopyEntries,
            );
      if (!mounted || records.isEmpty) {
        return;
      }
      final keys = <String>{
        for (final record in records)
          if (GroundingCitationExtractor.normalizeKey(
            record.citationLabel,
          ).isNotEmpty)
            GroundingCitationExtractor.normalizeKey(record.citationLabel),
      };
      if (keys.isEmpty) {
        return;
      }
      setState(() {
        _copiedStatuteKeys = <String>{..._copiedStatuteKeys, ...keys};
      });
    } catch (error) {
      debugPrint('Wakil copied statutes load warning: $error');
    }
  }

  Future<void> _initializeExternalBackendState() async {
    await Future.wait<void>(<Future<void>>[
      _loadSavedLanguagePreference(),
      _backendService.restoreDraft(),
      _loadVerifiedCitations(),
      _loadCopiedStatutes(),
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
      _loadVerifiedCitations(),
      _loadCopiedStatutes(),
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
        _threads = loaded;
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
    final currentTailLength = _backendService.messages.isEmpty
        ? 0
        : _backendService.messages.last.content.length;
    final currentSending = _backendService.isSending;
    final isStreamingTailGrowth =
        currentCount == _lastMessageCount &&
        currentCount > 0 &&
        currentTailLength > _lastTailContentLength &&
        _isNearChatBottom();
    final shouldScroll =
        currentCount > _lastMessageCount ||
        (currentSending && !_lastIsSending) ||
        isStreamingTailGrowth;

    if (!_usesExternalPromptBackend &&
        currentSending &&
        !_lastIsSending &&
        _backendService.messages.isNotEmpty) {
      _pendingBridgeUserMessage = _backendService.messages.last;
    }
    if (_usesExternalPromptBackend && currentCount != _lastMessageCount) {
      unawaited(_refreshRecentSessions());
    }

    _lastMessageCount = currentCount;
    _lastTailContentLength = currentTailLength;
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

  Future<PromptRagReply> _bridgePromptTransport(
    String query,
    String language,
    PromptInputModality modality,
    List<PromptMessageRecord> history,
  ) async {
    final effectiveLang = (_isNepali || language == 'NP') ? 'NP' : 'EN';
    final sender = modality == PromptInputModality.liveVoice ? 'VOICE' : 'USER';
    final submitGeneration = ++_threadsGeneration;

    try {
      final result = await _chatService.appendTurn(
        _effectiveUserId,
        _activeThreadId ?? '',
        query,
        sender: sender,
        language: effectiveLang,
      );
      final persistedMessages = await _chatService.loadMessages(
        _effectiveUserId,
        result.thread.id,
      );
      final updatedThreads = await _chatService.loadThreads(_effectiveUserId);

      if (mounted) {
        setState(() {
          _pendingBridgeUserMessage = null;
          _activeThreadId = result.thread.id;
          _messages = persistedMessages;
          if (_threadsGeneration == submitGeneration) {
            _threads = updatedThreads;
          }
        });
        _scrollChatToBottom();
      }

      return PromptRagReply(
        answer: result.assistantMessage.content,
        language: result.thread.language,
        citations: result.assistantMessage.citations,
        takeaways: result.assistantMessage.takeaways,
        citationDetails: result.assistantMessage.citationDetails,
        groundingChips: result.assistantMessage.groundingChips,
      );
    } catch (error) {
      if (mounted) {
        setState(() {
          _pendingBridgeUserMessage = null;
        });
      }
      rethrow;
    }
  }

  void _scrollChatToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_chatScrollController.hasClients) {
        return;
      }
      _chatScrollController.animateTo(
        _chatScrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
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
      _pendingBridgeUserMessage = null;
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
      Navigator.of(context).pop();
    } else {
      _queryFocusNode.requestFocus();
    }
  }

  Future<void> _selectThread(ChatThread thread) async {
    Navigator.of(context).pop();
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
        _pendingBridgeUserMessage = null;
      });
      _scrollChatToBottom();
    } catch (error) {
      debugPrint('Wakil select thread warning: $error');
      _showFeedbackSnackBar(
        _tr('Unable to load this conversation.', 'यो कुराकानी लोड गर्न सकिएन।'),
        isError: true,
      );
    }
  }

  Future<void> _selectExternalSession(String sessionId) async {
    Navigator.of(context).pop();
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
          if (_activeThreadId == thread.id) {
            setState(() {
              _activeThreadId = null;
              _messages = const <ChatMessage>[];
              _pendingBridgeUserMessage = null;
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
    final hasActiveConversation = _usesExternalPromptBackend
        ? (_backendService.hasMessages || _backendService.isSending)
        : (_messages.isNotEmpty ||
              _pendingBridgeUserMessage != null ||
              _backendService.isSending);

    return Scaffold(
      key: const Key('citizen_workspace_screen'),
      backgroundColor: AppColors.surfacePure,
      drawer: _buildWorkspaceDrawer(),
      body: Builder(
        builder: (scaffoldContext) {
          return SafeArea(
            child: Column(
              children: [
                _buildFrostedHeader(scaffoldContext),
                Expanded(
                  child: hasActiveConversation
                      ? _buildActiveConversationView()
                      : _buildEmptyStarterView(),
                ),
                FloatingPromptBar(
                  controller: _queryController,
                  focusNode: _queryFocusNode,
                  backendService: _backendService,
                  dictationService: _dictationService,
                  preferredLanguage: _language,
                  onSubmit: _scrollChatToBottom,
                  hintText: _tr('Ask Wakil...', 'वकिललाई सोध्नुहोस्...'),
                  disclaimerText: _tr(
                    'Wakil provides statutory legal reference under\nNepalese law, not certified legal advocacy.',
                    'वकिलले नेपाली कानुनअन्तर्गत वैधानिक सन्दर्भ प्रदान गर्दछ,\nयो प्रमाणित कानुनी वकालत होइन।',
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildEmptyStarterView() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final minBodyHeight = (constraints.maxHeight - 24).clamp(
          0.0,
          double.infinity,
        );
        return SingleChildScrollView(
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
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeroSection(),
                  const SizedBox(height: 28),
                  _buildSuggestedTopicsSection(),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildActiveConversationView() {
    final String activeTitle;
    if (_activeThread != null && _activeThread!.title.trim().isNotEmpty) {
      activeTitle = _activeThread!.title;
    } else if (_usesExternalPromptBackend &&
        _backendService.messages.isNotEmpty) {
      final firstPrompt = _backendService.messages.first.content.trim();
      activeTitle = firstPrompt.length > 42
          ? '${firstPrompt.substring(0, 42)}...'
          : firstPrompt;
    } else {
      activeTitle = _tr('New Legal Inquiry', 'नयाँ कानुनी जिज्ञासा');
    }

    final isSending = _backendService.isSending;
    final hasStreamingAssistant = _backendService.messages.any(
      (msg) => msg.sender == 'ASSISTANT' && msg.isStreaming,
    );

    final List<Widget> threadItems = _usesExternalPromptBackend
        ? [
            for (final msg in _backendService.messages)
              _buildPromptMessageBubble(msg),
            if (isSending && !hasStreamingAssistant)
              _buildAssistantLoadingBubble(),
          ]
        : [
            for (final msg in _messages) _buildChatMessageBubble(msg),
            if (_pendingBridgeUserMessage != null)
              _buildPromptMessageBubble(_pendingBridgeUserMessage!),
            if (isSending && !hasStreamingAssistant)
              _buildAssistantLoadingBubble(),
          ];

    return Column(
      children: [
        Container(
          key: const Key('sticky_thread_header'),
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          decoration: const BoxDecoration(
            color: AppColors.surfaceCanvas,
            border: Border(bottom: BorderSide(color: AppColors.surfaceHighest)),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Row(
                children: [
                  const Icon(
                    Icons.forum_outlined,
                    size: 16,
                    color: AppColors.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      activeTitle,
                      key: const Key('active_thread_title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  InkWell(
                    key: const Key('sticky_new_chat_button'),
                    borderRadius: BorderRadius.circular(9999),
                    onTap: () => _startNewLegalInquiry(closeDrawer: false),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primaryBlack,
                        borderRadius: BorderRadius.circular(9999),
                      ),
                      child: const Text(
                        '+ NEW',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                          color: AppColors.surfacePure,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        _buildSessionContextBanner(),
        Expanded(
          child: Center(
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
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
                  itemCount: threadItems.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, index) => threadItems[index],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSessionContextBanner() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 2),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Container(
            key: const Key('active_session_context_pill'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: AppColors.surfaceContainer,
              borderRadius: BorderRadius.circular(9999),
              border: Border.all(color: AppColors.surfaceHighest),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: AppColors.primaryBlack,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    _tr(
                      'NEPAL LAW SESSION • VERIFIED',
                      'नेपाली कानुन • प्रमाणित सत्र',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.55,
                      color: AppColors.textOnVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPromptMessageBubble(PromptMessageRecord message) {
    if (message.sender == 'ASSISTANT') {
      return _buildAssistantBubble(
        bubbleKey: ValueKey<String>('us17_assistant_message_${message.id}'),
        messageId: message.id,
        content: message.content,
        citations: message.citations,
        feedback: message.feedback ?? (message.flagged ? 'down' : null),
        isStreaming: message.isStreaming,
        citationDetails: message.citationDetails,
        explicitChips: message.groundingChips,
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

  Widget _buildChatMessageBubble(ChatMessage message) {
    if (message.sender == 'ASSISTANT') {
      return _buildAssistantBubble(
        bubbleKey: ValueKey<String>('chat_assistant_message_${message.id}'),
        messageId: message.id,
        content: message.content,
        citations: message.citations,
        feedback: message.feedback ?? (message.flagged ? 'down' : null),
        isStreaming: message.isStreaming,
        citationDetails: message.citationDetails,
        explicitChips: message.groundingChips,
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
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Container(
          key: bubbleKey,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: const BoxDecoration(
            color: AppColors.primaryBlack,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(20),
              topRight: Radius.circular(20),
              bottomLeft: Radius.circular(20),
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
                      color: AppColors.surfacePure.withValues(alpha: 0.80),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isVoice
                          ? _tr('VOICE', 'आवाज')
                          : _tr('DICTATION', 'डिक्टेसन'),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                        color: AppColors.surfacePure.withValues(alpha: 0.80),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
              ],
              Text(
                content,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.45,
                  color: AppColors.surfacePure,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _handleCopyOpinion(
    String content,
    List<String> citations,
  ) async {
    final buffer = StringBuffer(content.trim());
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
    final buffer = StringBuffer()
      ..writeln('WakilAI — Legal Assessment (Nepal)')
      ..writeln(content.trim());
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

  Future<void> _handleInspectCitationChip(
    GroundingCitationChip chip, {
    String? messageId,
    List<StatuteCitationDetail> citationDetails =
        const <StatuteCitationDetail>[],
  }) async {
    final targetLabel = chip.label.trim().isNotEmpty
        ? chip.label.trim()
        : chip.displayBadge.trim();
    final normalizedKey = GroundingCitationExtractor.normalizeKey(targetLabel);
    final verifiedAt = chip.verifiedAt ?? DateTime.now().toUtc();

    setState(() {
      _selectedCitationKey = normalizedKey;
      if (normalizedKey.isNotEmpty) {
        _verifiedCitationKeys = <String>{
          ..._verifiedCitationKeys,
          normalizedKey,
        };
      }
      if (!_usesExternalPromptBackend) {
        _messages = _messages.map((msg) {
          if (messageId != null && msg.id != messageId) {
            return msg;
          }
          if (msg.groundingChips.isEmpty) {
            return msg;
          }
          var changed = false;
          final nextChips = msg.groundingChips.map((item) {
            if (GroundingCitationExtractor.normalizeKey(item.label) ==
                normalizedKey) {
              changed = true;
              return item.copyWith(
                verified: true,
                verifiedAt: item.verifiedAt ?? verifiedAt,
              );
            }
            return item;
          }).toList();
          return changed ? msg.copyWith(groundingChips: nextChips) : msg;
        }).toList(growable: false);
      }
    });

    Future<void>? persistFuture;
    if (targetLabel.isNotEmpty) {
      persistFuture = _usesExternalPromptBackend
          ? _backendService.recordCitationVerification(
              targetLabel,
              messageId: messageId,
            )
          : _chatService.verifyCitationChip(_effectiveUserId, targetLabel);
      unawaited(
        persistFuture.catchError((Object error) {
          debugPrint('Wakil citation verification warning: $error');
        }),
      );
    }

    final inspectedChip = chip.copyWith(
      verified: true,
      verifiedAt: verifiedAt,
    );
    final resolvedDetail = StatuteCitationDetail.resolveForLabel(
      citationDetails,
      targetLabel,
    );
    final hasStatuteBody =
        resolvedDetail.textNp.trim().isNotEmpty ||
        resolvedDetail.textEn.trim().isNotEmpty ||
        resolvedDetail.text.trim().isNotEmpty;
    final shouldShowStatuteSheet =
        citationDetails.isNotEmpty &&
        (hasStatuteBody || resolvedDetail.hasPrecedentNotes);

    try {
      if (shouldShowStatuteSheet) {
        await _showStatuteCitationForLabel(
          targetLabel,
          citationDetails,
          messageId: messageId,
        );
      } else {
        await showGroundingCitationInspectorSheet(
          context,
          chip: inspectedChip,
          isNepali: _isNepali,
        );
      }
      if (persistFuture != null) {
        await persistFuture.catchError((_) {});
      }
    } finally {
      if (mounted && _selectedCitationKey == normalizedKey) {
        setState(() {
          _selectedCitationKey = null;
        });
      }
    }
  }

  Future<void> _showStatuteCitationForLabel(
    String label,
    List<StatuteCitationDetail> citationDetails, {
    String? messageId,
  }) async {
    final detail = StatuteCitationDetail.resolveForLabel(
      citationDetails,
      label,
    );
    final resolvedLabel = PromptDatabaseService.resolveStatuteCopyLabel(detail);
    final copyKey = GroundingCitationExtractor.normalizeKey(
      resolvedLabel.isNotEmpty ? resolvedLabel : label,
    );
    final initiallyCopied =
        copyKey.isNotEmpty && _copiedStatuteKeys.contains(copyKey);
    final pendingCopyWrites = <Future<void>>[];

    await showStatuteCitationBottomSheet(
      context,
      detail,
      isNepali: _isNepali,
      initiallyCopied: initiallyCopied,
      onCopyRecorded: (payload, copiedNepali) {
        if (copyKey.isNotEmpty && mounted) {
          setState(() {
            _copiedStatuteKeys = <String>{..._copiedStatuteKeys, copyKey};
          });
        }
        final persistFuture = _usesExternalPromptBackend
            ? _backendService.recordStatuteCopy(
                detail,
                isNepali: copiedNepali,
                messageId: messageId ?? '',
              )
            : _chatService.recordStatuteCopy(
                userId: _effectiveUserId,
                detail: detail,
                isNepali: copiedNepali,
                messageId: messageId ?? '',
              );
        final guarded = persistFuture
            .then((_) {})
            .catchError((Object error) {
              debugPrint('Wakil statute copy persist warning: $error');
            });
        pendingCopyWrites.add(guarded);
        unawaited(guarded);
      },
    );

    if (pendingCopyWrites.isNotEmpty) {
      await Future.wait<void>(pendingCopyWrites);
    }
  }

  void _handleVerifyOpinion(
    List<String> citations, {
    List<GroundingCitationChip> groundingChips =
        const <GroundingCitationChip>[],
    List<StatuteCitationDetail> citationDetails =
        const <StatuteCitationDetail>[],
    String? messageId,
  }) {
    final effectiveChips = groundingChips.isNotEmpty
        ? groundingChips
        : GroundingCitationExtractor.extract(
            content: '',
            citations: citations,
            language: _language,
          );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surfacePure,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        final maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.72;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Padding(
              key: const Key('verify_citations_sheet'),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
              child: Column(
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
                          _tr(
                            'Statutory Grounding Verification',
                            'कानुनी स्रोत प्रमाणीकरण',
                          ),
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    effectiveChips.isEmpty
                        ? _tr(
                            'This summary uses general Nepalese constitutional and statutory principles. Verify specific sections with an advocate.',
                            'यो सार नेपालको सामान्य संवैधानिक तथा कानुनी सिद्धान्तमा आधारित छ।',
                          )
                        : _tr(
                            'Grounded against ${effectiveChips.length} Nepalese statutory reference(s). Tap any citation to inspect:',
                            '${effectiveChips.length} नेपाली कानुनी सन्दर्भहरूसँग प्रमाणित। विवरण हेर्न थिच्नुहोस्:',
                          ),
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  if (effectiveChips.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < effectiveChips.length; i++)
                              Builder(
                                builder: (_) {
                                  final chip = effectiveChips[i];
                                  final keyNorm =
                                      GroundingCitationExtractor.normalizeKey(
                                        chip.label,
                                      );
                                  final isVerified =
                                      chip.verified ||
                                      _verifiedCitationKeys.contains(keyNorm);
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 6),
                                    child: InkWell(
                                      key: ValueKey<String>(
                                        'verify_sheet_citation_$i',
                                      ),
                                      borderRadius: BorderRadius.circular(12),
                                      onTap: () {
                                        Navigator.of(sheetContext).pop();
                                        unawaited(
                                          _handleInspectCitationChip(
                                            chip,
                                            messageId: messageId,
                                            citationDetails: citationDetails,
                                          ),
                                        );
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 8,
                                        ),
                                        decoration: BoxDecoration(
                                          color: GroundingCitationChipWidget
                                              .backgroundColorFor(
                                                chip.sourceType,
                                              ),
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                          border: Border.all(
                                            color: isVerified
                                                ? AppColors.primaryBlack
                                                : AppColors.surfaceHighest,
                                            width: isVerified ? 1.2 : 1.0,
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              GroundingCitationChipWidget
                                                  .iconFor(chip.sourceType),
                                              size: 14,
                                              color: AppColors.textPrimary,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                chip.label,
                                                style: const TextStyle(
                                                  fontFamily: 'monospace',
                                                  fontFamilyFallback:
                                                      GroundingCitationChipWidget
                                                          .monospaceFontFallback,
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: AppColors.textPrimary,
                                                ),
                                              ),
                                            ),
                                            if (isVerified) ...[
                                              const SizedBox(width: 6),
                                              const Icon(
                                                Icons.verified_rounded,
                                                size: 14,
                                                color: AppColors.primaryBlack,
                                              ),
                                            ],
                                            const SizedBox(width: 4),
                                            const Icon(
                                              Icons.north_east,
                                              size: 12,
                                              color: AppColors.textSecondary,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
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
        Container(
          width: 24,
          height: 24,
          decoration: const BoxDecoration(
            color: AppColors.primaryBlack,
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.auto_awesome,
            size: 13,
            color: AppColors.surfacePure,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            _tr('Wakil AI', 'वकिल एआई'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
              letterSpacing: -0.2,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            color: AppColors.surfaceHigh,
            borderRadius: BorderRadius.circular(9999),
          ),
          child: Text(
            tagLabel,
            style: const TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: AppColors.textOnVariant,
            ),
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
    List<GroundingCitationChip>? explicitChips,
  }) {
    final parsed = StatutoryTakeawayParser.splitContent(
      content,
      citations: citations,
      explicitTakeaways: explicitTakeaways,
    );
    final sections = LegalAssessmentSections.parse(
      content,
      citations: citations,
    );
    final leadSummary = parsed.leadSummary.trim();
    final takeaways = parsed.takeaways;
    final groundingChips = GroundingCitationExtractor.extract(
      content: content,
      citations: citations,
      takeaways: takeaways,
      explicitChips: explicitChips,
      language: _language,
    );
    final disclaimerNote = parsed.disclaimerNote?.trim();
    final hasDisclaimer = disclaimerNote != null && disclaimerNote.isNotEmpty;
    final hasFallbackBody =
        leadSummary.isEmpty &&
        takeaways.isEmpty &&
        !hasDisclaimer &&
        content.trim().isNotEmpty;

    return Container(
      key: bubbleKey,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.surfaceHighest),
      ),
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
            if (leadSummary.isNotEmpty || hasFallbackBody) ...[
              const SizedBox(height: 10),
              buildFormattedLegalText(
                leadSummary.isNotEmpty ? leadSummary : content.trim(),
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
            if (takeaways.isNotEmpty) ...[
              const SizedBox(height: 12),
              StatutoryTakeawaysSection(
                messageId: messageId,
                takeaways: takeaways,
                isNepali: _isNepali,
                verifiedCitationKeys: _verifiedCitationKeys,
                groundingChips: groundingChips,
                onCitationChipTap: (chip) => unawaited(
                  _handleInspectCitationChip(
                    chip,
                    messageId: messageId,
                    citationDetails: citationDetails,
                  ),
                ),
              ),
            ],
            if (sections.nepaliSummary.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                key: ValueKey<String>('nepali_legal_summary_box_$messageId'),
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.surfaceCanvas,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.surfaceHighest),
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
                        fontSize: 13,
                        height: 1.45,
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
            if (groundingChips.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                key: ValueKey<String>('grounding_chips_cluster_$messageId'),
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (int i = 0; i < groundingChips.length; i++)
                    Builder(
                      builder: (_) {
                        final chip = groundingChips[i];
                        final normalizedKey =
                            GroundingCitationExtractor.normalizeKey(chip.label);
                        final isVerified =
                            chip.verified ||
                            _verifiedCitationKeys.contains(normalizedKey);
                        final isSelected =
                            _selectedCitationKey == normalizedKey;
                        return GroundingCitationChipWidget(
                          key: ValueKey<String>('us17_citation_${messageId}_$i'),
                          chip: chip,
                          isVerified: isVerified,
                          isSelected: isSelected,
                          isNepali: _isNepali,
                          onTap: () => unawaited(
                            _handleInspectCitationChip(
                              chip,
                              messageId: messageId,
                              citationDetails: citationDetails,
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ],
            if (!isStreaming) ...[
              const SizedBox(height: 12),
              const Divider(height: 1, color: AppColors.surfaceHighest),
              const SizedBox(height: 8),
              Wrap(
                key: ValueKey<String>('assistant_action_bar_$messageId'),
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _buildActionChipButton(
                    buttonKey: ValueKey<String>('action_copy_$messageId'),
                    icon: Icons.copy_outlined,
                    label: _tr('Copy', 'कपी'),
                    onTap: () => _handleCopyOpinion(content, citations),
                  ),
                  _buildActionChipButton(
                    buttonKey: ValueKey<String>('action_verify_$messageId'),
                    icon: Icons.verified_outlined,
                    label: _tr('Verify', 'प्रमाणित'),
                    onTap: () => _handleVerifyOpinion(
                      citations,
                      groundingChips: groundingChips,
                      citationDetails: citationDetails,
                      messageId: messageId,
                    ),
                  ),
                  _buildActionChipButton(
                    buttonKey: ValueKey<String>('action_share_$messageId'),
                    icon: Icons.share_outlined,
                    label: _tr('Share', 'सेयर'),
                    onTap: () => _handleShareOpinion(content, citations),
                  ),
                  _buildActionIconButton(
                    buttonKey: ValueKey<String>('action_thumbs_up_$messageId'),
                    icon: feedback == 'up'
                        ? Icons.thumb_up
                        : Icons.thumb_up_outlined,
                    active: feedback == 'up',
                    tooltip: _tr('Helpful', 'उपयोगी'),
                    onTap: () => _handleFeedback(messageId, 'up', feedback),
                  ),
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
    return InkWell(
      key: buttonKey,
      borderRadius: BorderRadius.circular(9999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: AppColors.surfaceLow,
          borderRadius: BorderRadius.circular(9999),
          border: Border.all(color: AppColors.surfaceHighest),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: AppColors.textPrimary),
            const SizedBox(width: 5),
            Text(
              label,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
          ],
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
        child: Container(
          padding: const EdgeInsets.all(7),
          decoration: BoxDecoration(
            color: active ? AppColors.primaryBlack : AppColors.surfaceLow,
            shape: BoxShape.circle,
            border: Border.all(
              color: active ? AppColors.primaryBlack : AppColors.surfaceHighest,
            ),
          ),
          child: Icon(
            icon,
            size: 13,
            color: active ? AppColors.surfacePure : AppColors.textPrimary,
          ),
        ),
      ),
    );
  }

  Widget _buildAssistantLoadingBubble() {
    return Container(
      key: const Key('us17_assistant_loading_bubble'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.surfaceHighest),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildAssistantBubbleHeader(
            tagLabel: _tr('Analyzing Statutes', 'ऐन विश्लेषण'),
          ),
          const SizedBox(height: 10),
          Row(
            key: const Key('chat_loading_indicator'),
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.primaryBlack,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _tr(
                    'Consulting Nepalese statutes...',
                    'नेपाली ऐन तथा संहिता विश्लेषण गरिँदै...',
                  ),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWorkspaceDrawer() {
    final pinnedThreads = _filteredThreads(pinned: true);
    final recentThreads = _filteredThreads(pinned: false);
    final pinnedSessions = _filteredSessions(pinned: true);
    final recentSessions = _filteredSessions(pinned: false);

    return Drawer(
      backgroundColor: AppColors.surfacePure,
      surfaceTintColor: Colors.transparent,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: const BoxDecoration(
                      color: AppColors.primaryBlack,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.balance,
                      color: AppColors.surfacePure,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _tr('Wakil Legal Index', 'वकिल कानुनी सूचकांक'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                        letterSpacing: -0.45,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              KeyedSubtree(
                key: const Key('us17_drawer_new_chat_button'),
                child: ElevatedButton.icon(
                  key: const Key('new_legal_inquiry_button'),
                  onPressed: () => _startNewLegalInquiry(),
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(
                    _tr('+ New Legal Inquiry', '+ नयाँ कानुनी जिज्ञासा'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primaryBlack,
                    foregroundColor: AppColors.surfacePure,
                    elevation: 0,
                    minimumSize: const Size(double.infinity, 42),
                    shape: const StadiumBorder(),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('drawer_chat_search_input'),
                controller: _drawerSearchController,
                onChanged: (value) {
                  setState(() {
                    _drawerSearchQuery = value;
                  });
                },
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textPrimary,
                ),
                decoration: InputDecoration(
                  hintText: _tr(
                    'Search legal chats...',
                    'कानुनी कुराकानी खोज्नुहोस्...',
                  ),
                  hintStyle: const TextStyle(
                    fontSize: 13,
                    color: AppColors.textMuted,
                  ),
                  prefixIcon: const Icon(
                    Icons.search,
                    size: 18,
                    color: AppColors.textSecondary,
                  ),
                  suffixIcon: _drawerSearchQuery.isNotEmpty
                      ? IconButton(
                          key: const Key('drawer_chat_search_clear'),
                          tooltip: _tr('Clear search', 'खोजी हटाउनुहोस्'),
                          icon: const Icon(
                            Icons.close,
                            size: 16,
                            color: AppColors.textSecondary,
                          ),
                          onPressed: () {
                            _drawerSearchController.clear();
                            setState(() {
                              _drawerSearchQuery = '';
                            });
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: AppColors.surfaceLow,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(9999),
                    borderSide: BorderSide.none,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(9999),
                    borderSide: BorderSide.none,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(9999),
                    borderSide: const BorderSide(
                      color: AppColors.primaryBlack,
                      width: 1.2,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              const Divider(color: AppColors.surfaceHighest, height: 1),
              const SizedBox(height: 10),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_usesExternalPromptBackend) ...[
                        if (pinnedSessions.isNotEmpty) ...[
                          Text(
                            _tr('PINNED', 'पिन गरिएका'),
                            key: const Key('drawer_pinned_section'),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textMuted,
                              letterSpacing: 0.55,
                            ),
                          ),
                          const SizedBox(height: 8),
                          for (final session in pinnedSessions.take(5)) ...[
                            _buildDrawerTile(
                              icon: Icons.push_pin,
                              title: session.title,
                              subtitle: session.lastMessage,
                              onTap: () =>
                                  unawaited(_selectExternalSession(session.id)),
                            ),
                            const SizedBox(height: 6),
                          ],
                          const SizedBox(height: 10),
                        ],
                        if (recentSessions.isNotEmpty ||
                            _drawerSearchQuery.trim().isNotEmpty) ...[
                          Text(
                            _tr('RECENT INQUIRIES', 'हालैका जिज्ञासाहरू'),
                            key: const Key('drawer_recent_section'),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textMuted,
                              letterSpacing: 0.55,
                            ),
                          ),
                          const SizedBox(height: 8),
                          if (recentSessions.isEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Text(
                                _tr(
                                  'No matching conversations.',
                                  'मिल्दो कुराकानी फेला परेन।',
                                ),
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            )
                          else
                            for (final session in recentSessions.take(5)) ...[
                              _buildDrawerTile(
                                icon: Icons.chat_bubble_outline,
                                title: session.title,
                                subtitle: session.lastMessage,
                                onTap: () => unawaited(
                                  _selectExternalSession(session.id),
                                ),
                              ),
                              const SizedBox(height: 6),
                            ],
                          const SizedBox(height: 10),
                        ],
                      ] else ...[
                        if (pinnedThreads.isNotEmpty) ...[
                          Text(
                            _tr('PINNED', 'पिन गरिएका'),
                            key: const Key('drawer_pinned_section'),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textMuted,
                              letterSpacing: 0.55,
                            ),
                          ),
                          const SizedBox(height: 8),
                          for (final thread in pinnedThreads) ...[
                            _buildChatThreadTile(thread),
                            const SizedBox(height: 6),
                          ],
                          const SizedBox(height: 10),
                        ],
                        Text(
                          _tr('RECENT INQUIRIES', 'हालैका जिज्ञासाहरू'),
                          key: const Key('drawer_recent_section'),
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textMuted,
                            letterSpacing: 0.55,
                          ),
                        ),
                        const SizedBox(height: 8),
                        if (recentThreads.isEmpty && pinnedThreads.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(
                              _drawerSearchQuery.trim().isNotEmpty
                                  ? _tr(
                                      'No matching conversations.',
                                      'मिल्दो कुराकानी फेला परेन।',
                                    )
                                  : _tr(
                                      'No past legal inquiries yet.',
                                      'अहिलेसम्म कुनै कानुनी कुराकानी छैन।',
                                    ),
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          )
                        else if (recentThreads.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(
                              _tr(
                                'No recent conversations.',
                                'हालैका कुराकानी छैनन्।',
                              ),
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          )
                        else ...[
                          for (final thread in recentThreads) ...[
                            _buildChatThreadTile(thread),
                            const SizedBox(height: 6),
                          ],
                        ],
                        const SizedBox(height: 10),
                      ],
                      Text(
                        _tr('STATUTORY COLLECTIONS', 'ऐन तथा संहिता संग्रह'),
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textMuted,
                          letterSpacing: 0.55,
                        ),
                      ),
                      const SizedBox(height: 10),
                      _buildDrawerTile(
                        icon: Icons.gavel_outlined,
                        title: _tr(
                          'Constitution of Nepal (2072)',
                          'नेपालको संविधान (२०७२)',
                        ),
                        subtitle: _tr(
                          'Fundamental rights & state structure',
                          'मौलिक हक तथा राज्य संरचना',
                        ),
                        onTap: () {
                          Navigator.of(context).pop();
                          _populatePrompt(
                            _tr(
                              'Fundamental rights under the Constitution of Nepal 2072',
                              'नेपालको संविधान २०७२ अन्तर्गतका मौलिक हकहरू',
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      _buildDrawerTile(
                        icon: Icons.menu_book_outlined,
                        title: _tr(
                          'Muluki Dewani Samhita',
                          'मुलुकी देवानी संहिता',
                        ),
                        subtitle: _tr(
                          'Civil code, property & inheritance',
                          'देवानी संहिता, सम्पत्ति र अंशबन्डा',
                        ),
                        onTap: () {
                          Navigator.of(context).pop();
                          _populatePrompt(
                            _tr(
                              'Muluki Dewani Samhita provisions on property and tenancy',
                              'सम्पत्ति र घरबहालसम्बन्धी मुलुकी देवानी संहिता व्यवस्था',
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      _buildDrawerTile(
                        icon: Icons.policy_outlined,
                        title: _tr(
                          'Muluki Apradh Samhita',
                          'मुलुकी अपराध संहिता',
                        ),
                        subtitle: _tr(
                          'Criminal statutes & court procedures',
                          'फौजदारी कसुर तथा कार्यविधि',
                        ),
                        onTap: () {
                          Navigator.of(context).pop();
                          _populatePrompt(
                            _tr(
                              'Key offenses and procedures in Muluki Apradh Samhita',
                              'मुलुकी अपराध संहिताका मुख्य कसुर र कार्यविधिहरू',
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Divider(color: AppColors.surfaceHighest, height: 1),
              const SizedBox(height: 10),
              _buildDrawerUserProfileRow(),
              const SizedBox(height: 10),
              _buildLanguageToggleFooter(),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  widget.onSignOut?.call();
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: const BorderSide(color: AppColors.surfaceHighest),
                  shape: const StadiumBorder(),
                  minimumSize: const Size(double.infinity, 42),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.logout, size: 18),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        _tr('Sign Out', 'साइन आउट'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChatThreadTile(ChatThread thread) {
    final isSelected = thread.id == _activeThreadId;
    return Material(
      color: isSelected ? AppColors.surfaceContainer : AppColors.surfaceLow,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        key: Key('chat_thread_tile_${thread.id}'),
        borderRadius: BorderRadius.circular(14),
        onTap: () => unawaited(_selectThread(thread)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          child: Row(
            children: [
              Icon(
                thread.pinned
                    ? Icons.push_pin
                    : Icons.chat_bubble_outline_rounded,
                size: 16,
                color: isSelected
                    ? AppColors.primaryBlack
                    : AppColors.textSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      thread.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: isSelected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    if (thread.lastMessage.trim().isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        thread.lastMessage,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              PopupMenuButton<String>(
                key: Key('chat_menu_${thread.id}'),
                tooltip: _tr('Conversation options', 'कुराकानी विकल्प'),
                padding: EdgeInsets.zero,
                icon: const Icon(
                  Icons.more_vert,
                  size: 18,
                  color: AppColors.textSecondary,
                ),
                color: AppColors.surfacePure,
                onSelected: (action) =>
                    unawaited(_handleThreadMenuAction(thread, action)),
                itemBuilder: (context) => <PopupMenuEntry<String>>[
                  PopupMenuItem<String>(
                    value: 'pin',
                    child: Text(
                      thread.pinned
                          ? _tr('Unpin', 'पिन हटाउनुहोस्')
                          : _tr('Pin', 'पिन गर्नुहोस्'),
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'rename',
                    child: Text(_tr('Rename', 'नाम बदल्नुहोस्')),
                  ),
                  PopupMenuItem<String>(
                    value: 'delete',
                    child: Text(
                      _tr('Delete', 'मेटाउनुहोस्'),
                      style: const TextStyle(color: AppColors.crimsonError),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  ({String initials, String displayName, String identifier})
  _resolveUserIdentity() {
    final raw = widget.userIdentifier.trim();
    if (raw.isEmpty) {
      return (
        initials: 'W',
        displayName: _tr('Legal User', 'कानुनी प्रयोगकर्ता'),
        identifier: 'citizen@wakil.gov.np',
      );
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
            color: Color(0xFFE3E1EC),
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

  Widget _buildDrawerTile({
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
  }) {
    return Material(
      color: AppColors.surfaceLow,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Icon(icon, size: 18, color: AppColors.textPrimary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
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
          ),
        ),
      ),
    );
  }

  Widget _buildFrostedHeader(BuildContext scaffoldContext) {
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Container(
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: AppColors.surfacePure.withValues(alpha: 0.80),
            boxShadow: [
              BoxShadow(
                color: AppColors.primaryBlack.withValues(alpha: 0.04),
                blurRadius: 8,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Row(
            children: [
              SizedBox(
                width: 40,
                height: 40,
                child: IconButton(
                  key: const Key('workspace_menu_button'),
                  padding: EdgeInsets.zero,
                  icon: const Icon(
                    Icons.menu,
                    color: AppColors.textPrimary,
                    size: 22,
                  ),
                  tooltip: _tr('Workspace Menu', 'कार्यक्षेत्र मेनु'),
                  onPressed: () {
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
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 24,
                      height: 24,
                      decoration: const BoxDecoration(
                        color: AppColors.primaryBlack,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.balance,
                        color: AppColors.surfacePure,
                        size: 14,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        _tr('Wakil', 'वकिल'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                          letterSpacing: -0.45,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Tooltip(
                message: _tr('New Chat', 'नयाँ च्याट'),
                child: Material(
                  color: AppColors.surfaceLow,
                  borderRadius: BorderRadius.circular(9999),
                  child: InkWell(
                    key: const Key('us17_new_chat_button'),
                    borderRadius: BorderRadius.circular(9999),
                    onTap: () => _startNewLegalInquiry(closeDrawer: false),
                    child: Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(9999),
                        border: Border.all(color: AppColors.surfaceHighest),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.add_comment_outlined,
                            size: 14,
                            color: AppColors.textPrimary,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            _tr('New Chat', 'नयाँ च्याट'),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width: 32,
                height: 32,
                decoration: const BoxDecoration(
                  color: AppColors.primaryBlack,
                  shape: BoxShape.circle,
                ),
                child: IconButton(
                  key: const Key('workspace_sign_out_button'),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 32,
                    height: 32,
                  ),
                  icon: const Icon(
                    Icons.logout,
                    size: 15,
                    color: AppColors.surfacePure,
                  ),
                  onPressed: widget.onSignOut,
                  tooltip: _tr('Sign Out', 'साइन आउट'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeroSection() {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: AppColors.surfaceLow,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: AppColors.primaryBlack.withValues(alpha: 0.05),
                  blurRadius: 1,
                  offset: const Offset(0, 1),
                ),
              ],
            ),
            child: const Icon(
              Icons.auto_awesome,
              size: 24,
              color: AppColors.primaryBlack,
            ),
          ),
          const SizedBox(height: 20),
          Text(
            _tr('Namaste, User', 'नमस्ते, प्रयोगकर्ता'),
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 32,
              height: 38 / 32,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
              letterSpacing: -0.8,
            ),
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280),
            child: Text(
              _tr(
                'How can I assist your legal inquiry today?',
                'आज म तपाईंको कानुनी जिज्ञासामा कसरी मद्दत गर्न सक्छु?',
              ),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 16,
                height: 24 / 16,
                fontWeight: FontWeight.w400,
                color: AppColors.textOnVariant,
                letterSpacing: -0.16,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.surfaceContainer,
              borderRadius: BorderRadius.circular(9999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: AppColors.primaryBlack,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    _tr(
                      'Nepal Jurisprudence • Updated 2081 B.S.',
                      'नेपाल न्यायशास्त्र • अद्यावधिक २०८१ वि.सं.',
                    ),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 11,
                      height: 14 / 11,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textOnVariant,
                      letterSpacing: 0.44,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.surfaceCanvas,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.surfaceHighest),
            ),
            child: Column(
              children: [
                Text(
                  _tr('Main Legal Workspace', 'मुख्य कानुनी कार्यक्षेत्र'),
                  key: const Key('main_workspace_title'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.1,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${_tr('Role: Citizen / Legal Advocate', 'भूमिका: नागरिक / कानुनी अधिवक्ता')} (${widget.userIdentifier})',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSuggestedTopicsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _tr('SUGGESTED TOPICS', 'सुझाव गरिएका विषयहरू'),
                style: const TextStyle(
                  fontSize: 11,
                  height: 14 / 11,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textMuted,
                  letterSpacing: 0.55,
                ),
              ),
              const Icon(Icons.tune, size: 14, color: AppColors.textMuted),
            ],
          ),
        ),
        const SizedBox(height: 8),
        for (int i = 0; i < _suggestedTopics.length; i++) ...[
          _buildPromptChip(
            cardKey: Key('starter_suggestion_card_$i'),
            icon: _suggestedTopics[i].icon,
            prompt: _tr(
              _suggestedTopics[i].enPrompt,
              _suggestedTopics[i].npPrompt,
            ),
          ),
          if (i < _suggestedTopics.length - 1) const SizedBox(height: 10),
        ],
      ],
    );
  }

  Widget _buildPromptChip({
    required Key cardKey,
    required IconData icon,
    required String prompt,
  }) {
    return Container(
      key: cardKey,
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(9999),
        boxShadow: [
          BoxShadow(
            color: AppColors.primaryBlack.withValues(alpha: 0.05),
            blurRadius: 1,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(9999),
          onTap: () => _populatePrompt(prompt),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Row(
              children: [
                Icon(icon, size: 18, color: AppColors.textOnVariant),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    prompt,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      height: 21 / 14,
                      fontWeight: FontWeight.w400,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(
                  Icons.arrow_forward,
                  size: 14,
                  color: AppColors.textSecondary,
                ),
              ],
            ),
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
