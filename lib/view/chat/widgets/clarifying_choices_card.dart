import 'package:flutter/material.dart';

import '../../../constants/app_colors.dart';
import '../../../models/clarifying_choices.dart';
import '../../../services/interaction_feedback.dart';
import '../../widgets/bouncy_press.dart';

/// Interactive Gemini-style clarifying choice card displayed beneath an
/// assistant response when key facts are missing. Every question always
/// includes an **Other** (`अन्य`) option that opens an inline text box so the
/// user can type a custom reply, and supports multi-question progression.
class ClarifyingChoicesCard extends StatefulWidget {
  final String messageId;
  final List<ClarifyingQuestion> questions;
  final bool isNepali;

  /// When true, a newer user message already follows this assistant bubble, so
  /// the card renders collapsed in a quiet answered state.
  final bool isSuperseded;

  /// Disables submission while another turn is already in flight.
  final bool isBusy;

  /// Invoked with the clean formatted user reply when the user submits.
  final ValueChanged<String> onSubmitReply;

  const ClarifyingChoicesCard({
    super.key,
    required this.messageId,
    required this.questions,
    required this.onSubmitReply,
    this.isNepali = false,
    this.isSuperseded = false,
    this.isBusy = false,
  });

  @override
  State<ClarifyingChoicesCard> createState() => _ClarifyingChoicesCardState();
}

class _ClarifyingChoicesCardState extends State<ClarifyingChoicesCard> {
  static const String _otherSentinel = '__WAKIL_OTHER__';

  int _currentIndex = 0;
  bool _submitted = false;
  final Map<int, Set<String>> _selections = <int, Set<String>>{};
  final Map<int, TextEditingController> _otherControllers =
      <int, TextEditingController>{};
  final Map<int, FocusNode> _otherFocusNodes = <int, FocusNode>{};

  String _tr(String en, String np) => widget.isNepali ? np : en;

  TextEditingController _otherControllerFor(int index) {
    return _otherControllers.putIfAbsent(index, () {
      final ctrl = TextEditingController();
      ctrl.addListener(() {
        if (mounted) setState(() {});
      });
      return ctrl;
    });
  }

  FocusNode _otherFocusFor(int index) {
    return _otherFocusNodes.putIfAbsent(index, FocusNode.new);
  }

  @override
  void dispose() {
    for (final ctrl in _otherControllers.values) {
      ctrl.dispose();
    }
    for (final node in _otherFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  bool _isOtherSelected(int index) {
    return _selections[index]?.contains(_otherSentinel) == true;
  }

  bool _isQuestionAnswered(int index) {
    final q = widget.questions[index];
    final selected = _selections[index] ?? const <String>{};
    if (q.options.isEmpty) {
      return _otherControllerFor(index).text.trim().isNotEmpty;
    }
    final hasPreset = selected.any((s) => s != _otherSentinel);
    final hasOtherText =
        selected.contains(_otherSentinel) &&
        _otherControllerFor(index).text.trim().isNotEmpty;
    return hasPreset || hasOtherText;
  }

  String _answerTextFor(int index) {
    final q = widget.questions[index];
    final selected = _selections[index] ?? const <String>{};
    final parts = <String>[];
    if (q.options.isNotEmpty) {
      for (final opt in q.options) {
        if (selected.contains(opt)) {
          parts.add(opt);
        }
      }
    }
    if (q.options.isEmpty || selected.contains(_otherSentinel)) {
      final custom = _otherControllerFor(index).text.trim();
      if (custom.isNotEmpty) {
        parts.add(custom);
      }
    }
    return parts.join(', ');
  }

  void _toggleOption(int index, String option) {
    if (_submitted || widget.isBusy) return;
    InteractionFeedback.tap();
    final q = widget.questions[index];
    setState(() {
      final set = _selections.putIfAbsent(index, () => <String>{});
      if (q.allowMultiple) {
        if (!set.remove(option)) {
          set.add(option);
        }
      } else {
        set
          ..clear()
          ..add(option);
      }
    });
  }

  void _toggleOther(int index) {
    if (_submitted || widget.isBusy) return;
    InteractionFeedback.tap();
    final q = widget.questions[index];
    final willSelect = !_isOtherSelected(index);
    setState(() {
      final set = _selections.putIfAbsent(index, () => <String>{});
      if (q.allowMultiple) {
        if (willSelect) {
          set.add(_otherSentinel);
        } else {
          set.remove(_otherSentinel);
        }
      } else {
        set.clear();
        if (willSelect) {
          set.add(_otherSentinel);
        }
      }
    });
    if (willSelect) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _otherFocusFor(index).requestFocus();
        }
      });
    }
  }

  bool get _hasAnyAnswer {
    for (var i = 0; i < widget.questions.length; i++) {
      if (_isQuestionAnswered(i)) return true;
    }
    return false;
  }

  void _handlePrimaryAction() {
    if (_submitted || widget.isBusy) return;
    final total = widget.questions.length;
    if (_currentIndex < total - 1) {
      InteractionFeedback.tap();
      setState(() => _currentIndex += 1);
      return;
    }
    if (!_hasAnyAnswer) return;

    InteractionFeedback.tap();
    final lines = <String>[];
    for (var i = 0; i < total; i++) {
      final answer = _answerTextFor(i);
      if (answer.isEmpty) continue;
      final q = widget.questions[i].question;
      lines.add('$q — $answer');
    }
    if (lines.isEmpty) return;

    setState(() => _submitted = true);
    widget.onSubmitReply(lines.join('\n'));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.questions.isEmpty) return const SizedBox.shrink();

    if (_submitted || widget.isSuperseded) {
      return Container(
        key: ValueKey<String>('choices_answered_${widget.messageId}'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.surfaceLow.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.check_circle_outline_rounded,
              size: 14,
              color: AppColors.textMuted,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                _submitted
                    ? _tr('Reply sent', 'जवाफ पठाइयो')
                    : _tr('Follow-up questions', 'थप प्रश्नहरू'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: AppColors.textMuted,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final total = widget.questions.length;
    final safeIdx = _currentIndex.clamp(0, total - 1);
    final q = widget.questions[safeIdx];
    final selected = _selections[safeIdx] ?? const <String>{};
    final openEndedOnly = q.options.isEmpty;
    final showOtherField = openEndedOnly || selected.contains(_otherSentinel);
    final isLast = safeIdx == total - 1;
    final currentAnswered = _isQuestionAnswered(safeIdx);
    final canPressPrimary =
        !widget.isBusy && (isLast ? _hasAnyAnswer : currentAnswered);

    return Container(
      key: ValueKey<String>('clarifying_choices_card_${widget.messageId}'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.hairline, width: 1.0),
      ),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.help_outline_rounded,
                  size: 14,
                  color: AppColors.textSecondary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _tr('Choose an option', 'विकल्प छान्नुहोस्'),
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                      color: AppColors.textMuted,
                    ),
                  ),
                ),
                if (total > 1)
                  Text(
                    '${safeIdx + 1} / $total',
                    key: ValueKey<String>('choices_step_${widget.messageId}'),
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textSecondary,
                      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              q.question,
              key: ValueKey<String>(
                'choices_question_${widget.messageId}_$safeIdx',
              ),
              style: const TextStyle(
                fontSize: 14.5,
                height: 1.42,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 10),
            for (var i = 0; i < q.options.length; i++) ...[
              _buildOptionRow(
                optionKey: ValueKey<String>(
                  'choice_opt_${widget.messageId}_${safeIdx}_$i',
                ),
                label: q.options[i],
                selected: selected.contains(q.options[i]),
                multi: q.allowMultiple,
                onTap: () => _toggleOption(safeIdx, q.options[i]),
              ),
              const SizedBox(height: 6),
            ],
            if (!openEndedOnly) ...[
              _buildOptionRow(
                optionKey: ValueKey<String>(
                  'choice_other_${widget.messageId}_$safeIdx',
                ),
                label: _tr('Other (type your own)', 'अन्य (आफैं लेख्नुहोस्)'),
                selected: selected.contains(_otherSentinel),
                multi: q.allowMultiple,
                isOther: true,
                onTap: () => _toggleOther(safeIdx),
              ),
            ],
            if (showOtherField) ...[
              if (!openEndedOnly) const SizedBox(height: 8),
              TextField(
                key: ValueKey<String>(
                  'choice_other_input_${widget.messageId}_$safeIdx',
                ),
                controller: _otherControllerFor(safeIdx),
                focusNode: _otherFocusFor(safeIdx),
                enabled: !widget.isBusy,
                minLines: 1,
                maxLines: 3,
                textInputAction: isLast
                    ? TextInputAction.send
                    : TextInputAction.next,
                onSubmitted: (_) {
                  if (canPressPrimary) _handlePrimaryAction();
                },
                style: const TextStyle(
                  fontSize: 14,
                  color: AppColors.textPrimary,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  hintText:
                      q.otherHint ??
                      _tr('Type your answer…', 'आफ्नो उत्तर लेख्नुहोस्…'),
                  filled: true,
                  fillColor: AppColors.surfaceLow,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 11,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.hairline),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.hairline),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                      color: AppColors.ink,
                      width: 1.2,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                if (safeIdx > 0)
                  TextButton(
                    key: ValueKey<String>('choices_back_${widget.messageId}'),
                    onPressed: widget.isBusy
                        ? null
                        : () {
                            InteractionFeedback.tap();
                            setState(() => _currentIndex = safeIdx - 1);
                          },
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.textSecondary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(_tr('Back', 'अघिल्लो')),
                  )
                else if (!isLast)
                  TextButton(
                    key: ValueKey<String>('choices_skip_${widget.messageId}'),
                    onPressed: widget.isBusy
                        ? null
                        : () {
                            InteractionFeedback.tap();
                            setState(() => _currentIndex = safeIdx + 1);
                          },
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.textMuted,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(_tr('Skip', 'छोड्नुहोस्')),
                  ),
                const Spacer(),
                FilledButton(
                  key: ValueKey<String>('choices_submit_${widget.messageId}'),
                  onPressed: canPressPrimary ? _handlePrimaryAction : null,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.ink,
                    foregroundColor: AppColors.surfacePure,
                    disabledBackgroundColor: AppColors.surfaceHighest,
                    disabledForegroundColor: AppColors.textMuted,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 10,
                    ),
                    minimumSize: const Size(0, 36),
                    shape: const StadiumBorder(),
                  ),
                  child: Text(
                    isLast ? _tr('Send', 'पठाउनुहोस्') : _tr('Next', 'अर्को'),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOptionRow({
    required Key optionKey,
    required String label,
    required bool selected,
    required bool multi,
    bool isOther = false,
    required VoidCallback onTap,
  }) {
    return BouncyPress(
      pressedScale: 0.985,
      child: Material(
        color: selected ? AppColors.surfaceLow : AppColors.surfacePure,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: optionKey,
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? AppColors.ink : AppColors.hairline,
                width: selected ? 1.25 : 1.0,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  isOther
                      ? Icons.edit_outlined
                      : (multi
                            ? (selected
                                  ? Icons.check_box_rounded
                                  : Icons.check_box_outline_blank_rounded)
                            : (selected
                                  ? Icons.radio_button_checked_rounded
                                  : Icons.radio_button_unchecked_rounded)),
                  size: 18,
                  color: selected ? AppColors.ink : AppColors.textMuted,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13.8,
                      height: 1.32,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: AppColors.textPrimary,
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
}
