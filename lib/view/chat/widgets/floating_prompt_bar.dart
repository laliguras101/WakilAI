import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../constants/app_colors.dart';
import '../../../models/prompt_models.dart';
import '../../../services/dictation_service.dart';
import '../../../services/gemini_live_service.dart';
import '../../../services/interaction_feedback.dart';
import '../../../services/prompt_backend_service.dart';
import '../../widgets/bouncy_press.dart';

/// Optional speech-to-text capture hook returning a spoken transcript string.
typedef PromptDictationCallback = Future<String?> Function();

/// US-17: Floating Prompt Bar (Swiss / Gemini Light Monochrome, Figma 29:52).
///
/// Supports multiline English, Nepali Devanagari, and Nepglish legal queries,
/// live focus border highlight, detected script pill (`EN` / `नेपाली` /
/// `Nepglish`), single-modality Mic dictation with an interactive dictation
/// banner, dynamic Send vs 4-bar Live Voice waveform action button, and a
/// monochrome Live Voice modal sheet.
class FloatingPromptBar extends StatefulWidget {
  /// Controller bound to the prompt `TextField`.
  final TextEditingController controller;

  /// Focus node bound to the prompt `TextField` and capsule border animation.
  final FocusNode focusNode;

  /// Coordinates draft persistence, script detection, dictation, and RAG send.
  final PromptBackendService backendService;

  /// Optional callback invoked after [backendService.submitPrompt] or
  /// [backendService.submitLiveVoicePrompt] completes.
  final VoidCallback? onSubmit;

  /// Optional speech-to-text hook invoked by the dictation banner's Transcribe
  /// action when a native recognizer is connected.
  final PromptDictationCallback? onRequestDictation;

  /// Optional US-18 speech-to-text service coordinating live EN/NP dictation
  /// and `VOICE` persistence.
  final DictationService? dictationService;

  /// Localized placeholder text shown in the prompt `TextField`.
  final String hintText;

  /// Localized legal disclaimer displayed beneath the prompt capsule.
  final String disclaimerText;

  /// Active UI language code (`'EN'` or `'NP'`).
  final String preferredLanguage;

  /// Optional user identifier forwarded to Gemini Live for per-user memory.
  final String? userId;

  /// Active chat thread identifier forwarded to Gemini Live for memory indexing.
  final String? chatId;

  /// When true, Live sessions skip reading/writing memory and past-chat indexing.
  final bool temporaryChat;

  /// Invoked when Gemini Live saves/replaces/removes a memory (for Undo pill).
  final ValueChanged<Map<String, dynamic>>? onMemoryEvent;

  /// Invoked when Gemini Live calls `draft_canvas_document` to open Canvas.
  final ValueChanged<Map<String, dynamic>>? onCanvasDoc;

  /// Invoked after each completed Gemini Live voice/video turn so it appears
  /// directly inside the normal chat conversation thread & Recent Chats.
  final void Function(String userText, String assistantText)? onLiveTurnCompleted;

  /// Rich variant carrying citations, NKP precedents, web results, tool steps,
  /// and Canvas drafts gathered during the completed Live turn.
  final void Function(String userText, String assistantText, LiveTurnMeta meta)?
      onLiveTurnCompletedWithMeta;

  /// Invoked when the user taps a drafted Canvas doc chip inside the Live overlay.
  final ValueChanged<Map<String, dynamic>>? onOpenLiveCanvasDoc;

  /// Supplies the active chat's full message history (text + prior voice turns)
  /// so reopening Wakil Live seamlessly continues the conversation.
  final List<Map<String, String>> Function()? chatHistoryProvider;

  /// Invoked when the user chooses "Create document (Canvas)" inside `+`.
  final VoidCallback? onCreateDocument;

  /// Invoked when the user taps "Extract" on a text-mode attachment chip.
  final ValueChanged<LiveAttachment>? onExtractAttachment;

  /// Invoked whenever text-mode attachments change (images, PDFs, files).
  final ValueChanged<List<LiveAttachment>>? onAttachmentsChanged;

  static const String _defaultHintEn = 'Ask Wakil...';
  static const String _defaultDisclaimerEn =
      'Wakil can make mistakes. Verify important legal facts.';

  /// Creates a [FloatingPromptBar].
  const FloatingPromptBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.backendService,
    this.onSubmit,
    this.onRequestDictation,
    this.dictationService,
    this.hintText = _defaultHintEn,
    this.disclaimerText = _defaultDisclaimerEn,
    this.preferredLanguage = 'EN',
    this.userId,
    this.chatId,
    this.temporaryChat = false,
    this.onMemoryEvent,
    this.onCanvasDoc,
    this.onLiveTurnCompleted,
    this.onLiveTurnCompletedWithMeta,
    this.onOpenLiveCanvasDoc,
    this.chatHistoryProvider,
    this.onCreateDocument,
    this.onExtractAttachment,
    this.onAttachmentsChanged,
  });

  @override
  State<FloatingPromptBar> createState() => FloatingPromptBarState();
}

class FloatingPromptBarState extends State<FloatingPromptBar>
    with SingleTickerProviderStateMixin {
  late String _lastBackendDraft;
  bool _isSyncingFromBackend = false;
  String _preDictationDraft = '';
  bool _isLiveMode = false;
  final List<LiveAttachment> _textAttachments = <LiveAttachment>[];
  late final GeminiLiveService _liveService;
  late final AnimationController _livePulseController;

  /// Public hook to enter inline Live mode (used by starter quick chips).
  Future<void> enterLiveMode() => _enterInlineLiveMode();

  /// Public hook to pick a file/image/PDF directly into the prompt bar.
  Future<void> pickAttachment({List<String>? mimeTypes}) async {
    final picked = await GeminiLiveService.pickFile(mimeTypes: mimeTypes);
    if (picked == null || !mounted) return;
    setState(() {
      _textAttachments.add(picked);
    });
    widget.onAttachmentsChanged?.call(
      List<LiveAttachment>.unmodifiable(_textAttachments),
    );
  }

  /// Opens the clean minimal Gemini-style attachment picker sheet.
  Future<void> openAttachmentSheet({
    bool sendToLive = false,
    BuildContext? sheetContext,
  }) async {
    await showModalBottomSheet<void>(
      context: sheetContext ?? context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfacePure,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetCtx) {
        void choose(List<String>? mimes) {
          Navigator.of(sheetCtx).pop();
          if (sendToLive) {
            unawaited(_liveService.pickAndSendFile(mimeTypes: mimes));
          } else {
            unawaited(pickAttachment(mimeTypes: mimes));
          }
        }

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  key: const Key('attach_option_image'),
                  leading: const Icon(
                    Icons.image_outlined,
                    color: AppColors.textPrimary,
                  ),
                  title: Text(
                    _tr('Image or photo', 'फोटो वा छवि'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  onTap: () => choose(const ['image/*']),
                ),
                ListTile(
                  key: const Key('attach_option_pdf'),
                  leading: const Icon(
                    Icons.picture_as_pdf_outlined,
                    color: AppColors.textPrimary,
                  ),
                  title: Text(
                    _tr('PDF document', 'PDF कागजात'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  onTap: () => choose(const ['application/pdf', 'text/*']),
                ),
                ListTile(
                  key: const Key('attach_option_file'),
                  leading: const Icon(
                    Icons.insert_drive_file_outlined,
                    color: AppColors.textPrimary,
                  ),
                  title: Text(
                    _tr('Any file or video', 'कुनै फाइल वा भिडियो'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  onTap: () => choose(null),
                ),
                if (!sendToLive && widget.onCreateDocument != null) ...[
                  const Divider(color: AppColors.hairline, height: 8),
                  ListTile(
                    key: const Key('attach_option_canvas'),
                    leading: const Icon(
                      Icons.description_outlined,
                      color: AppColors.textPrimary,
                    ),
                    title: Text(
                      _tr('Create document (Canvas)', 'कागजात बनाउनुहोस् (क्यान्भास)'),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      widget.onCreateDocument!();
                    },
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  bool get _isNepali =>
      PromptBackendService.normalizeLanguageCode(widget.preferredLanguage) ==
      'NP';

  String _tr(String en, String np) => _isNepali ? np : en;

  String get _effectiveHintText =>
      (_isNepali && widget.hintText == FloatingPromptBar._defaultHintEn)
          ? 'वकिललाई सोध्नुहोस्...'
          : widget.hintText;

  String get _effectiveDisclaimerText =>
      (_isNepali &&
              widget.disclaimerText == FloatingPromptBar._defaultDisclaimerEn)
          ? 'वकिलले गल्ती गर्न सक्छ। मुख्य कानुनी तथ्य जाँच्नुहोस्।'
          : widget.disclaimerText;

  String _localizeError(String rawError) {
    if (!_isNepali) {
      return rawError;
    }
    if (rawError == 'Please enter a legal question before sending.') {
      return 'कृपया कानुनी प्रश्न लेख्नुहोस् वा माइक्रोफोन थिच्नुहोस्।';
    }
    return rawError;
  }

  @override
  void initState() {
    super.initState();
    _lastBackendDraft = widget.backendService.draft;
    _liveService = GeminiLiveService();
    _liveService.onMemoryEvent = widget.onMemoryEvent;
    _liveService.onCanvasDoc = widget.onCanvasDoc;
    _liveService.onTurnCompleted = widget.onLiveTurnCompleted;
    _liveService.onTurnCompletedWithMeta = widget.onLiveTurnCompletedWithMeta;
    _liveService.addListener(_onLiveChanged);
    _livePulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    widget.backendService.setPreferredLanguage(
      widget.preferredLanguage,
      notify: false,
    );
    _attachListeners(
      widget.focusNode,
      widget.controller,
      widget.backendService,
      widget.dictationService,
    );
    _reconcileInitialDraft();
  }

  @override
  void didUpdateWidget(covariant FloatingPromptBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChanged);
      widget.focusNode.addListener(_onFocusChanged);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    if (oldWidget.backendService != widget.backendService) {
      oldWidget.backendService.removeListener(_onBackendChanged);
      _lastBackendDraft = widget.backendService.draft;
      widget.backendService.setPreferredLanguage(
        widget.preferredLanguage,
        notify: false,
      );
      widget.backendService.addListener(_onBackendChanged);
      _reconcileInitialDraft();
    } else if (oldWidget.preferredLanguage != widget.preferredLanguage) {
      widget.backendService.setPreferredLanguage(
        widget.preferredLanguage,
        notify: false,
      );
    }
    if (oldWidget.onMemoryEvent != widget.onMemoryEvent) {
      _liveService.onMemoryEvent = widget.onMemoryEvent;
    }
    if (oldWidget.onCanvasDoc != widget.onCanvasDoc) {
      _liveService.onCanvasDoc = widget.onCanvasDoc;
    }
    if (oldWidget.onLiveTurnCompleted != widget.onLiveTurnCompleted) {
      _liveService.onTurnCompleted = widget.onLiveTurnCompleted;
    }
    if (oldWidget.onLiveTurnCompletedWithMeta !=
        widget.onLiveTurnCompletedWithMeta) {
      _liveService.onTurnCompletedWithMeta = widget.onLiveTurnCompletedWithMeta;
    }
    if (oldWidget.chatId != widget.chatId) {
      _liveService.updateActiveChatId(widget.chatId);
    }
    if (oldWidget.dictationService != widget.dictationService) {
      oldWidget.dictationService?.removeListener(_onDictationChanged);
      widget.dictationService?.addListener(_onDictationChanged);
    }
  }

  @override
  void dispose() {
    _liveService.removeListener(_onLiveChanged);
    _liveService.dispose();
    _livePulseController.dispose();
    _detachListeners(
      widget.focusNode,
      widget.controller,
      widget.backendService,
      widget.dictationService,
    );
    super.dispose();
  }

  void _onLiveChanged() {
    if (!mounted) {
      return;
    }
    final active = _liveService.isActive;
    if (active && !_livePulseController.isAnimating) {
      _livePulseController.repeat(reverse: true);
    } else if (!active && _livePulseController.isAnimating) {
      _livePulseController.stop();
      _livePulseController.value = 0;
    }
    setState(() {});
  }

  void _attachListeners(
    FocusNode focusNode,
    TextEditingController controller,
    PromptBackendService backendService,
    DictationService? dictationService,
  ) {
    focusNode.addListener(_onFocusChanged);
    controller.addListener(_onControllerChanged);
    backendService.addListener(_onBackendChanged);
    dictationService?.addListener(_onDictationChanged);
  }

  void _detachListeners(
    FocusNode focusNode,
    TextEditingController controller,
    PromptBackendService backendService,
    DictationService? dictationService,
  ) {
    focusNode.removeListener(_onFocusChanged);
    controller.removeListener(_onControllerChanged);
    backendService.removeListener(_onBackendChanged);
    dictationService?.removeListener(_onDictationChanged);
  }

  void _onDictationChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _reconcileInitialDraft() {
    final backendDraft = widget.backendService.draft;
    if (backendDraft.isNotEmpty && widget.controller.text.isEmpty) {
      _applyControllerText(backendDraft);
    } else if (widget.controller.text.isNotEmpty && backendDraft.isEmpty) {
      _lastBackendDraft = widget.controller.text;
      unawaited(widget.backendService.updateDraft(widget.controller.text));
    }
  }

  void _applyControllerText(String value) {
    _isSyncingFromBackend = true;
    widget.controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    _isSyncingFromBackend = false;
  }

  void _onFocusChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onControllerChanged() {
    if (_isSyncingFromBackend) {
      return;
    }
    final currentText = widget.controller.text;
    if (currentText != _lastBackendDraft) {
      _lastBackendDraft = currentText;
      unawaited(widget.backendService.updateDraft(currentText));
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _onBackendChanged() {
    final nextDraft = widget.backendService.draft;
    if (nextDraft != _lastBackendDraft) {
      _lastBackendDraft = nextDraft;
      if (widget.controller.text != nextDraft) {
        _applyControllerText(nextDraft);
      }
    }
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _handleSubmit() async {
    if (widget.backendService.isSending) {
      return;
    }
    final text = widget.controller.text;
    if (text.trim().isEmpty) {
      await widget.backendService.submitPrompt(text, widget.preferredLanguage);
      return;
    }
    final isVoiceDictated =
        widget.backendService.modality == PromptInputModality.voiceDictation ||
        widget.backendService.isDictating;
    final dictation = widget.dictationService;
    if (dictation != null && dictation.snapshot.isActive) {
      await dictation.stopDictation();
    }
    final reply = await widget.backendService.submitPrompt(
      text,
      widget.preferredLanguage,
    );
    if (reply != null) {
      if (dictation != null && isVoiceDictated) {
        unawaited(
          dictation.recordVoiceInquiry(
            content: text,
            userIdentifier: widget.backendService.userId,
            chatId: widget.backendService.chatId,
            isVoiceOrigin: true,
          ),
        );
      }
      widget.onSubmit?.call();
      if (_textAttachments.isNotEmpty && mounted) {
        setState(() {
          _textAttachments.clear();
        });
        widget.onAttachmentsChanged?.call(const <LiveAttachment>[]);
      }
    }
  }

  void _handleMicToggle() {
    InteractionFeedback.toggle();
    widget.backendService.toggleMicDictation();
    final dictation = widget.dictationService;
    if (widget.backendService.isDictating) {
      widget.focusNode.requestFocus();
      if (dictation != null) {
        _preDictationDraft = widget.controller.text;
        unawaited(_startLiveDictation(dictation));
      }
    } else if (dictation != null && dictation.snapshot.isActive) {
      unawaited(dictation.stopDictation());
    }
  }

  Future<void> _startLiveDictation(DictationService dictation) async {
    await dictation.startDictation(
      existingDraft: _preDictationDraft,
      onTranscriptApplied: (mergedText, isFinal) {
        if (!mounted) {
          return;
        }
        _lastBackendDraft = mergedText;
        _applyControllerText(mergedText);
        unawaited(widget.backendService.updateDraft(mergedText));
        if (isFinal) {
          widget.focusNode.requestFocus();
        }
      },
    );
  }

  Future<void> _handleCancelDictation() async {
    final dictation = widget.dictationService;
    if (dictation != null) {
      await dictation.cancelDictation();
      if (mounted && widget.controller.text != _preDictationDraft) {
        _lastBackendDraft = _preDictationDraft;
        _applyControllerText(_preDictationDraft);
        unawaited(widget.backendService.updateDraft(_preDictationDraft));
      }
    }
    if (widget.backendService.isDictating) {
      widget.backendService.toggleMicDictation();
    }
  }

  Future<void> _insertDictationPhrase(String phrase) async {
    await widget.backendService.appendDictationTranscript(phrase);
    widget.focusNode.requestFocus();
  }

  Future<void> _handleTranscribeAction() async {
    String? spoken;
    if (widget.onRequestDictation != null) {
      spoken = await widget.onRequestDictation!();
    } else {
      final dictation = widget.dictationService;
      if (dictation != null) {
        if (dictation.snapshot.isActive) {
          await dictation.stopDictation();
          if (widget.controller.text.trim().isNotEmpty) {
            widget.focusNode.requestFocus();
            return;
          }
        } else {
          _preDictationDraft = widget.controller.text;
          await _startLiveDictation(dictation);
          if (dictation.snapshot.status == DictationStatus.completed ||
              dictation.snapshot.status == DictationStatus.error) {
            return;
          }
        }
      }
    }
    final transcript = spoken?.trim();
    if (transcript != null && transcript.isNotEmpty) {
      await _insertDictationPhrase(transcript);
    }
  }

  Future<void> _enterInlineLiveMode() async {
    if (widget.backendService.isSending || _isLiveMode) {
      return;
    }
    InteractionFeedback.liveStart();
    widget.focusNode.unfocus();
    widget.backendService.startLiveVoice();
    setState(() {
      _isLiveMode = true;
    });
    await _liveService.start(
      language: widget.preferredLanguage,
      userId: widget.userId,
      chatId: widget.chatId,
      temporaryChat: widget.temporaryChat,
      chatHistory: widget.chatHistoryProvider?.call() ?? const [],
    );
  }

  Future<void> _exitInlineLiveMode() async {
    InteractionFeedback.liveEnd();
    await _liveService.stop();
    if (!mounted) {
      return;
    }
    setState(() {
      _isLiveMode = false;
    });
    widget.backendService.stopLiveVoice();
  }

  Future<void> _retryInlineLive() async {
    _liveService.clearError();
    await _liveService.start(
      language: widget.preferredLanguage,
      userId: widget.userId,
      chatId: widget.chatId,
      temporaryChat: widget.temporaryChat,
      chatHistory: widget.chatHistoryProvider?.call() ?? const [],
    );
  }

  bool _videoFullScreenOpen = false;

  Future<void> _openFullScreenVideo() async {
    if (_videoFullScreenOpen || !_liveService.isVideoActive) {
      return;
    }
    setState(() {
      _videoFullScreenOpen = true;
    });
    try {
      await Navigator.of(context).push<void>(
        PageRouteBuilder<void>(
          opaque: true,
          transitionDuration: const Duration(milliseconds: 260),
          reverseTransitionDuration: const Duration(milliseconds: 210),
          pageBuilder: (routeCtx, _, _) {
            return _FullScreenLiveVideoPage(
              liveService: _liveService,
              isNepali: _isNepali,
              onAttach: (ctx) => unawaited(
                openAttachmentSheet(sendToLive: true, sheetContext: ctx),
              ),
              onEndLive: () => unawaited(_exitInlineLiveMode()),
            );
          },
          transitionsBuilder: (_, animation, _, child) {
            final curved = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeInCubic,
            );
            return FadeTransition(
              opacity: curved,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
                child: child,
              ),
            );
          },
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _videoFullScreenOpen = false;
        });
      } else {
        _videoFullScreenOpen = false;
      }
    }
  }

  /// Renders the Gemini-style inline Live mode directly inside the prompt bar:
  /// no modal sheet, live camera preview, file attachments, transcript pill,
  /// audio-reactive waveform orb, mute, video, attach, and end controls.
  Widget _buildInlineLivePromptBar() {
    final status = _liveService.status;
    final isError = status == GeminiLiveStatus.error;
    final isConnecting = status == GeminiLiveStatus.connecting;
    final isSpeaking = status == GeminiLiveStatus.speaking;
    final isMuted = _liveService.isMuted;
    final isVideoOn = _liveService.isVideoActive;
    final videoTextureId = _liveService.videoTextureId;
    final videoQuarterTurns = (_liveService.videoRotationDegrees ~/ 90) % 4;
    final videoMirrored = _liveService.videoMirrored;
    final videoWidth = _liveService.videoWidth.toDouble();
    final videoHeight = _liveService.videoHeight.toDouble();
    final attachments = _liveService.attachments;
    final userText = _liveService.userTranscript.trim();
    final assistantText = _liveService.assistantTranscript.trim();

    final String statusLabel = switch (status) {
      GeminiLiveStatus.connecting => _tr('Connecting…', 'जडान हुँदैछ…'),
      GeminiLiveStatus.listening =>
        isMuted
            ? _tr('Mic muted', 'माइक म्युट छ')
            : _tr('Listening…', 'सुनिँदैछ…'),
      GeminiLiveStatus.speaking => _tr('Wakil speaking…', 'वकिल बोल्दैछ…'),
      GeminiLiveStatus.error =>
        _liveService.errorMessage ??
            _tr('Live unavailable', 'लाइभ उपलब्ध छैन'),
      GeminiLiveStatus.idle => _tr('Live ready', 'लाइभ तयार छ'),
    };

    final screenHeight = MediaQuery.sizeOf(context).height;
    final isCompactHeight = screenHeight < 520;
    final previewWidth = isCompactHeight ? 96.0 : 140.0;
    final previewHeight = isCompactHeight ? 116.0 : 186.0;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        isCompactHeight ? 4 : 8,
        16,
        isCompactHeight ? 6 : 12,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            key: const Key('us17_live_inline_bar'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Live camera mini preview pill (appears only when video is active).
              if (isVideoOn) ...[
                Align(
                  alignment: Alignment.centerRight,
                  child: GestureDetector(
                    onTap: _openFullScreenVideo,
                    child: Container(
                      key: const Key('us17_live_video_preview'),
                      width: previewWidth,
                      height: previewHeight,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: const Color(0xFF0E0F14),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: const Color(0x33FFFFFF)),
                        boxShadow: const <BoxShadow>[
                          BoxShadow(
                            color: Color(0x40000000),
                            blurRadius: 20,
                            offset: Offset(0, 8),
                          ),
                        ],
                      ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (videoTextureId != null && !_videoFullScreenOpen)
                            _buildCameraTextureView(
                              textureId: videoTextureId,
                              quarterTurns: videoQuarterTurns,
                              mirrored: videoMirrored,
                              width: videoWidth,
                              height: videoHeight,
                            )
                          else
                            const Center(
                              child: SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white70,
                                ),
                              ),
                            ),
                          Positioned(
                            top: 8,
                            left: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.62),
                                borderRadius: BorderRadius.circular(9999),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.fiber_manual_record,
                                    size: 8,
                                    color: Color(0xFFFF4D4F),
                                  ),
                                  SizedBox(width: 4),
                                  Text(
                                    'LIVE',
                                    style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Positioned(
                            bottom: 6,
                            left: 6,
                            child: Material(
                              color: Colors.black.withValues(alpha: 0.58),
                              shape: const CircleBorder(),
                              child: InkWell(
                                key: const Key('us17_live_video_expand_button'),
                                customBorder: const CircleBorder(),
                                onTap: _openFullScreenVideo,
                                child: const Padding(
                                  padding: EdgeInsets.all(6),
                                  child: Icon(
                                    Icons.open_in_full_rounded,
                                    size: 14,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            bottom: 6,
                            right: 6,
                            child: Material(
                              color: Colors.black.withValues(alpha: 0.58),
                              shape: const CircleBorder(),
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: () =>
                                    unawaited(_liveService.switchCamera()),
                                child: const Padding(
                                  padding: EdgeInsets.all(6),
                                  child: Icon(
                                    Icons.flip_camera_android_rounded,
                                    size: 16,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            top: 6,
                            right: 6,
                            child: Material(
                              color: Colors.black.withValues(alpha: 0.58),
                              shape: const CircleBorder(),
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: () =>
                                    unawaited(_liveService.stopVideo()),
                                child: const Padding(
                                  padding: EdgeInsets.all(5),
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 14,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
              // Attached files strip (images, PDFs, videos, docs).
              if (attachments.isNotEmpty) ...[
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (int i = 0; i < attachments.length; i++) ...[
                        _buildLiveAttachmentChip(attachments[i], i),
                        if (i < attachments.length - 1) const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
              // Compact live transcript & status pill floating above the bar.
              Container(
                key: const Key('us17_live_status_pill'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: isError
                      ? const Color(0xFF2B1214)
                      : const Color(0xFF14161D),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: isError
                        ? const Color(0x66FF4D4F)
                        : const Color(0x26FFFFFF),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: isError
                                ? const Color(0xFFFF4D4F)
                                : (isSpeaking
                                      ? const Color(0xFF60A5FA)
                                      : (isConnecting
                                            ? Colors.amberAccent
                                            : Colors.white)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            statusLabel,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFFF5F5F7),
                            ),
                          ),
                        ),
                        if (isError)
                          TextButton(
                            onPressed: () => unawaited(_retryInlineLive()),
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 2,
                              ),
                              minimumSize: const Size(0, 26),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: Text(
                              _tr('Retry', 'पुनः प्रयास'),
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (userText.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 40),
                        child: SingleChildScrollView(
                          reverse: true,
                          physics: const BouncingScrollPhysics(),
                          child: Text(
                            userText,
                            style: const TextStyle(
                              fontSize: 12,
                              height: 1.32,
                              color: Color(0xB3F5F5F7),
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (assistantText.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 68),
                        child: SingleChildScrollView(
                          reverse: true,
                          physics: const BouncingScrollPhysics(),
                          child: Text(
                            assistantText,
                            style: const TextStyle(
                              fontSize: 12.5,
                              height: 1.35,
                              color: Colors.white,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (_liveService.sessionDraftedDocs.isNotEmpty ||
                        _liveService.currentTurnMeta.citations.isNotEmpty ||
                        _liveService.currentTurnMeta.nkpPrecedents.isNotEmpty ||
                        _liveService.currentTurnMeta.webResults.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final doc in _liveService.sessionDraftedDocs)
                            InkWell(
                              key: Key(
                                'live_drafted_doc_chip_${doc['doc_id'] ?? doc['title']}',
                              ),
                              borderRadius: BorderRadius.circular(9999),
                              onTap: () => widget.onOpenLiveCanvasDoc?.call(doc),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF2563EB)
                                      .withValues(alpha: 0.25),
                                  borderRadius: BorderRadius.circular(9999),
                                  border: Border.all(
                                    color: const Color(0xFF60A5FA)
                                        .withValues(alpha: 0.55),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.description_outlined,
                                      size: 13,
                                      color: Colors.white,
                                    ),
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: Text(
                                        '${(doc['title'] ?? 'Draft').toString()} • Open',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          if (_liveService.currentTurnMeta.citations.isNotEmpty ||
                              _liveService.currentTurnMeta.nkpPrecedents.isNotEmpty ||
                              _liveService.currentTurnMeta.webResults.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(9999),
                              ),
                              child: Text(
                                <String>[
                                  if (_liveService
                                      .currentTurnMeta.citations.isNotEmpty)
                                    '${_liveService.currentTurnMeta.citations.length} law',
                                  if (_liveService
                                      .currentTurnMeta.nkpPrecedents.isNotEmpty)
                                    '${_liveService.currentTurnMeta.nkpPrecedents.length} NKP',
                                  if (_liveService
                                      .currentTurnMeta.webResults.isNotEmpty)
                                    '${_liveService.currentTurnMeta.webResults.length} web',
                                ].join(' • '),
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xE6F5F5F7),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 8),
              // Main Gemini-style dark Live capsule (inline replacement for prompt bar).
              AnimatedBuilder(
                animation: _livePulseController,
                builder: (context, _) {
                  final level = _liveService.level.clamp(0.0, 1.0);
                  final pulse = _liveService.isActive
                      ? _livePulseController.value
                      : 0.0;
                  final glowAlpha =
                      (0.18 + 0.14 * pulse + 0.28 * level).clamp(0.0, 0.65);
                  return Container(
                    key: const Key('us17_floating_prompt_capsule'),
                    height: 60,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0E0F14),
                      borderRadius: BorderRadius.circular(9999),
                      border: Border.all(
                        color: isError
                            ? const Color(0x99FF4D4F)
                            : Colors.white.withValues(alpha: glowAlpha),
                        width: 1.4,
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.28),
                          blurRadius: 24,
                          offset: const Offset(0, 10),
                        ),
                        if (!isError && _liveService.isActive)
                          BoxShadow(
                            color: const Color(0xFF60A5FA)
                                .withValues(alpha: 0.14 + 0.18 * level),
                            blurRadius: 22,
                            spreadRadius: 0,
                          ),
                      ],
                    ),
                    child: Row(
                      children: [
                        // Reactive mini waveform orb on the left.
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white.withValues(
                              alpha: isSpeaking ? 0.22 : 0.12,
                            ),
                          ),
                          child: Center(
                            child: isConnecting
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : _buildLiveEqualizerBars(
                                    level: level,
                                    speaking: isSpeaking,
                                    muted: isMuted,
                                  ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _tr('Wakil Live', 'वकिल लाइभ'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                              letterSpacing: -0.2,
                            ),
                          ),
                        ),
                        // All uploads (image, PDF, video, file) inside one clean + button.
                        _buildLiveActionIcon(
                          key: const Key('us17_live_attach_button'),
                          icon: Icons.add_rounded,
                          tooltip: _tr(
                            'Add image, PDF or file',
                            'फोटो, PDF वा फाइल थप्नुहोस्',
                          ),
                          active: false,
                          onTap: () => unawaited(
                            openAttachmentSheet(sendToLive: true),
                          ),
                        ),
                        const SizedBox(width: 6),
                        // Toggle live camera video streaming.
                        _buildLiveActionIcon(
                          key: const Key('us17_live_video_button'),
                          icon: isVideoOn
                              ? Icons.videocam_rounded
                              : Icons.videocam_outlined,
                          tooltip: isVideoOn
                              ? _tr('Stop live camera', 'क्यामेरा रोक्नुहोस्')
                              : _tr('Share live camera', 'लाइभ क्यामेरा'),
                          active: isVideoOn,
                          onTap: () => unawaited(_liveService.toggleVideo()),
                        ),
                        const SizedBox(width: 6),
                        // Mute / unmute mic.
                        _buildLiveActionIcon(
                          key: const Key('us17_live_mute_button'),
                          icon: isMuted
                              ? Icons.mic_off_rounded
                              : Icons.mic_rounded,
                          tooltip: isMuted
                              ? _tr('Unmute mic', 'माइक खोल्नुहोस्')
                              : _tr('Mute mic', 'माइक म्युट गर्नुहोस्'),
                          active: isMuted,
                          activeColor: const Color(0xFF3A3D4A),
                          onTap: () =>
                              unawaited(_liveService.setMuted(!isMuted)),
                        ),
                        const SizedBox(width: 6),
                        // Exit inline Live mode back to text prompt bar.
                        Tooltip(
                          message: _tr('End Live mode', 'लाइभ मोड बन्द गर्नुहोस्'),
                          child: BouncyPress(
                            child: Material(
                              key: const Key('us17_live_voice_close_button'),
                              color: const Color(0xFFE53935),
                              shape: const CircleBorder(),
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: () => unawaited(_exitInlineLiveMode()),
                                child: const SizedBox(
                                  width: 40,
                                  height: 40,
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 20,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  _effectiveDisclaimerText,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 11,
                    height: 14 / 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMuted,
                    letterSpacing: 0.44,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLiveActionIcon({
    required Key key,
    required IconData icon,
    required String tooltip,
    required bool active,
    Color? activeColor,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: BouncyPress(
        child: Material(
          key: key,
          color: active
              ? (activeColor ?? Colors.white)
              : Colors.white.withValues(alpha: 0.12),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              InteractionFeedback.toggle();
              onTap();
            },
            child: SizedBox(
              width: 38,
              height: 38,
              child: Icon(
                icon,
                size: 19,
                color: active && activeColor == null
                    ? const Color(0xFF0E0F14)
                    : Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLiveEqualizerBars({
    required double level,
    required bool speaking,
    required bool muted,
  }) {
    final boost = muted ? 0.0 : (speaking ? 0.65 : level);
    final heights = <double>[
      6.0 + 10.0 * boost,
      9.0 + 13.0 * boost,
      7.0 + 11.0 * boost,
      5.0 + 8.0 * boost,
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        for (int i = 0; i < heights.length; i++) ...[
          AnimatedContainer(
            duration: const Duration(milliseconds: 90),
            width: 2.5,
            height: heights[i].clamp(5.0, 22.0),
            decoration: BoxDecoration(
              color: muted ? Colors.white38 : Colors.white,
              borderRadius: BorderRadius.circular(9999),
            ),
          ),
          if (i < heights.length - 1) const SizedBox(width: 2.5),
        ],
      ],
    );
  }

  Widget _buildTextAttachmentChip(LiveAttachment attachment, int index) {
    final IconData icon = attachment.isVideo
        ? Icons.videocam_rounded
        : (attachment.isPdf
              ? Icons.picture_as_pdf_rounded
              : (attachment.isImage
                    ? Icons.image_rounded
                    : Icons.insert_drive_file_rounded));
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 5, 4, 5),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(9999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (attachment.previewBytes != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.memory(
                attachment.previewBytes!,
                width: 22,
                height: 22,
                fit: BoxFit.cover,
              ),
            )
          else
            Icon(icon, size: 15, color: AppColors.textSecondary),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 130),
            child: Text(
              attachment.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: AppColors.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Text(
            attachment.formattedSize,
            style: const TextStyle(fontSize: 10, color: AppColors.textMuted),
          ),
          if (widget.onExtractAttachment != null &&
              (attachment.isPdf ||
                  attachment.isImage ||
                  attachment.name.toLowerCase().endsWith('.docx') ||
                  attachment.mimeType.startsWith('text/'))) ...[
            const SizedBox(width: 4),
            GestureDetector(
              onTap: () {
                InteractionFeedback.tap();
                final picked = attachment;
                setState(() {
                  _textAttachments.removeAt(index);
                });
                widget.onAttachmentsChanged?.call(
                  List<LiveAttachment>.unmodifiable(_textAttachments),
                );
                widget.onExtractAttachment!(picked);
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.ink,
                  borderRadius: BorderRadius.circular(9999),
                ),
                child: Text(
                  _tr('Extract', 'निकाल्नुहोस्'),
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: AppColors.surfacePure,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(width: 2),
          InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              setState(() {
                _textAttachments.removeAt(index);
              });
              widget.onAttachmentsChanged?.call(
                List<LiveAttachment>.unmodifiable(_textAttachments),
              );
            },
            child: const Padding(
              padding: EdgeInsets.all(3),
              child: Icon(Icons.close, size: 13, color: AppColors.textMuted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveAttachmentChip(LiveAttachment attachment, int index) {
    final IconData icon = attachment.isVideo
        ? Icons.videocam_rounded
        : (attachment.isPdf
              ? Icons.picture_as_pdf_rounded
              : (attachment.isImage
                    ? Icons.image_rounded
                    : Icons.insert_drive_file_rounded));
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 5, 4, 5),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1C24),
        borderRadius: BorderRadius.circular(9999),
        border: Border.all(color: const Color(0x33FFFFFF)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (attachment.previewBytes != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.memory(
                attachment.previewBytes!,
                width: 22,
                height: 22,
                fit: BoxFit.cover,
              ),
            )
          else
            Icon(icon, size: 15, color: Colors.white70),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 130),
            child: Text(
              attachment.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Text(
            attachment.formattedSize,
            style: const TextStyle(fontSize: 10, color: Colors.white54),
          ),
          const SizedBox(width: 2),
          InkWell(
            customBorder: const CircleBorder(),
            onTap: () => _liveService.removeAttachment(index),
            child: const Padding(
              padding: EdgeInsets.all(3),
              child: Icon(Icons.close, size: 13, color: Colors.white70),
            ),
          ),
        ],
      ),
    );
  }

  /// Figma 4-bar white waveform graphic `[8, 14, 16, 10]` used inside the
  /// circular Live Voice action button (`Key('us17_live_voice_button')`).
  static Widget buildWaveformGraphic({Color color = AppColors.surfacePure}) {
    const heights = [8.0, 14.0, 16.0, 10.0];
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        for (int i = 0; i < heights.length; i++) ...[
          Container(
            width: 2.5,
            height: heights[i],
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(9999),
            ),
          ),
          if (i < heights.length - 1) const SizedBox(width: 2.5),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 280),
        reverseDuration: const Duration(milliseconds: 200),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) {
          final fade = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOut,
          );
          final slide = Tween<Offset>(
            begin: const Offset(0, 0.08),
            end: Offset.zero,
          ).animate(
            CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
          );
          final scale = Tween<double>(begin: 0.96, end: 1.0).animate(
            CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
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
          key: ValueKey<bool>(_isLiveMode),
          child: _isLiveMode
              ? _buildInlineLivePromptBar()
              : _buildStandardPromptBar(context),
        ),
      ),
    );
  }

  Widget _buildStandardPromptBar(BuildContext context) {
    final hasFocus = widget.focusNode.hasFocus;
    final trimmedText = widget.controller.text.trim();
    final hasText = trimmedText.isNotEmpty;
    final isDictating = widget.backendService.isDictating;
    final isSending = widget.backendService.isSending;
    final errorText = widget.backendService.lastError;
    final detectedScript = hasText
        ? PromptScriptDetector.detect(widget.controller.text)
        : widget.backendService.detectedScript;
    final showScriptBadge = hasText || isDictating;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (errorText != null) ...[
                _buildErrorNotice(_localizeError(errorText)),
                const SizedBox(height: 8),
              ],
              if (isDictating) ...[
                _buildDictationBanner(),
                const SizedBox(height: 8),
              ],
              if (_textAttachments.isNotEmpty) ...[
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (int i = 0; i < _textAttachments.length; i++) ...[
                        _buildTextAttachmentChip(_textAttachments[i], i),
                        if (i < _textAttachments.length - 1)
                          const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => widget.focusNode.requestFocus(),
                child: AnimatedContainer(
                  key: const Key('us17_floating_prompt_capsule'),
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  constraints: const BoxConstraints(minHeight: 52),
                  padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
                  decoration: BoxDecoration(
                    color: hasFocus
                        ? AppColors.surfacePure
                        : AppColors.surfaceLow.withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(28),
                    border: hasFocus
                        ? Border.all(color: AppColors.accent, width: 1.6)
                        : Border.all(
                            color: AppColors.hairline,
                            width: 1.0,
                          ),
                    boxShadow: hasFocus
                        ? [
                            BoxShadow(
                              color: AppColors.accent.withValues(alpha: 0.20),
                              blurRadius: 26,
                              spreadRadius: 0,
                              offset: const Offset(0, 10),
                            ),
                            BoxShadow(
                              color: AppColors.primaryBlack.withValues(
                                alpha: 0.05,
                              ),
                              blurRadius: 6,
                              spreadRadius: -1,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : [
                            BoxShadow(
                              color: AppColors.primaryBlack.withValues(
                                alpha: 0.08,
                              ),
                              blurRadius: 18,
                              spreadRadius: -4,
                              offset: const Offset(0, 8),
                            ),
                            BoxShadow(
                              color: AppColors.primaryBlack.withValues(
                                alpha: 0.04,
                              ),
                              blurRadius: 4,
                              spreadRadius: -2,
                              offset: const Offset(0, 2),
                            ),
                          ],
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Tooltip(
                        message: _tr(
                          'Add image, PDF or file',
                          'फोटो, PDF वा फाइल थप्नुहोस्',
                        ),
                        child: Material(
                          color: Colors.transparent,
                          shape: const CircleBorder(),
                          child: InkWell(
                            key: const Key('prompt_attach_button'),
                            customBorder: const CircleBorder(),
                            onTap: () => unawaited(openAttachmentSheet()),
                            child: SizedBox(
                              width: 38,
                              height: 38,
                              child: Icon(
                                Icons.add_rounded,
                                size: 22,
                                color: hasFocus
                                    ? AppColors.accent
                                    : AppColors.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: TextField(
                          key: const Key('us17_prompt_text_field'),
                          controller: widget.controller,
                          focusNode: widget.focusNode,
                          minLines: 1,
                          maxLines: 5,
                          keyboardType: TextInputType.multiline,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => unawaited(_handleSubmit()),
                          style: const TextStyle(
                            fontSize: 14,
                            height: 20 / 14,
                            color: AppColors.textPrimary,
                          ),
                          decoration: InputDecoration(
                            hintText: _effectiveHintText,
                            hintStyle: const TextStyle(
                              fontSize: 14,
                              color: AppColors.textSecondary,
                            ),
                            filled: false,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 10,
                            ),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            errorBorder: InputBorder.none,
                            focusedErrorBorder: InputBorder.none,
                          ),
                        ),
                      ),
                      if (showScriptBadge) ...[
                        const SizedBox(width: 6),
                        _ScriptBadgePill(
                          key: const Key('us17_script_badge'),
                          script: detectedScript,
                        ),
                      ],
                      const SizedBox(width: 4),
                      _buildMicButton(isDictating),
                      const SizedBox(width: 4),
                      _buildPrimaryActionButton(
                        hasText: hasText,
                        isSending: isSending,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  _effectiveDisclaimerText,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 11,
                    height: 14 / 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMuted,
                    letterSpacing: 0.44,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildErrorNotice(String message) {
    return Container(
      key: const Key('us17_prompt_error_text'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline,
            size: 15,
            color: AppColors.crimsonError,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: AppColors.onErrorContainer,
              ),
            ),
          ),
          InkWell(
            onTap: widget.backendService.clearError,
            child: Tooltip(
              message: _tr('Dismiss error', 'त्रुटि हटाउनुहोस्'),
              child: const Icon(
                Icons.close,
                size: 15,
                color: AppColors.onErrorContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDictationBanner() {
    final dictationSnapshot = widget.dictationService?.snapshot;
    final isError = dictationSnapshot?.status == DictationStatus.error;
    final isActive = dictationSnapshot?.isActive ?? false;
    final statusHeadline = isError
        ? _tr('Dictation Unavailable', 'डिक्टेसन उपलब्ध छैन')
        : (dictationSnapshot?.status == DictationStatus.completed
              ? _tr('Voice Transcribed', 'आवाज पाठमा रूपान्तरण भयो')
              : _tr('Voice Dictation Active', 'आवाज डिक्टेसन सक्रिय छ'));
    final statusSubcopy =
        dictationSnapshot?.statusMessage ??
        _tr(
          'Tap Transcribe to insert voice text',
          'आवाज पाठ लेख्न Transcribe थिच्नुहोस्',
        );

    return Container(
      key: const Key('us17_dictation_banner'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: isError ? AppColors.errorContainer : AppColors.surfacePure,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isError ? AppColors.crimsonError : AppColors.primaryBlack,
          width: 1.25,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.primaryBlack.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (isActive && dictationSnapshot != null)
                _buildSoundLevelMeter(dictationSnapshot.soundLevel)
              else
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: isError
                        ? AppColors.crimsonError
                        : AppColors.primaryBlack,
                    shape: BoxShape.circle,
                  ),
                ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      statusHeadline,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: isError
                            ? AppColors.onErrorContainer
                            : AppColors.textPrimary,
                      ),
                    ),
                    Text(
                      statusSubcopy,
                      key: isError
                          ? const Key('us18_dictation_error_text')
                          : null,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: isError
                            ? AppColors.onErrorContainer
                            : AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.dictationService != null) ...[
                Material(
                  color: AppColors.surfaceContainer,
                  borderRadius: BorderRadius.circular(9999),
                  child: InkWell(
                    key: const Key('us18_dictation_locale_toggle'),
                    borderRadius: BorderRadius.circular(9999),
                    onTap: () => unawaited(
                      widget.dictationService!.toggleLocale(
                        userIdentifier: widget.backendService.userId,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      child: Text(
                        dictationSnapshot!.locale.shortBadge,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              if (isError && widget.dictationService != null)
                TextButton(
                  key: const Key('us18_dictation_retry_button'),
                  onPressed: () =>
                      unawaited(_startLiveDictation(widget.dictationService!)),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.onErrorContainer,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    _tr('Retry', 'पुनः प्रयास'),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              Tooltip(
                message: _tr(
                  'Stop voice dictation',
                  'आवाज डिक्टेसन रोक्नुहोस्',
                ),
                child: TextButton(
                  key: const Key('us17_dictation_cancel_button'),
                  onPressed: () => unawaited(_handleCancelDictation()),
                  style: TextButton.styleFrom(
                    foregroundColor: isError
                        ? AppColors.onErrorContainer
                        : AppColors.textSecondary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    _tr('Cancel', 'रद्द गर्नुहोस्'),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              Tooltip(
                message: _tr(
                  'Insert spoken transcript',
                  'बोलेको पाठ थप्नुहोस्',
                ),
                child: Material(
                  color: AppColors.primaryBlack,
                  borderRadius: BorderRadius.circular(9999),
                  child: InkWell(
                    key: const Key('us17_dictation_transcribe_button'),
                    borderRadius: BorderRadius.circular(9999),
                    onTap: () => unawaited(_handleTranscribeAction()),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.mic,
                            size: 13,
                            color: AppColors.surfacePure,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _tr('Transcribe', 'ट्रान्सक्राइब'),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.surfacePure,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSoundLevelMeter(double level) {
    final normalized = level.clamp(0.15, 1.0);
    final bars = <double>[
      6.0 + 7.0 * normalized,
      8.0 + 9.0 * normalized,
      6.0 + 6.0 * normalized,
    ];
    return Row(
      key: const Key('us18_sound_meter'),
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < bars.length; i++) ...[
          Container(
            width: 2.5,
            height: bars[i],
            decoration: BoxDecoration(
              color: AppColors.primaryBlack,
              borderRadius: BorderRadius.circular(9999),
            ),
          ),
          if (i < bars.length - 1) const SizedBox(width: 2),
        ],
      ],
    );
  }

  Widget _buildMicButton(bool isDictating) {
    return Tooltip(
      message: isDictating
          ? _tr('Stop voice dictation', 'आवाज डिक्टेसन रोक्नुहोस्')
          : _tr('Voice dictation', 'आवाज डिक्टेसन'),
      child: AnimatedContainer(
        key: const Key('us17_mic_button'),
        duration: const Duration(milliseconds: 180),
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: isDictating ? AppColors.accent : Colors.transparent,
          shape: BoxShape.circle,
          border: isDictating
              ? Border.all(color: AppColors.accent, width: 1.75)
              : null,
          boxShadow: isDictating ? AppColors.accentShadow(alpha: 0.24) : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _handleMicToggle,
            child: Center(
              child: Icon(
                isDictating ? Icons.mic : Icons.mic_none_outlined,
                size: 20,
                color: isDictating
                    ? AppColors.surfacePure
                    : AppColors.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPrimaryActionButton({
    required bool hasText,
    required bool isSending,
  }) {
    if (hasText) {
      return Tooltip(
        message: _tr('Send prompt', 'प्रश्न पठाउनुहोस्'),
        child: BouncyPress(
          pressedScale: 0.90,
          child: Material(
            key: const Key('us17_send_button'),
            color: AppColors.accent,
            shape: const CircleBorder(),
            elevation: 0,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: isSending
                  ? null
                  : () {
                      InteractionFeedback.send();
                      unawaited(_handleSubmit());
                    },
              child: SizedBox(
                width: 40,
                height: 40,
                child: Center(
                  child: isSending
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.surfacePure,
                          ),
                        )
                      : const Icon(
                          Icons.arrow_upward_rounded,
                          size: 19,
                          color: AppColors.surfacePure,
                        ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Tooltip(
      message: isSending
          ? _tr(
              'Thinking...',
              'नेपाली कानुन विश्लेषण गरिँदै...',
            )
          : _tr('Live Voice Consultation', 'प्रत्यक्ष आवाज परामर्श'),
      child: BouncyPress(
        pressedScale: 0.90,
        child: Material(
          key: const Key('us17_live_voice_button'),
          color: AppColors.ink,
          shape: const CircleBorder(),
          elevation: 0,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: isSending ? null : () => unawaited(_enterInlineLiveMode()),
            child: SizedBox(
              width: 40,
              height: 40,
              child: Center(
                child: isSending
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.surfacePure,
                        ),
                      )
                    : buildWaveformGraphic(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ScriptBadgePill extends StatelessWidget {
  final DetectedInputScript script;

  const _ScriptBadgePill({super.key, required this.script});

  @override
  Widget build(BuildContext context) {
    final isEnglish = script == DetectedInputScript.english;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: isEnglish ? AppColors.accentSoft : AppColors.ink,
        borderRadius: BorderRadius.circular(9999),
        border: Border.all(
          color: isEnglish
              ? AppColors.accent.withValues(alpha: 0.2)
              : AppColors.ink,
        ),
      ),
      child: Text(
        script.badgeLabel,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: isEnglish ? AppColors.accentDeep : AppColors.surfacePure,
          letterSpacing: 0.25,
        ),
      ),
    );
  }
}

Widget _buildCameraTextureView({
  required int textureId,
  required int quarterTurns,
  required bool mirrored,
  required double width,
  required double height,
}) {
  final safeW = width > 0 ? width : 3.0;
  final safeH = height > 0 ? height : 4.0;
  return ClipRect(
    child: FittedBox(
      fit: BoxFit.cover,
      child: SizedBox(
        width: safeW,
        height: safeH,
        child: Transform.flip(
          flipX: mirrored,
          child: RotatedBox(
            quarterTurns: quarterTurns,
            child: Texture(textureId: textureId),
          ),
        ),
      ),
    ),
  );
}

class _FullScreenLiveVideoPage extends StatefulWidget {
  final GeminiLiveService liveService;
  final bool isNepali;
  final ValueChanged<BuildContext> onAttach;
  final VoidCallback onEndLive;

  const _FullScreenLiveVideoPage({
    required this.liveService,
    required this.isNepali,
    required this.onAttach,
    required this.onEndLive,
  });

  @override
  State<_FullScreenLiveVideoPage> createState() =>
      _FullScreenLiveVideoPageState();
}

class _FullScreenLiveVideoPageState extends State<_FullScreenLiveVideoPage> {
  bool _popped = false;

  String _tr(String en, String np) => widget.isNepali ? np : en;

  @override
  void initState() {
    super.initState();
    widget.liveService.addListener(_handleServiceChanged);
  }

  @override
  void dispose() {
    widget.liveService.removeListener(_handleServiceChanged);
    super.dispose();
  }

  void _handleServiceChanged() {
    if (!mounted || _popped) return;
    if (!widget.liveService.isVideoActive || !widget.liveService.isActive) {
      _popped = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        final nav = Navigator.maybeOf(context);
        if (route != null && route.isCurrent && nav != null && nav.canPop()) {
          nav.pop();
        }
      });
      return;
    }
    setState(() {});
  }

  void _closePage() {
    if (_popped || !mounted) return;
    final route = ModalRoute.of(context);
    final nav = Navigator.maybeOf(context);
    if (route != null && route.isCurrent && nav != null && nav.canPop()) {
      _popped = true;
      nav.pop();
    }
  }

  Widget _buildFrostedCircleButton({
    Key? key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color? background,
    Color iconColor = Colors.white,
    double size = 44,
    double iconSize = 21,
  }) {
    return Tooltip(
      message: tooltip,
      child: BouncyPress(
        child: Material(
          key: key,
          color: background ?? Colors.black.withValues(alpha: 0.42),
          shape: const CircleBorder(
            side: BorderSide(color: Color(0x2EFFFFFF), width: 0.9),
          ),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              InteractionFeedback.tap();
              onTap();
            },
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon, size: iconSize, color: iconColor),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.liveService;
    final videoTextureId = service.videoTextureId;
    final quarterTurns = (service.videoRotationDegrees ~/ 90) % 4;
    final mirrored = service.videoMirrored;
    final videoWidth = service.videoWidth.toDouble();
    final videoHeight = service.videoHeight.toDouble();
    final isMuted = service.isMuted;
    final isSpeaking = service.isSpeaking;
    final isConnecting = service.status == GeminiLiveStatus.connecting;
    final userText = service.userTranscript.trim();
    final assistantText = service.assistantTranscript.trim();

    final String statusLabel = switch (service.status) {
      GeminiLiveStatus.connecting => _tr('Connecting…', 'जडान हुँदैछ…'),
      GeminiLiveStatus.listening =>
        isMuted
            ? _tr('Mic muted', 'माइक म्युट छ')
            : _tr('Listening…', 'सुनिँदैछ…'),
      GeminiLiveStatus.speaking => _tr('Wakil speaking…', 'वकिल बोल्दैछ…'),
      GeminiLiveStatus.error =>
        service.errorMessage ?? _tr('Live unavailable', 'लाइभ उपलब्ध छैन'),
      GeminiLiveStatus.idle => _tr('Live ready', 'लाइभ तयार छ'),
    };

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
      key: const Key('us17_live_video_fullscreen'),
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragEnd: (details) {
          if ((details.primaryVelocity ?? 0) > 280) {
            _closePage();
          }
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Edge-to-edge live GPU camera feed (shares active Texture ID).
            if (videoTextureId != null)
              _buildCameraTextureView(
                textureId: videoTextureId,
                quarterTurns: quarterTurns,
                mirrored: mirrored,
                width: videoWidth,
                height: videoHeight,
              )
            else
              const Center(
                child: SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: Colors.white70,
                  ),
                ),
              ),
            // Subtle top scrim for floating controls legibility.
            const Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 132,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[Color(0x8A000000), Colors.transparent],
                    ),
                  ),
                ),
              ),
            ),
            // Soft minimal bottom gradient scrim (Gemini Live style, no heavy box).
            const Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              height: 220,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      stops: <double>[0.0, 0.52, 1.0],
                      colors: <Color>[
                        Color(0xB8000000),
                        Color(0x52000000),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // Top floating minimal header: LIVE badge + Flip + Minimize.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.42),
                          borderRadius: BorderRadius.circular(9999),
                          border: Border.all(
                            color: const Color(0x2EFFFFFF),
                            width: 0.9,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: const BoxDecoration(
                                color: Color(0xFFFF4D4F),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            const Text(
                              'LIVE',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                                letterSpacing: 0.8,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      _buildFrostedCircleButton(
                        key: const Key('us17_fullscreen_flip_button'),
                        icon: Icons.flip_camera_android_rounded,
                        tooltip: _tr('Switch camera', 'क्यामेरा फेर्नुहोस्'),
                        onTap: () => unawaited(service.switchCamera()),
                      ),
                      const SizedBox(width: 10),
                      _buildFrostedCircleButton(
                        key: const Key('us17_fullscreen_minimize_button'),
                        icon: Icons.close_fullscreen_rounded,
                        tooltip: _tr('Minimize', 'सानो बनाउनुहोस्'),
                        onTap: _closePage,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Bottom floating captions + minimal Gemini Live control dock.
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (userText.isNotEmpty || assistantText.isNotEmpty) ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.42),
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              if (userText.isNotEmpty) ...[
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxHeight: 42,
                                  ),
                                  child: SingleChildScrollView(
                                    reverse: true,
                                    physics: const BouncingScrollPhysics(),
                                    child: Text(
                                      userText,
                                      key: const Key(
                                        'us17_fullscreen_user_caption',
                                      ),
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        fontSize: 14,
                                        height: 1.32,
                                        fontWeight: FontWeight.w400,
                                        color: Color(0xCCFFFFFF),
                                      ),
                                    ),
                                  ),
                                ),
                                if (assistantText.isNotEmpty)
                                  const SizedBox(height: 6),
                              ],
                              if (assistantText.isNotEmpty)
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxHeight: 112,
                                  ),
                                  child: SingleChildScrollView(
                                    reverse: true,
                                    physics: const BouncingScrollPhysics(),
                                    child: Text(
                                      assistantText,
                                      key: const Key(
                                        'us17_fullscreen_assistant_caption',
                                      ),
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        fontSize: 17.5,
                                        height: 1.38,
                                        fontWeight: FontWeight.w400,
                                        letterSpacing: -0.1,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6.5,
                            height: 6.5,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: isSpeaking
                                  ? const Color(0xFF60A5FA)
                                  : (isConnecting
                                        ? Colors.amberAccent
                                        : Colors.white),
                            ),
                          ),
                          const SizedBox(width: 7),
                          Text(
                            statusLabel,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: Color(0xD9FFFFFF),
                              shadows: <Shadow>[
                                Shadow(color: Colors.black45, blurRadius: 8),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      // Minimal pill dock: + | Video off | Mute | End Live
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.56),
                          borderRadius: BorderRadius.circular(9999),
                          border: Border.all(
                            color: const Color(0x2EFFFFFF),
                            width: 0.9,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildFrostedCircleButton(
                              key: const Key('us17_fullscreen_attach_button'),
                              icon: Icons.add_rounded,
                              tooltip: _tr(
                                'Add image, PDF or file',
                                'फोटो, PDF वा फाइल थप्नुहोस्',
                              ),
                              background: Colors.white.withValues(alpha: 0.14),
                              size: 48,
                              iconSize: 22,
                              onTap: () => widget.onAttach(context),
                            ),
                            const SizedBox(width: 12),
                            _buildFrostedCircleButton(
                              key: const Key('us17_fullscreen_video_button'),
                              icon: Icons.videocam_rounded,
                              tooltip: _tr(
                                'Stop live camera',
                                'क्यामेरा रोक्नुहोस्',
                              ),
                              background: Colors.white,
                              iconColor: const Color(0xFF0E0F14),
                              size: 48,
                              iconSize: 22,
                              onTap: () => unawaited(service.stopVideo()),
                            ),
                            const SizedBox(width: 12),
                            _buildFrostedCircleButton(
                              key: const Key('us17_fullscreen_mute_button'),
                              icon: isMuted
                                  ? Icons.mic_off_rounded
                                  : Icons.mic_rounded,
                              tooltip: isMuted
                                  ? _tr('Unmute mic', 'माइक खोल्नुहोस्')
                                  : _tr('Mute mic', 'माइक म्युट गर्नुहोस्'),
                              background: isMuted
                                  ? const Color(0xFF3A3D4A)
                                  : Colors.white.withValues(alpha: 0.14),
                              size: 48,
                              iconSize: 22,
                              onTap: () =>
                                  unawaited(service.setMuted(!isMuted)),
                            ),
                            const SizedBox(width: 12),
                            _buildFrostedCircleButton(
                              key: const Key('us17_fullscreen_end_button'),
                              icon: Icons.close_rounded,
                              tooltip: _tr(
                                'End Live mode',
                                'लाइभ मोड बन्द गर्नुहोस्',
                              ),
                              background: const Color(0xFFE53935),
                              size: 48,
                              iconSize: 22,
                              onTap: () {
                                _closePage();
                                widget.onEndLive();
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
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
