import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../constants/app_colors.dart';
import '../../../models/statute_citation.dart';

/// Verbatim statute bottom sheet opened from a citation chip (`US-29`/`US-30`),
/// with authentic-Nepali / authorized-translation tabs (`US-31`), a Supreme
/// Court Precedent Note callout (`US-32`), one-tap copy (`US-33`), and
/// scrim / close-button / drag dismissal (`US-35`).
class StatuteCitationBottomSheet extends StatefulWidget {
  /// Structured citation behind the tapped chip.
  final StatuteCitationDetail detail;

  /// Whether the surrounding UI is in Nepali (initial tab + copy).
  final bool isNepali;

  /// Whether this statute already has a recorded copy in local history (`US-33`).
  final bool initiallyCopied;

  /// Optional copy handler override (tests); defaults to clipboard + toast.
  final ValueChanged<String>? onCopyText;

  /// Optional callback fired whenever verbatim statutory text is copied (`US-33`).
  final void Function(String payload, bool isNepaliTab)? onCopyRecorded;

  const StatuteCitationBottomSheet({
    super.key,
    required this.detail,
    this.isNepali = false,
    this.initiallyCopied = false,
    this.onCopyText,
    this.onCopyRecorded,
  });

  @override
  State<StatuteCitationBottomSheet> createState() =>
      _StatuteCitationBottomSheetState();
}

class _StatuteCitationBottomSheetState
    extends State<StatuteCitationBottomSheet> {
  late bool _showNepali;
  late bool _copiedRecently;
  Timer? _copyResetTimer;

  @override
  void initState() {
    super.initState();
    _showNepali = widget.isNepali;
    _copiedRecently = widget.initiallyCopied;
  }

  @override
  void dispose() {
    _copyResetTimer?.cancel();
    super.dispose();
  }

  String get _bodyText => widget.detail.textForTab(isNepali: _showNepali);

  String get _copyPayload =>
      widget.detail.formatVerbatimCopyPayload(isNepali: _showNepali);

  void _selectLanguageTab(bool showNepali) {
    if (_showNepali == showNepali) {
      return;
    }
    _copyResetTimer?.cancel();
    setState(() {
      _showNepali = showNepali;
      _copiedRecently = false;
    });
  }

  void _markCopied() {
    _copyResetTimer?.cancel();
    if (mounted) {
      setState(() {
        _copiedRecently = true;
      });
    }
    _copyResetTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) {
        return;
      }
      setState(() {
        _copiedRecently = false;
      });
    });
  }

  Future<void> _handleCopy() async {
    final payload = _copyPayload;
    if (payload.isEmpty) {
      return;
    }
    final copiedNepali = _showNepali;
    _markCopied();
    widget.onCopyRecorded?.call(payload, copiedNepali);
    if (widget.onCopyText != null) {
      widget.onCopyText!(payload);
      return;
    }
    await Clipboard.setData(ClipboardData(text: payload));
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            widget.isNepali ? 'कानुनी पाठ कपी गरियो' : 'Statute text copied',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final detail = widget.detail;
    final isNp = widget.isNepali;
    final bodyText = _bodyText.trim();
    final canCopy = _copyPayload.isNotEmpty;
    final isCopiedState = _copiedRecently && canCopy;
    final cardHeading = detail.sectionTitle.trim().isNotEmpty
        ? detail.sectionTitle.trim()
        : detail.citationLabel.trim();
    final cardCopyLabel = isCopiedState
        ? (isNp ? 'कपी भयो' : 'Copied')
        : (isNp && _showNepali ? 'पाठ कपी गर्नुहोस्' : 'Copy Text');
    final bottomCopyLabel = isNp
        ? (isCopiedState ? 'क्लिपबोर्डमा कपी गरियो' : 'कानुनी पाठ कपी गर्नुहोस्')
        : (isCopiedState ? 'Copied with Citation' : 'Copy Verbatim Statute');

    final provenance = <String>[
      if (detail.actName.trim().isNotEmpty &&
          detail.actName.trim() != detail.citationLabel.trim())
        detail.actName.trim(),
      if (detail.chapter.trim().isNotEmpty) detail.chapter.trim(),
      if (detail.sectionTitle.trim().isNotEmpty) detail.sectionTitle.trim(),
      if (detail.sectionNum.trim().isNotEmpty &&
          detail.sectionTitle.trim().isEmpty)
        'Sec. ${detail.sectionNum.trim()}',
    ];

    return Container(
      key: const Key('statute_citation_bottom_sheet'),
      width: double.infinity,
      decoration: const BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.gavel_outlined,
                      size: 18,
                      color: AppColors.primaryBlack,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            detail.citationLabel.trim().isNotEmpty
                                ? detail.citationLabel.trim()
                                : (isNp
                                      ? 'कानुनी सन्दर्भ'
                                      : 'Statute Citation'),
                            style: const TextStyle(
                              fontSize: 15,
                              height: 1.3,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          if (provenance.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              provenance.join(' · '),
                              style: const TextStyle(
                                fontSize: 12,
                                height: 1.35,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    IconButton(
                      key: const Key('statute_sheet_close_button'),
                      tooltip: isNp ? 'बन्द गर्नुहोस्' : 'Close',
                      icon: const Icon(Icons.close, size: 20),
                      color: AppColors.textOnVariant,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildLanguageTabs(isNp),
                      const SizedBox(height: 14),
                      Container(
                        key: const Key('statute_verbatim_card'),
                        width: double.infinity,
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceLow,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: AppColors.surfaceHighest),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              key: const Key('statute_verbatim_card_header'),
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (cardHeading.isNotEmpty) ...[
                                        Text(
                                          cardHeading,
                                          style: const TextStyle(
                                            fontSize: 13.5,
                                            height: 1.35,
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                      ],
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AppColors.surfaceHigh,
                                          borderRadius: BorderRadius.circular(
                                            9999,
                                          ),
                                        ),
                                        child: Text(
                                          _showNepali
                                              ? 'नेपाली प्रमाणीकरण मूल पाठ'
                                              : 'AUTHORIZED TRANSLATION',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 10,
                                            height: 1.2,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: 0.45,
                                            color: AppColors.textOnVariant,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                OutlinedButton.icon(
                                  key: const Key('statute_card_copy_button'),
                                  onPressed: canCopy ? _handleCopy : null,
                                  style: OutlinedButton.styleFrom(
                                    backgroundColor: isCopiedState
                                        ? AppColors.primaryBlack
                                        : AppColors.surfacePure,
                                    disabledBackgroundColor:
                                        AppColors.surfaceContainer,
                                    foregroundColor: isCopiedState
                                        ? AppColors.surfacePure
                                        : AppColors.textPrimary,
                                    disabledForegroundColor:
                                        AppColors.textMuted,
                                    side: BorderSide(
                                      color: isCopiedState
                                          ? AppColors.primaryBlack
                                          : AppColors.surfaceHighest,
                                    ),
                                    shape: const StadiumBorder(),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 6,
                                    ),
                                    minimumSize: const Size(0, 32),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    elevation: 0,
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  icon: Icon(
                                    isCopiedState
                                        ? Icons.check_rounded
                                        : Icons.copy_outlined,
                                    size: 13.5,
                                  ),
                                  label: Text(
                                    cardCopyLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      height: 1.15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            const Divider(
                              height: 1,
                              color: AppColors.surfaceHighest,
                            ),
                            const SizedBox(height: 12),
                            if (bodyText.isNotEmpty)
                              Text(
                                bodyText,
                                key: const Key('statute_sheet_body_text'),
                                style: const TextStyle(
                                  fontSize: 14,
                                  height: 1.55,
                                  color: AppColors.textPrimary,
                                ),
                              )
                            else
                              Text(
                                isNp
                                    ? 'यो सन्दर्भको मूल पाठ हाल उपलब्ध छैन।'
                                    : 'Verbatim text for this citation is not available offline yet.',
                                key: const Key('statute_sheet_body_empty'),
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  height: 1.5,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (detail.hasPrecedentNotes) ...[
                        const SizedBox(height: 16),
                        for (var i = 0; i < detail.precedentNotes.length; i++) ...[
                          _PrecedentNoteCard(
                            note: detail.precedentNotes[i],
                            index: i,
                            isNepali: isNp,
                          ),
                          if (i < detail.precedentNotes.length - 1)
                            const SizedBox(height: 10),
                        ],
                      ],
                      const SizedBox(height: 18),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          key: const Key('statute_sheet_copy_button'),
                          onPressed: canCopy ? _handleCopy : null,
                          icon: Icon(
                            isCopiedState
                                ? Icons.check_rounded
                                : Icons.copy_outlined,
                            size: 16,
                          ),
                          label: Text(bottomCopyLabel),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primaryBlack,
                            foregroundColor: AppColors.surfacePure,
                            disabledBackgroundColor: AppColors.surfaceContainer,
                            disabledForegroundColor: AppColors.textMuted,
                            elevation: 0,
                            padding: const EdgeInsets.symmetric(vertical: 12),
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
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLanguageTabs(bool isNp) {
    Widget tab({
      required Key key,
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          label: label,
          child: GestureDetector(
            key: key,
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected
                    ? AppColors.primaryBlack
                    : AppColors.surfaceContainer,
                borderRadius: BorderRadius.circular(9999),
              ),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: selected
                      ? AppColors.surfacePure
                      : AppColors.textOnVariant,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      key: const Key('statute_sheet_language_tabs'),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(9999),
        border: Border.all(color: AppColors.surfaceHighest),
      ),
      child: Row(
        children: [
          tab(
            key: const Key('statute_tab_np'),
            label: 'नेपाली मूल पाठ',
            selected: _showNepali,
            onTap: () => _selectLanguageTab(true),
          ),
          const SizedBox(width: 6),
          tab(
            key: const Key('statute_tab_en'),
            label: isNp ? 'आधिकारिक अनुवाद' : 'Authorized Translation',
            selected: !_showNepali,
            onTap: () => _selectLanguageTab(false),
          ),
        ],
      ),
    );
  }
}

/// `US-32` Supreme Court Precedent Note callout inside the statute sheet.
class _PrecedentNoteCard extends StatelessWidget {
  final SupremeCourtPrecedentNote note;
  final int index;
  final bool isNepali;

  const _PrecedentNoteCard({
    required this.note,
    required this.index,
    required this.isNepali,
  });

  @override
  Widget build(BuildContext context) {
    final summary = note.summaryFor(isNepali: isNepali);
    return Container(
      key: ValueKey<String>('statute_precedent_note_$index'),
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surfaceCanvas,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.surfaceHighest),
      ),
      child: Column(
        key: ValueKey<String>('statute_precedent_card_$index'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.account_balance_outlined,
                size: 15,
                color: AppColors.textMuted,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  isNepali
                      ? 'सर्वोच्च अदालतको नजिर टिप्पणी'
                      : 'SUPREME COURT PRECEDENT NOTE',
                  style: const TextStyle(
                    fontSize: 10.5,
                    height: 1.25,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (note.decisionNumber.trim().isNotEmpty)
            Text(
              note.decisionNumber.trim(),
              key: ValueKey<String>('statute_precedent_decision_$index'),
              style: const TextStyle(
                fontSize: 13.5,
                height: 1.35,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
          if (note.benchType.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              key: ValueKey<String>('statute_precedent_bench_$index'),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.surfaceContainer,
                borderRadius: BorderRadius.circular(9999),
                border: Border.all(color: AppColors.surfaceHighest),
              ),
              child: Text(
                '${isNepali ? 'इजलास' : 'Bench'}: ${note.benchType.trim()}',
                style: const TextStyle(
                  fontSize: 11,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textOnVariant,
                ),
              ),
            ),
          ],
          if (summary.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              summary,
              key: ValueKey<String>('statute_precedent_summary_$index'),
              style: const TextStyle(
                fontSize: 13.5,
                height: 1.5,
                color: AppColors.textPrimary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Opens the verbatim statute sheet (`US-29`–`US-35`) for [detail].
Future<void> showStatuteCitationBottomSheet(
  BuildContext context,
  StatuteCitationDetail detail, {
  bool isNepali = false,
  bool initiallyCopied = false,
  ValueChanged<String>? onCopyText,
  void Function(String payload, bool isNepaliTab)? onCopyRecorded,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: AppColors.surfacePure,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetContext) => StatuteCitationBottomSheet(
      detail: detail,
      isNepali: isNepali,
      initiallyCopied: initiallyCopied,
      onCopyText: onCopyText,
      onCopyRecorded: onCopyRecorded,
    ),
  );
}
