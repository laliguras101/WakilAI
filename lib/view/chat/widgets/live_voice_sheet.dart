import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../../models/prompt_models.dart';
import '../../../services/gemini_live_service.dart';
import '../../../services/prompt_backend_service.dart';
import '../../../widgets/wakil_logo.dart';

const Color _liveBgTop = Color(0xFF060608);
const Color _liveBgBottom = Color(0xFF121319);
const Color _liveTextPrimary = Color(0xFFF5F5F7);
const Color _liveTextSecondary = Color(0xFF9B9CA6);
const Color _liveTextMuted = Color(0xFF70717C);
const Color _liveHairline = Color(0x1FFFFFFF);
const Color _liveSurface = Color(0x14FFFFFF);

/// Opens the full-height, Gemini-style monochrome Live Voice sheet backed by a
/// real `gemini-4-live` session relayed through the Wakil backend.
Future<void> showLiveVoiceSheet({
  required BuildContext context,
  required PromptBackendService backendService,
  required String preferredLanguage,
  required List<({String label, String transcript})> presets,
  VoidCallback? onSubmit,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: false,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0xB8000000),
    builder: (sheetContext) {
      return LiveVoiceSheet(
        backendService: backendService,
        preferredLanguage: preferredLanguage,
        presets: presets,
        onSubmit: onSubmit,
      );
    },
  );
}

/// Redesigned Live Voice menu: dark minimal backdrop, centered Wakil orb,
/// live transcript preview, quick-query chips, and Gemini-style glowing pill.
class LiveVoiceSheet extends StatefulWidget {
  /// Prompt service used for grounded quick-query submission and modality state.
  final PromptBackendService backendService;

  /// Active UI language (`'EN'` or `'NP'`).
  final String preferredLanguage;

  /// Quick voice query presets shown as chips.
  final List<({String label, String transcript})> presets;

  /// Invoked after a spoken preset query completes successfully.
  final VoidCallback? onSubmit;

  /// Creates a [LiveVoiceSheet].
  const LiveVoiceSheet({
    super.key,
    required this.backendService,
    required this.preferredLanguage,
    required this.presets,
    this.onSubmit,
  });

  @override
  State<LiveVoiceSheet> createState() => _LiveVoiceSheetState();
}

class _LiveVoiceSheetState extends State<LiveVoiceSheet>
    with SingleTickerProviderStateMixin {
  late final GeminiLiveService _live;
  late final AnimationController _pulse;
  late final TextEditingController _typedController;
  late String _selectedTranscript;
  bool _submitting = false;

  bool get _isNepali =>
      PromptBackendService.normalizeLanguageCode(widget.preferredLanguage) ==
      'NP';

  String _tr(String en, String np) => _isNepali ? np : en;

  @override
  void initState() {
    super.initState();
    _selectedTranscript = widget.presets.isNotEmpty
        ? widget.presets.first.transcript
        : '';
    _typedController = TextEditingController();
    _live = GeminiLiveService();
    _live.addListener(_handleLiveChanged);
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
  }

  @override
  void dispose() {
    _live.removeListener(_handleLiveChanged);
    _live.dispose();
    _pulse.dispose();
    _typedController.dispose();
    super.dispose();
  }

  void _handleLiveChanged() {
    if (!mounted) {
      return;
    }
    final active = _live.isActive;
    if (active && !_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    } else if (!active && _pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
    setState(() {});
  }

  Future<void> _toggleTalk() async {
    if (_live.isActive) {
      await _live.stop();
      return;
    }
    await _live.start(language: widget.preferredLanguage);
  }

  Future<void> _sendTyped() async {
    final text = _typedController.text.trim();
    if (text.isEmpty || !_live.isActive) {
      return;
    }
    _typedController.clear();
    await _live.sendText(text);
  }

  Future<void> _submitPreset() async {
    if (_submitting) {
      return;
    }
    _submitting = true;
    final submitFuture = widget.backendService.submitLiveVoicePrompt(
      _selectedTranscript,
      preferredLanguage: widget.preferredLanguage,
    );
    final navigator = Navigator.of(context);
    unawaited(_live.stop());
    navigator.pop();
    final reply = await submitFuture;
    widget.backendService.stopLiveVoice();
    if (reply != null) {
      widget.onSubmit?.call();
    }
  }

  void _close() {
    unawaited(_live.stop());
    widget.backendService.stopLiveVoice();
    Navigator.of(context).pop();
  }

  String get _statusTitle {
    switch (_live.status) {
      case GeminiLiveStatus.connecting:
        return _tr('Connecting…', 'जडान हुँदैछ…');
      case GeminiLiveStatus.listening:
        return _tr('Listening…', 'सुनिँदैछ…');
      case GeminiLiveStatus.speaking:
        return _tr('Wakil is speaking…', 'वकिल बोल्दैछ…');
      case GeminiLiveStatus.error:
        return _tr('Live voice unavailable', 'प्रत्यक्ष आवाज उपलब्ध छैन');
      case GeminiLiveStatus.idle:
        return _tr('Tap to talk', 'बोल्न ट्याप गर्नुहोस्');
    }
  }

  String get _statusSubtitle {
    switch (_live.status) {
      case GeminiLiveStatus.connecting:
        return _tr(
          'Opening Gemini 4 Live session…',
          'जेमिनी ४ लाइभ सत्र खोल्दैछ…',
        );
      case GeminiLiveStatus.listening:
        return _tr(
          'Just start speaking — Wakil replies by voice.',
          'बोल्न सुरु गर्नुहोस् — वकिलले आवाजमै जवाफ दिनेछ।',
        );
      case GeminiLiveStatus.speaking:
        return _tr(
          'You can interrupt any time by speaking.',
          'तपाईं बोलेर कुनै पनि समय रोक्न सक्नुहुन्छ।',
        );
      case GeminiLiveStatus.error:
        return _live.errorMessage ??
            _tr(
              'Could not start Live voice. Please try again.',
              'प्रत्यक्ष आवाज सुरु गर्न सकिएन। फेरि प्रयास गर्नुहोस्।',
            );
      case GeminiLiveStatus.idle:
        return _tr(
          'Speak in English, नेपाली, or Nepglish',
          'नेपाली, अंग्रेजी वा नेपग्लिसमा बोल्नुहोस्',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final detected = PromptScriptDetector.detect(
      _live.userTranscript.trim().isNotEmpty
          ? _live.userTranscript
          : _selectedTranscript,
    );
    final userText = _live.userTranscript.trim();
    final assistantText = _live.assistantTranscript.trim();
    final hasLiveTranscript = userText.isNotEmpty || assistantText.isNotEmpty;
    final isActive = _live.isActive;
    final canType = _live.status == GeminiLiveStatus.listening ||
        _live.status == GeminiLiveStatus.speaking;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.94;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final darkSheetTheme = Theme.of(context).copyWith(
      brightness: Brightness.dark,
      colorScheme: Theme.of(context).colorScheme.copyWith(
        brightness: Brightness.dark,
        surface: const Color(0xFF181920),
        onSurface: _liveTextPrimary,
        surfaceContainerLowest: const Color(0xFF0E0F14),
        surfaceContainerLow: const Color(0xFF1A1C24),
        surfaceContainer: const Color(0xFF222530),
        primary: _liveTextPrimary,
        onPrimary: _liveBgTop,
      ),
      inputDecorationTheme: const InputDecorationTheme(
        filled: false,
        fillColor: Colors.transparent,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
        errorBorder: InputBorder.none,
        focusedErrorBorder: InputBorder.none,
        hintStyle: TextStyle(fontSize: 12.5, color: _liveTextMuted),
      ),
      chipTheme: Theme.of(context).chipTheme.copyWith(
        backgroundColor: _liveSurface,
        selectedColor: _liveTextPrimary,
        disabledColor: _liveSurface,
        side: const BorderSide(color: _liveHairline),
        shape: const StadiumBorder(),
        labelStyle: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: _liveTextPrimary,
        ),
        secondaryLabelStyle: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: _liveBgTop,
        ),
      ),
    );

    return Theme(
      data: darkSheetTheme,
      child: Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        key: const Key('us17_live_voice_sheet'),
        height: maxHeight,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[_liveBgTop, _liveBgBottom],
          ),
          border: const Border(
            top: BorderSide(color: _liveHairline, width: 1),
          ),
          boxShadow: const <BoxShadow>[
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 48,
              spreadRadius: -10,
              offset: Offset(0, -8),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              _buildTopBar(),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 2, 22, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(child: _buildOrb()),
                      const SizedBox(height: 10),
                      Text(
                        _statusTitle,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 24,
                          height: 30 / 24,
                          fontWeight: FontWeight.w600,
                          color: _liveTextPrimary,
                          letterSpacing: -0.4,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _statusSubtitle,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 13,
                          height: 19 / 13,
                          fontWeight: FontWeight.w400,
                          color: _liveTextSecondary,
                        ),
                      ),
                      const SizedBox(height: 14),
                      _buildPreviewCard(
                        detected: detected,
                        userText: userText,
                        assistantText: assistantText,
                        hasLiveTranscript: hasLiveTranscript,
                      ),
                      const SizedBox(height: 14),
                      _buildTalkPill(isActive: isActive),
                      const SizedBox(height: 10),
                      _buildTypedRow(canType: canType),
                    ],
                  ),
                ),
              ),
              // Pinned footer so quick queries and primary actions remain
              // reachable even in compact viewports and while transcripts grow.
              Container(
                padding: const EdgeInsets.fromLTRB(22, 8, 22, 10),
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: _liveHairline)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      _tr('QUICK VOICE QUERIES', 'द्रुत आवाज प्रश्नहरू'),
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: _liveTextMuted,
                        letterSpacing: 0.55,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final preset in widget.presets)
                          _buildPresetChip(preset),
                      ],
                    ),
                    const SizedBox(height: 10),
                    ElevatedButton.icon(
                      key: const Key('us17_live_voice_submit_button'),
                      onPressed: _submitPreset,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _liveTextPrimary,
                        foregroundColor: _liveBgTop,
                        elevation: 0,
                        minimumSize: const Size(double.infinity, 50),
                        shape: const StadiumBorder(),
                      ),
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
                    const SizedBox(height: 10),
                    OutlinedButton(
                      key: const Key('us17_live_voice_close_button'),
                      onPressed: _close,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _liveTextPrimary,
                        side: const BorderSide(color: _liveHairline),
                        minimumSize: const Size(double.infinity, 46),
                        shape: const StadiumBorder(),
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
            ],
          ),
        ),
      ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 12, 6),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: _liveTextPrimary,
              shape: BoxShape.circle,
              boxShadow: const <BoxShadow>[
                BoxShadow(color: Color(0x33FFFFFF), blurRadius: 22),
              ],
            ),
            child: const WakilLogo(size: 26),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        _tr('Wakil Live Voice', 'वकिल प्रत्यक्ष आवाज'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: _liveTextPrimary,
                          letterSpacing: -0.3,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: _liveSurface,
                        borderRadius: BorderRadius.circular(9999),
                        border: Border.all(color: _liveHairline),
                      ),
                      child: Text(
                        _tr('LIVE', 'प्रत्यक्ष'),
                        style: const TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: _liveTextPrimary,
                          letterSpacing: 0.7,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  _tr(
                    'Gemini 4 Live • realtime voice',
                    'जेमिनी ४ लाइभ • प्रत्यक्ष आवाज',
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: _liveTextMuted,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: const Key('us17_live_voice_top_close_button'),
            onPressed: _close,
            tooltip: _tr('Close', 'बन्द गर्नुहोस्'),
            icon: const Icon(
              Icons.close,
              size: 20,
              color: _liveTextSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrb() {
    final level = _live.level.clamp(0.0, 1.0);
    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, _) {
        final active = _live.isActive;
        final pulse = active ? _pulse.value : 0.0;
        final ringSize = 132.0 + (active ? 26.0 * pulse + 26.0 * level : 0.0);
        final haloAlpha = active ? 0.16 + 0.10 * pulse + 0.2 * level : 0.09;
        return SizedBox(
          width: 168,
          height: 150,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: ringSize,
                height: ringSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _liveTextPrimary.withValues(alpha: haloAlpha * 0.4),
                  border: Border.all(
                    color: _liveTextPrimary.withValues(alpha: haloAlpha),
                    width: 1.2,
                  ),
                ),
              ),
              Container(
                width: 92,
                height: 92,
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _liveTextPrimary,
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: _liveTextPrimary.withValues(
                        alpha: active ? 0.24 + 0.16 * pulse : 0.12,
                      ),
                      blurRadius: active ? 38 : 24,
                      spreadRadius: active ? 2 : 0,
                    ),
                  ],
                ),
                child: const WakilLogo(size: 48),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPreviewCard({
    required DetectedInputScript detected,
    required String userText,
    required String assistantText,
    required bool hasLiveTranscript,
  }) {
    final isListeningStatus =
        _live.status == GeminiLiveStatus.listening ||
        _live.status == GeminiLiveStatus.speaking ||
        _live.status == GeminiLiveStatus.connecting;
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          key: const Key('us17_live_voice_preview'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: _liveSurface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: _liveHairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: isListeningStatus
                          ? _liveTextPrimary
                          : _liveTextMuted,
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
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: _liveTextSecondary,
                        letterSpacing: 0.45,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _liveScriptBadge(detected),
                ],
              ),
              const SizedBox(height: 12),
              if (userText.isNotEmpty) ...[
                Text(
                  _tr('YOU', 'तपाईं'),
                  style: const TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: _liveTextMuted,
                    letterSpacing: 0.7,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  userText,
                  style: const TextStyle(
                    fontSize: 13.5,
                    height: 1.4,
                    fontWeight: FontWeight.w500,
                    color: _liveTextPrimary,
                  ),
                ),
                const SizedBox(height: 10),
              ],
              if (assistantText.isNotEmpty) ...[
                Text(
                  _tr('WAKIL', 'वकिल'),
                  style: const TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: _liveTextMuted,
                    letterSpacing: 0.7,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  assistantText,
                  style: const TextStyle(
                    fontSize: 13.5,
                    height: 1.45,
                    fontWeight: FontWeight.w400,
                    color: _liveTextPrimary,
                  ),
                ),
              ],
              if (!hasLiveTranscript)
                Text(
                  '"$_selectedTranscript"',
                  style: const TextStyle(
                    fontSize: 14,
                    height: 1.45,
                    fontWeight: FontWeight.w500,
                    color: _liveTextPrimary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _liveScriptBadge(DetectedInputScript script) {
    final isEnglish = script == DetectedInputScript.english;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: isEnglish ? _liveTextPrimary : _liveSurface,
        borderRadius: BorderRadius.circular(9999),
        border: Border.all(color: _liveHairline),
      ),
      child: Text(
        script.badgeLabel,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: isEnglish ? _liveBgTop : _liveTextPrimary,
          letterSpacing: 0.25,
        ),
      ),
    );
  }

  Widget _buildPresetChip(({String label, String transcript}) preset) {
    final selected = _selectedTranscript == preset.transcript;
    return ChoiceChip(
      label: Text(
        preset.label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          color: selected ? _liveBgTop : _liveTextPrimary,
        ),
      ),
      selected: selected,
      onSelected: (_) {
        setState(() {
          _selectedTranscript = preset.transcript;
        });
      },
      color: WidgetStateProperty.resolveWith<Color>(
        (states) => states.contains(WidgetState.selected)
            ? _liveTextPrimary
            : const Color(0x1FFFFFFF),
      ),
      selectedColor: _liveTextPrimary,
      backgroundColor: const Color(0x1FFFFFFF),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        color: selected ? _liveBgTop : _liveTextPrimary,
      ),
      showCheckmark: false,
      side: BorderSide(
        color: selected ? _liveTextPrimary : const Color(0x33FFFFFF),
      ),
      shape: const StadiumBorder(),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    );
  }

  Widget _buildTalkPill({required bool isActive}) {
    final label = switch (_live.status) {
      GeminiLiveStatus.connecting => _tr('Connecting…', 'जडान हुँदैछ…'),
      GeminiLiveStatus.listening => _tr('Stop Live', 'लाइभ रोक्नुहोस्'),
      GeminiLiveStatus.speaking => _tr('Stop Live', 'लाइभ रोक्नुहोस्'),
      GeminiLiveStatus.error => _tr('Try Live Again', 'फेरि प्रयास गर्नुहोस्'),
      GeminiLiveStatus.idle => _tr('Start Live Voice', 'लाइभ आवाज सुरु'),
    };
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(9999),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: _liveTextPrimary.withValues(alpha: isActive ? 0.30 : 0.16),
            blurRadius: isActive ? 34 : 22,
            spreadRadius: isActive ? 1 : -2,
          ),
        ],
      ),
      child: Material(
        color: _liveTextPrimary,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const Key('us17_live_talk_button'),
          onTap: _submitting ? null : _toggleTalk,
          child: Container(
            height: 56,
            padding: const EdgeInsets.symmetric(horizontal: 22),
            alignment: Alignment.center,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  isActive ? Icons.stop_rounded : Icons.mic_none_rounded,
                  size: 22,
                  color: _liveBgTop,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: _liveBgTop,
                      letterSpacing: -0.2,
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

  Widget _buildTypedRow({required bool canType}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
      decoration: BoxDecoration(
        color: _liveSurface,
        borderRadius: BorderRadius.circular(9999),
        border: Border.all(color: _liveHairline),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const Key('us17_live_text_field'),
              controller: _typedController,
              enabled: canType,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _sendTyped(),
              style: const TextStyle(
                fontSize: 13,
                color: _liveTextPrimary,
                fontWeight: FontWeight.w500,
              ),
              cursorColor: _liveTextPrimary,
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                fillColor: Colors.transparent,
                contentPadding: const EdgeInsets.symmetric(
                  vertical: 10,
                  horizontal: 2,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                focusedErrorBorder: InputBorder.none,
                hintText: canType
                    ? _tr('Ask Wakil anything…', 'वकिललाई सोध्नुहोस्…')
                    : _tr(
                        'Start live voice to type or talk',
                        'टाइप वा बोल्न लाइभ सुरु गर्नुहोस्',
                      ),
                hintStyle: const TextStyle(
                  fontSize: 12.5,
                  color: _liveTextMuted,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            key: const Key('us17_live_text_send_button'),
            onPressed: canType ? _sendTyped : null,
            tooltip: _tr('Send', 'पठाउनुहोस्'),
            icon: Icon(
              Icons.arrow_upward_rounded,
              size: 18,
              color: canType ? _liveBgTop : _liveTextMuted,
            ),
            style: IconButton.styleFrom(
              backgroundColor:
                  canType ? _liveTextPrimary : _liveTextPrimary.withValues(alpha: 0.12),
              minimumSize: const Size(34, 34),
              padding: EdgeInsets.zero,
            ),
          ),
        ],
      ),
    );
  }
}
