import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../constants/app_colors.dart';
import '../../models/prompt_models.dart';
import '../../services/prompt_backend_service.dart';
import '../chat/widgets/floating_prompt_bar.dart';

/// US-14 & US-17: Citizen / Legal Advocate Main Workspace Screen
/// (Swiss / Gemini Light Monochrome).
class MainWorkspaceScreen extends StatefulWidget {
  final String userIdentifier;
  final VoidCallback onSignOut;
  final PromptBackendService? promptBackendService;

  const MainWorkspaceScreen({
    super.key,
    required this.userIdentifier,
    required this.onSignOut,
    this.promptBackendService,
  });

  @override
  State<MainWorkspaceScreen> createState() => _MainWorkspaceScreenState();
}

class _MainWorkspaceScreenState extends State<MainWorkspaceScreen> {
  final TextEditingController _queryController = TextEditingController();
  final FocusNode _queryFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  late PromptBackendService _backendService;
  late bool _ownsBackendService;
  int _lastMessageCount = 0;
  bool _lastIsSending = false;
  List<PromptChatSessionRecord> _recentSessions =
      const <PromptChatSessionRecord>[];

  static const List<({IconData icon, String prompt})> _suggestedTopics = [
    (
      icon: Icons.home_work_outlined,
      prompt: 'Analyze a residential tenancy agreement in Nepal',
    ),
    (
      icon: Icons.account_balance_outlined,
      prompt: 'Muluki Dewani Samhita guidelines on inheritance',
    ),
    (
      icon: Icons.domain_add_outlined,
      prompt: 'Procedure to register a private company in Kathmandu',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _ownsBackendService = widget.promptBackendService == null;
    _backendService = widget.promptBackendService ??
        PromptBackendService(userId: widget.userIdentifier);
    _attachBackend(_backendService);
    unawaited(_initializeWorkspaceState());
  }

  @override
  void didUpdateWidget(covariant MainWorkspaceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.promptBackendService != widget.promptBackendService) {
      _backendService.removeListener(_onBackendChanged);
      if (_ownsBackendService) {
        _backendService.dispose();
      }
      _ownsBackendService = widget.promptBackendService == null;
      _backendService = widget.promptBackendService ??
          PromptBackendService(userId: widget.userIdentifier);
      _attachBackend(_backendService);
      unawaited(_initializeWorkspaceState());
    }
  }

  @override
  void dispose() {
    _backendService.removeListener(_onBackendChanged);
    if (_ownsBackendService) {
      _backendService.dispose();
    }
    _queryController.dispose();
    _queryFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _attachBackend(PromptBackendService service) {
    _lastMessageCount = service.messages.length;
    _lastIsSending = service.isSending;
    if (service.draft.isNotEmpty && _queryController.text.isEmpty) {
      _queryController.value = TextEditingValue(
        text: service.draft,
        selection: TextSelection.collapsed(offset: service.draft.length),
      );
    }
    service.addListener(_onBackendChanged);
  }

  Future<void> _initializeWorkspaceState() async {
    await _backendService.restoreDraft();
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

  void _onBackendChanged() {
    final currentCount = _backendService.messages.length;
    final currentSending = _backendService.isSending;
    final shouldScroll =
        currentCount > _lastMessageCount || (currentSending && !_lastIsSending);
    if (currentCount != _lastMessageCount) {
      unawaited(_refreshRecentSessions());
    }
    _lastMessageCount = currentCount;
    _lastIsSending = currentSending;

    if (mounted) {
      setState(() {});
      if (shouldScroll) {
        _scheduleScrollToBottom();
      }
    }
  }

  void _scheduleScrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) {
        return;
      }
      final target = _scrollController.position.maxScrollExtent;
      _scrollController.animateTo(
        target,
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

  void _startNewConversation() {
    _queryController.clear();
    unawaited(
      _backendService
          .startNewConversation()
          .then((_) => _refreshRecentSessions()),
    );
    _queryFocusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final showThread =
        _backendService.hasMessages || _backendService.isSending;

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
                  child: showThread
                      ? _buildConversationThread()
                      : _buildIdleWorkspaceBody(),
                ),
                FloatingPromptBar(
                  controller: _queryController,
                  focusNode: _queryFocusNode,
                  backendService: _backendService,
                  onSubmit: _scheduleScrollToBottom,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildIdleWorkspaceBody() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final minBodyHeight =
            (constraints.maxHeight - 24).clamp(0.0, double.infinity);
        return SingleChildScrollView(
          padding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 12,
          ),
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

  Widget _buildConversationThread() {
    final messages = _backendService.messages;
    final itemCount = messages.length + (_backendService.isSending ? 1 : 0);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: ListView.separated(
          key: const Key('us17_conversation_thread'),
          controller: _scrollController,
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          itemCount: itemCount,
          separatorBuilder: (_, _) => const SizedBox(height: 12),
          itemBuilder: (context, index) {
            if (index >= messages.length) {
              return _buildAssistantLoadingBubble();
            }
            final message = messages[index];
            if (message.sender == 'ASSISTANT') {
              return _buildAssistantMessageBubble(message);
            }
            return _buildUserMessageBubble(message);
          },
        ),
      ),
    );
  }

  Widget _buildUserMessageBubble(PromptMessageRecord message) {
    final isVoice = message.sender == 'VOICE' ||
        message.modality == PromptInputModality.liveVoice;
    final isDictation =
        message.modality == PromptInputModality.voiceDictation;

    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Container(
          key: ValueKey<String>('us17_user_message_${message.id}'),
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
                      isVoice ? 'VOICE' : 'DICTATION',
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
                message.content,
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

  Widget _buildAssistantMessageBubble(PromptMessageRecord message) {
    return Container(
      key: ValueKey<String>('us17_assistant_message_${message.id}'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.surfaceHighest),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: const BoxDecoration(
                  color: AppColors.primaryBlack,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.balance,
                  size: 12,
                  color: AppColors.surfacePure,
                ),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Wakil Legal Reference',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.surfacePure,
                  borderRadius: BorderRadius.circular(9999),
                  border: Border.all(color: AppColors.surfaceHighest),
                ),
                child: const Text(
                  'Nepal Law',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            message.content,
            style: const TextStyle(
              fontSize: 14,
              height: 1.5,
              color: AppColors.textPrimary,
            ),
          ),
          if (message.citations.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (int i = 0; i < message.citations.length; i++)
                  Container(
                    key: ValueKey<String>('us17_citation_${message.id}_$i'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surfacePure,
                      borderRadius: BorderRadius.circular(9999),
                      border: Border.all(
                        color: AppColors.outlineVariant.withValues(alpha: 0.7),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.gavel_outlined,
                          size: 12,
                          color: AppColors.textPrimary,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            message.citations[i],
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textOnVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ],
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
      child: const Row(
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: AppColors.primaryBlack,
            ),
          ),
          SizedBox(width: 12),
          Expanded(
            child: Text(
              'Consulting Nepalese statutes...',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWorkspaceDrawer() {
    return Drawer(
      backgroundColor: AppColors.surfacePure,
      surfaceTintColor: Colors.transparent,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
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
                  const Expanded(
                    child: Text(
                      'Wakil Legal Index',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                        letterSpacing: -0.45,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                key: const Key('us17_drawer_new_chat_button'),
                onPressed: () {
                  Navigator.of(context).pop();
                  _startNewConversation();
                },
                icon: const Icon(Icons.add_comment_outlined, size: 17),
                label: const Text(
                  'New Conversation',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: const BorderSide(color: AppColors.surfaceHighest),
                  minimumSize: const Size(double.infinity, 44),
                ),
              ),
              const SizedBox(height: 16),
              const Divider(color: AppColors.surfaceHighest, height: 1),
              const SizedBox(height: 16),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'STATUTORY COLLECTIONS',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textMuted,
                          letterSpacing: 0.55,
                        ),
                      ),
                      const SizedBox(height: 12),
                      _buildDrawerTile(
                        icon: Icons.gavel_outlined,
                        title: 'Constitution of Nepal (2072)',
                        subtitle: 'Fundamental rights & state structure',
                        onTap: () {
                          Navigator.of(context).pop();
                          _populatePrompt(
                            'Fundamental rights under the Constitution of Nepal 2072',
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      _buildDrawerTile(
                        icon: Icons.menu_book_outlined,
                        title: 'Muluki Dewani Samhita',
                        subtitle: 'Civil code, property & inheritance',
                        onTap: () {
                          Navigator.of(context).pop();
                          _populatePrompt(
                            'Muluki Dewani Samhita provisions on property and tenancy',
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      _buildDrawerTile(
                        icon: Icons.policy_outlined,
                        title: 'Muluki Apradh Samhita',
                        subtitle: 'Criminal statutes & court procedures',
                        onTap: () {
                          Navigator.of(context).pop();
                          _populatePrompt(
                            'Key offenses and procedures in Muluki Apradh Samhita',
                          );
                        },
                      ),
                      if (_recentSessions.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        const Text(
                          'RECENT INQUIRIES',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textMuted,
                            letterSpacing: 0.55,
                          ),
                        ),
                        const SizedBox(height: 10),
                        for (final session in _recentSessions.take(5)) ...[
                          _buildDrawerTile(
                            icon: Icons.chat_bubble_outline,
                            title: session.title,
                            subtitle: session.lastMessage,
                            onTap: () {
                              Navigator.of(context).pop();
                              unawaited(_backendService.loadSession(session.id));
                            },
                          ),
                          const SizedBox(height: 8),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  widget.onSignOut();
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: const BorderSide(color: AppColors.surfaceHighest),
                  shape: const StadiumBorder(),
                  minimumSize: const Size(double.infinity, 48),
                ),
                child: const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.logout, size: 18),
                    SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Sign Out',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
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
                  padding: EdgeInsets.zero,
                  icon: const Icon(
                    Icons.menu,
                    color: AppColors.textPrimary,
                    size: 22,
                  ),
                  tooltip: 'Workspace Menu',
                  onPressed: () {
                    unawaited(_refreshRecentSessions());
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
                    const Flexible(
                      child: Text(
                        'Wakil',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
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
                message: 'New Chat',
                child: Material(
                  color: AppColors.surfaceLow,
                  borderRadius: BorderRadius.circular(9999),
                  child: InkWell(
                    key: const Key('us17_new_chat_button'),
                    borderRadius: BorderRadius.circular(9999),
                    onTap: _startNewConversation,
                    child: Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(9999),
                        border: Border.all(color: AppColors.surfaceHighest),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.add_comment_outlined,
                            size: 14,
                            color: AppColors.textPrimary,
                          ),
                          SizedBox(width: 5),
                          Text(
                            'New Chat',
                            style: TextStyle(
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
                  tooltip: 'Sign Out',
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
          const Text(
            'Namaste, User',
            textAlign: TextAlign.center,
            style: TextStyle(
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
            child: const Text(
              'How can I assist your legal inquiry today?',
              textAlign: TextAlign.center,
              style: TextStyle(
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
                const Flexible(
                  child: Text(
                    'Nepal Jurisprudence • Updated 2081 B.S.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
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
                const Text(
                  'Main Legal Workspace',
                  key: Key('main_workspace_title'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.1,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Role: Citizen / Legal Advocate (${widget.userIdentifier})',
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
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'SUGGESTED TOPICS',
                style: TextStyle(
                  fontSize: 11,
                  height: 14 / 11,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textMuted,
                  letterSpacing: 0.55,
                ),
              ),
              Icon(
                Icons.tune,
                size: 14,
                color: AppColors.textMuted,
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        for (int i = 0; i < _suggestedTopics.length; i++) ...[
          _buildPromptChip(
            icon: _suggestedTopics[i].icon,
            prompt: _suggestedTopics[i].prompt,
          ),
          if (i < _suggestedTopics.length - 1) const SizedBox(height: 10),
        ],
      ],
    );
  }

  Widget _buildPromptChip({
    required IconData icon,
    required String prompt,
  }) {
    return Container(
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
