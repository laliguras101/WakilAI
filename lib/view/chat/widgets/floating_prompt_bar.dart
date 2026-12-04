import 'dart:async';

import 'package:flutter/material.dart';

import '../../../constants/app_colors.dart';
import '../../../models/prompt_models.dart';
import '../../../services/dictation_service.dart';
import '../../../services/prompt_backend_service.dart';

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

  static const String _defaultHintEn = 'Ask Wakil...';
  static const String _defaultDisclaimerEn =
      'Wakil provides statutory legal reference under\nNepalese law, not certified legal advocacy.';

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
  });

  @override
  State<FloatingPromptBar> createState() => _FloatingPromptBarState();
}

class _FloatingPromptBarState extends State<FloatingPromptBar> {
  static const List<({String label, String transcript})> _dictationSamplesEn = [
    (
      label: 'English',
      transcript: 'Explain residential tenant security deposit rights in Nepal',
    ),
    (label: 'नेपाली', transcript: 'घरबहाल धरौटी फिर्ता कानून के छ?'),
    (label: 'Nepglish', transcript: 'Gharbahal dafa 391 ke ho?'),
  ];

  static const List<({String label, String transcript})> _dictationSamplesNp = [
    (
      label: 'नेपाली',
      transcript: 'घरबहाल धरौटी फिर्ता कानून के छ?',
    ),
    (
      label: 'अंग्रेजी',
      transcript: 'Explain residential tenant security deposit rights in Nepal',
    ),
    (
      label: 'नेपग्लिस',
      transcript: 'Gharbahal dafa 391 ke ho?',
    ),
  ];

  static const List<({String label, String transcript})> _liveVoicePresetsEn = [
    (
      label: 'Tenant deposit refund law',
      transcript:
          'What are tenant rights for security deposit refund in Nepal?',
    ),
    (
      label: 'घरबहाल धरौटी नियम',
      transcript: 'घरबहाल धरौटी फिर्ता सम्बन्धी कानून के छ?',
    ),
    (
      label: 'Gharbahal dafa 391',
      transcript: 'Gharbahal dafa 391 ra dharauti barema kanun ke chha?',
    ),
  ];

  static const List<({String label, String transcript})> _liveVoicePresetsNp = [
    (
      label: 'घरबहाल धरौटी नियम',
      transcript: 'घरबहाल धरौटी फिर्ता सम्बन्धी कानून के छ?',
    ),
    (
      label: 'भाडावाल धरौटी फिर्ता कानुन',
      transcript: 'नेपालमा घरबहाल धरौटी फिर्तासम्बन्धी भाडावालको हक के छ?',
    ),
    (
      label: 'मुलुकी देवानी दफा ३९१',
      transcript: 'घरबहाल दफा ३९१ र धरौटीबारे कानुनी व्यवस्था के छ?',
    ),
  ];

  late String _lastBackendDraft;
  bool _isSyncingFromBackend = false;
  String _preDictationDraft = '';

  bool get _isNepali =>
      PromptBackendService.normalizeLanguageCode(widget.preferredLanguage) ==
      'NP';

  String _tr(String en, String np) => _isNepali ? np : en;

  List<({String label, String transcript})> get _dictationSamples =>
      _isNepali ? _dictationSamplesNp : _dictationSamplesEn;

  List<({String label, String transcript})> get _liveVoicePresets =>
      _isNepali ? _liveVoicePresetsNp : _liveVoicePresetsEn;

  String get _effectiveHintText =>
      (_isNepali && widget.hintText == FloatingPromptBar._defaultHintEn)
          ? 'वकिललाई सोध्नुहोस्...'
          : widget.hintText;

  String get _effectiveDisclaimerText =>
      (_isNepali &&
              widget.disclaimerText == FloatingPromptBar._defaultDisclaimerEn)
          ? 'वकिलले नेपाली कानुनअन्तर्गत वैधानिक सन्दर्भ प्रदान गर्दछ,\nयो प्रमाणित कानुनी वकालत होइन।'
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
    if (oldWidget.dictationService != widget.dictationService) {
      oldWidget.dictationService?.removeListener(_onDictationChanged);
      widget.dictationService?.addListener(_onDictationChanged);
    }
  }

  @override
  void dispose() {
    _detachListeners(
      widget.focusNode,
      widget.controller,
      widget.backendService,
      widget.dictationService,
    );
    super.dispose();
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
    }
  }

  void _handleMicToggle() {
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
    final transcript = (spoken != null && spoken.trim().isNotEmpty)
        ? spoken.trim()
        : _dictationSamples.first.transcript;
    await _insertDictationPhrase(transcript);
  }

  Future<void> _openLiveVoiceSheet() async {
    if (widget.backendService.isSending) {
      return;
    }
    widget.backendService.startLiveVoice();
    var selectedTranscript = _liveVoicePresets.first.transcript;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final maxHeight = MediaQuery.of(sheetContext).size.height * 0.85;
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final detected = PromptScriptDetector.detect(selectedTranscript);
            return Container(
              key: const Key('us17_live_voice_sheet'),
              decoration: const BoxDecoration(
                color: AppColors.surfacePure,
                borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
              ),
              child: SafeArea(
                top: false,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxHeight),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: AppColors.outlineVariant.withValues(
                                alpha: 0.6,
                              ),
                              borderRadius: BorderRadius.circular(9999),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: const BoxDecoration(
                                color: AppColors.primaryBlack,
                                shape: BoxShape.circle,
                              ),
                              child: Center(child: buildWaveformGraphic()),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _tr(
                                      'Wakil Live Voice',
                                      'वकिल प्रत्यक्ष आवाज',
                                    ),
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.textPrimary,
                                      letterSpacing: -0.4,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _tr(
                                      'Speak in English, नेपाली, or Nepglish',
                                      'नेपाली, अंग्रेजी वा नेपग्लिसमा बोल्नुहोस्',
                                    ),
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.primaryBlack,
                                borderRadius: BorderRadius.circular(9999),
                              ),
                              child: Text(
                                _tr('LIVE', 'प्रत्यक्ष'),
                                style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.surfacePure,
                                  letterSpacing: 0.6,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Container(
                          key: const Key('us17_live_voice_preview'),
                          padding: const EdgeInsets.all(14),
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
                                    width: 8,
                                    height: 8,
                                    decoration: const BoxDecoration(
                                      color: AppColors.primaryBlack,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _tr(
                                        'Listening for statutory query',
                                        'कानुनी प्रश्न सुनिँदैछ',
                                      ),
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.textSecondary,
                                        letterSpacing: 0.3,
                                      ),
                                    ),
                                  ),
                                  _ScriptBadgePill(script: detected),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Text(
                                '"$selectedTranscript"',
                                style: const TextStyle(
                                  fontSize: 14,
                                  height: 1.45,
                                  fontWeight: FontWeight.w500,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _tr(
                            'QUICK VOICE QUERIES',
                            'द्रुत आवाज प्रश्नहरू',
                          ),
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textMuted,
                            letterSpacing: 0.5,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final preset in _liveVoicePresets)
                              ChoiceChip(
                                label: Text(preset.label),
                                selected:
                                    selectedTranscript == preset.transcript,
                                onSelected: (_) {
                                  setSheetState(() {
                                    selectedTranscript = preset.transcript;
                                  });
                                },
                                selectedColor: AppColors.primaryBlack,
                                backgroundColor: AppColors.surfaceLow,
                                labelStyle: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: selectedTranscript == preset.transcript
                                      ? AppColors.surfacePure
                                      : AppColors.textPrimary,
                                ),
                                showCheckmark: false,
                                side: BorderSide(
                                  color: selectedTranscript == preset.transcript
                                      ? AppColors.primaryBlack
                                      : AppColors.surfaceHighest,
                                ),
                                shape: const StadiumBorder(),
                              ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        ElevatedButton.icon(
                          key: const Key('us17_live_voice_submit_button'),
                          onPressed: () async {
                            final submitFuture = widget.backendService
                                .submitLiveVoicePrompt(
                                  selectedTranscript,
                                  preferredLanguage: widget.preferredLanguage,
                                );
                            Navigator.of(sheetContext).pop();
                            final reply = await submitFuture;
                            widget.backendService.stopLiveVoice();
                            if (reply != null) {
                              widget.onSubmit?.call();
                            }
                          },
                          icon: const Icon(Icons.graphic_eq, size: 18),
                          label: Text(
                            _tr(
                              'Send Spoken Query',
                              'बोलेको प्रश्न पठाउनुहोस्',
                            ),
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton(
                          key: const Key('us17_live_voice_close_button'),
                          onPressed: () {
                            widget.backendService.stopLiveVoice();
                            Navigator.of(sheetContext).pop();
                          },
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.textPrimary,
                            side: const BorderSide(
                              color: AppColors.surfaceHighest,
                            ),
                          ),
                          child: Text(
                            _tr(
                              'Return to Text Mode',
                              'टेक्स्ट मोडमा फर्कनुहोस्',
                            ),
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() {
      if (mounted) {
        widget.backendService.stopLiveVoice();
      }
    });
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
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => widget.focusNode.requestFocus(),
                child: AnimatedContainer(
                  key: const Key('us17_floating_prompt_capsule'),
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  constraints: const BoxConstraints(minHeight: 52),
                  padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
                  decoration: BoxDecoration(
                    color: hasFocus
                        ? AppColors.surfacePure
                        : AppColors.surfaceLow,
                    borderRadius: BorderRadius.circular(28),
                    border: hasFocus
                        ? Border.all(color: AppColors.primaryBlack, width: 1.75)
                        : Border.all(
                            color: AppColors.surfaceHighest,
                            width: 1.0,
                          ),
                    boxShadow: hasFocus
                        ? [
                            BoxShadow(
                              color: AppColors.primaryBlack.withValues(
                                alpha: 0.12,
                              ),
                              blurRadius: 16,
                              spreadRadius: 0,
                              offset: const Offset(0, 6),
                            ),
                            BoxShadow(
                              color: AppColors.primaryBlack.withValues(
                                alpha: 0.06,
                              ),
                              blurRadius: 6,
                              spreadRadius: -1,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : [
                            BoxShadow(
                              color: AppColors.primaryBlack.withValues(
                                alpha: 0.10,
                              ),
                              blurRadius: 6,
                              spreadRadius: -1,
                              offset: const Offset(0, 4),
                            ),
                            BoxShadow(
                              color: AppColors.primaryBlack.withValues(
                                alpha: 0.10,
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
                      Icon(
                        Icons.search,
                        size: 18,
                        color: hasFocus
                            ? AppColors.primaryBlack
                            : AppColors.textSecondary,
                      ),
                      const SizedBox(width: 8),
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
          'Tap Transcribe or select a quick phrase',
          'बोलेको पाठ लेख्न वा द्रुत वाक्य छान्न थिच्नुहोस्',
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
              for (int i = 0; i < _dictationSamples.length; i++)
                Material(
                  color: AppColors.surfaceLow,
                  borderRadius: BorderRadius.circular(9999),
                  child: InkWell(
                    key: Key('us17_dictation_sample_$i'),
                    borderRadius: BorderRadius.circular(9999),
                    onTap: () => unawaited(
                      _insertDictationPhrase(_dictationSamples[i].transcript),
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(9999),
                        border: Border.all(color: AppColors.surfaceHighest),
                      ),
                      child: Text(
                        _dictationSamples[i].label,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: AppColors.textPrimary,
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
          color: isDictating ? AppColors.primaryBlack : Colors.transparent,
          shape: BoxShape.circle,
          border: isDictating
              ? Border.all(color: AppColors.primaryBlack, width: 1.75)
              : null,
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
        child: Material(
          key: const Key('us17_send_button'),
          color: AppColors.primaryBlack,
          shape: const CircleBorder(),
          elevation: 0,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: isSending ? null : () => unawaited(_handleSubmit()),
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
      );
    }

    return Tooltip(
      message: isSending
          ? _tr(
              'Consulting Nepalese statutes...',
              'नेपाली कानुन विश्लेषण गरिँदै...',
            )
          : _tr('Live Voice Consultation', 'प्रत्यक्ष आवाज परामर्श'),
      child: Material(
        key: const Key('us17_live_voice_button'),
        color: AppColors.primaryBlack,
        shape: const CircleBorder(),
        elevation: 0,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: isSending ? null : () => unawaited(_openLiveVoiceSheet()),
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
        color: isEnglish ? AppColors.surfaceContainer : AppColors.primaryBlack,
        borderRadius: BorderRadius.circular(9999),
        border: Border.all(
          color: isEnglish ? AppColors.surfaceHighest : AppColors.primaryBlack,
        ),
      ),
      child: Text(
        script.badgeLabel,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: isEnglish ? AppColors.textPrimary : AppColors.surfacePure,
          letterSpacing: 0.25,
        ),
      ),
    );
  }
}
