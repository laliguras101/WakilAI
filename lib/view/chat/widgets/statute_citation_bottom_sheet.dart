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

  /// Optional copy handler override (tests); defaults to clipboard + toast.
  final ValueChanged<String>? onCopyText;

  /// Optional live backend loader invoked when [detail] has no verbatim text.
  final Future<StatuteCitationDetail?> Function()? onLoadDetail;

  const StatuteCitationBottomSheet({
    super.key,
    required this.detail,
    this.isNepali = false,
    this.onCopyText,
    this.onLoadDetail,
  });

  @override
  State<StatuteCitationBottomSheet> createState() =>
      _StatuteCitationBottomSheetState();
}

class _StatuteCitationBottomSheetState
    extends State<StatuteCitationBottomSheet> {
  late bool _showNepali;
  late StatuteCitationDetail _detail;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _showNepali = widget.isNepali;
    _detail = widget.detail;
    if (_bodyText.trim().isEmpty && widget.onLoadDetail != null) {
      _hydrateDetail();
    }
  }

  Future<void> _hydrateDetail() async {
    setState(() => _isLoading = true);
    try {
      final fetched = await widget.onLoadDetail!();
      if (!mounted) return;
      if (fetched != null &&
          (fetched.text.trim().isNotEmpty ||
              fetched.textEn.trim().isNotEmpty ||
              fetched.textNp.trim().isNotEmpty)) {
        setState(() {
          _detail = StatuteCitationDetail(
            citationLabel: _detail.citationLabel.trim().isNotEmpty
                ? _detail.citationLabel
                : fetched.citationLabel,
            actName: fetched.actName.trim().isNotEmpty
                ? fetched.actName
                : _detail.actName,
            sectionNum: fetched.sectionNum.trim().isNotEmpty
                ? fetched.sectionNum
                : _detail.sectionNum,
            sectionTitle: fetched.sectionTitle.trim().isNotEmpty
                ? fetched.sectionTitle
                : _detail.sectionTitle,
            chapter: fetched.chapter.trim().isNotEmpty
                ? fetched.chapter
                : _detail.chapter,
            category: fetched.category.trim().isNotEmpty
                ? fetched.category
                : _detail.category,
            text: fetched.text,
            textNp: fetched.textNp,
            textEn: fetched.textEn,
            precedentNotes: _detail.precedentNotes.isNotEmpty
                ? _detail.precedentNotes
                : fetched.precedentNotes,
          );
        });
      }
    } catch (_) {
      // Keep graceful offline label-only state.
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  String get _bodyText => _detail.textForTab(isNepali: _showNepali);

  Future<void> _handleCopy() async {
    final detail = _detail;
    final attribution = detail.citationLabel.trim();
    final provenance = <String>[
      if (detail.actName.trim().isNotEmpty &&
          detail.actName.trim() != attribution)
        detail.actName.trim(),
      if (detail.chapter.trim().isNotEmpty) detail.chapter.trim(),
      if (detail.sectionTitle.trim().isNotEmpty) detail.sectionTitle.trim(),
    ];
    final buf = StringBuffer();
    if (attribution.isNotEmpty) {
      buf.writeln('Citation: $attribution');
    }
    if (provenance.isNotEmpty) {
      buf.writeln('Source: ${provenance.join(' · ')}');
    }
    if (buf.isNotEmpty && _bodyText.trim().isNotEmpty) {
      buf.writeln();
    }
    buf.write(_bodyText.trim());
    if (detail.hasPrecedentNotes) {
      buf.writeln();
      for (final note in detail.precedentNotes) {
        final summary = note.summaryFor(isNepali: widget.isNepali).trim();
        final heading = [
          if (note.decisionNumber.trim().isNotEmpty) note.decisionNumber.trim(),
          if (note.benchType.trim().isNotEmpty) note.benchType.trim(),
        ].join(' · ');
        if (heading.isNotEmpty || summary.isNotEmpty) {
          buf.writeln('\nSupreme Court Precedent Note: $heading');
          if (summary.isNotEmpty) buf.writeln(summary);
        }
      }
    }
    final payload = buf.toString().trim();
    if (widget.onCopyText != null) {
      widget.onCopyText!(payload);
      return;
    }
    await Clipboard.setData(ClipboardData(text: payload));
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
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
    final detail = _detail;
    final isNp = widget.isNepali;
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
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            child: Column(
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
                        color: AppColors.accentSoft,
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: const Icon(
                        Icons.gavel_outlined,
                        size: 17,
                        color: AppColors.accentDeep,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SelectableText(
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
                            SelectableText(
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
                const SizedBox(height: 12),
                _buildLanguageTabs(isNp),
                const SizedBox(height: 14),
                if (_bodyText.trim().isNotEmpty)
                  SelectableText(
                    _bodyText.trim(),
                    key: const Key('statute_sheet_body_text'),
                    style: const TextStyle(
                      fontSize: 14,
                      height: 1.55,
                      color: AppColors.textPrimary,
                    ),
                  )
                else if (_isLoading)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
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
                            isNp
                                ? 'कानुनी पाठ लोड हुँदैछ…'
                                : 'Loading verbatim statute text…',
                            style: const TextStyle(
                              fontSize: 13.5,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  Text(
                    isNp ? 'यो सन्दर्भको मूल पाठ हाल उपलब्ध छैन।' : 'Verbatim text for this citation is not available offline yet.',
                    key: const Key('statute_sheet_body_empty'),
                    style: const TextStyle(
                      fontSize: 13.5,
                      height: 1.5,
                      color: AppColors.textSecondary,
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
                    onPressed:
                        (_bodyText.trim().isEmpty &&
                            (widget.onLoadDetail == null ||
                                _isLoading ||
                                detail.citationLabel.trim().isEmpty))
                        ? null
                        : _handleCopy,
                    icon: const Icon(Icons.copy_outlined, size: 16),
                    label: Text(
                      _bodyText.trim().isEmpty && widget.onLoadDetail != null
                          ? (isNp ? 'उद्धरण कपी गर्नुहोस्' : 'Copy Citation')
                          : (isNp ? 'पाठ कपी गर्नुहोस्' : 'Copy Text'),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.accent,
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
                    ? AppColors.accent
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(9999),
                boxShadow: selected ? AppColors.accentShadow(alpha: 0.22) : null,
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
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(9999),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Row(
        children: [
          tab(
            key: const Key('statute_tab_np'),
            label: isNp ? 'नेपाली मूल पाठ' : 'नेपाली मूल पाठ',
            selected: _showNepali,
            onTap: () => setState(() => _showNepali = true),
          ),
          const SizedBox(width: 6),
          tab(
            key: const Key('statute_tab_en'),
            label: isNp ? 'आधिकारिक अनुवाद' : 'Authorized Translation',
            selected: !_showNepali,
            onTap: () => setState(() => _showNepali = false),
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
        color: AppColors.amberSoft.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: AppColors.amber.withValues(alpha: 0.22),
        ),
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
            SelectableText(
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
            SelectableText(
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
  ValueChanged<String>? onCopyText,
  Future<StatuteCitationDetail?> Function()? onLoadDetail,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: AppColors.surfacePure,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (sheetContext) => StatuteCitationBottomSheet(
      detail: detail,
      isNepali: isNepali,
      onCopyText: onCopyText,
      onLoadDetail: onLoadDetail,
    ),
  );
}
