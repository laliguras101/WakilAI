import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../constants/app_colors.dart';
import '../../../models/statute_models.dart';

/// Official Nepal Law Commission provenance header with drag handle and Close
/// (`X`) button for the Verbatim Statute Bottom Sheet (`US-30`, `US-35`).
class StatuteProvenanceHeader extends StatelessWidget {
  /// Statute reference being displayed.
  final StatuteReference statute;

  /// Callback invoked when the Close (`X`) button is tapped.
  final VoidCallback onClose;

  /// Whether the surrounding workspace is in Nepali UI mode.
  final bool isNepali;

  /// Creates a [StatuteProvenanceHeader].
  const StatuteProvenanceHeader({
    super.key,
    required this.statute,
    required this.onClose,
    this.isNepali = false,
  });

  @override
  Widget build(BuildContext context) {
    final badgeLabel = statute.isVerified
        ? statute.provenanceSource
        : (isNepali
            ? '${statute.provenanceSource} (प्रमाणीकरण बाँकी)'
            : '${statute.provenanceSource} (Unverified Offline)');

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Center(
          child: Container(
            key: const Key('statute_sheet_drag_handle'),
            width: 36,
            height: 4,
            margin: const EdgeInsets.only(bottom: 14),
            decoration: BoxDecoration(
              color: AppColors.outlineVariant,
              borderRadius: BorderRadius.circular(9999),
            ),
          ),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: statute.isVerified
                    ? AppColors.primaryBlack
                    : AppColors.surfaceHigh,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                statute.kind == CitationKind.nkpPrecedent
                    ? Icons.balance_outlined
                    : Icons.verified_user_outlined,
                size: 18,
                color: statute.isVerified
                    ? AppColors.surfacePure
                    : AppColors.textPrimary,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    key: const Key('statute_provenance_badge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceLow,
                      borderRadius: BorderRadius.circular(9999),
                      border: Border.all(color: AppColors.surfaceHighest),
                    ),
                    child: Text(
                      badgeLabel,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.2,
                        color: AppColors.textOnVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    isNepali && statute.actNameNepali.trim().isNotEmpty
                        ? statute.actNameNepali
                        : statute.actName,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                      letterSpacing: -0.3,
                      height: 1.25,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: const Key('statute_sheet_close_button'),
              tooltip: isNepali ? 'बन्द गर्नुहोस्' : 'Close statute sheet',
              onPressed: onClose,
              icon: const Icon(
                Icons.close_rounded,
                size: 20,
                color: AppColors.textSecondary,
              ),
              style: IconButton.styleFrom(
                backgroundColor: AppColors.surfaceLow,
                minimumSize: const Size(36, 36),
                padding: EdgeInsets.zero,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Structured monochrome metadata cards for Act No., Chapter, and Section
/// (*Dafa*) details (`US-30`).
class StatuteMetadataGrid extends StatelessWidget {
  /// Statute reference providing the official metadata fields.
  final StatuteReference statute;

  /// Creates a [StatuteMetadataGrid].
  const StatuteMetadataGrid({
    super.key,
    required this.statute,
  });

  @override
  Widget build(BuildContext context) {
    final isNkp = statute.kind == CitationKind.nkpPrecedent;
    final sectionLabel = isNkp
        ? 'DECISION NO.'
        : (statute.actName.toLowerCase().contains('constitution')
            ? 'ARTICLE (धारा)'
            : 'SECTION (दफा)');
    final sectionValue = statute.sectionNumber.trim().isNotEmpty
        ? statute.sectionNumber
        : '—';

    return Container(
      key: const Key('statute_metadata_grid'),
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
          Row(
            children: [
              Expanded(
                child: _MetadataCell(
                  label: isNkp ? 'VOLUME / REF' : 'ACT NO.',
                  value: statute.actNo.isNotEmpty ? statute.actNo : '—',
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _MetadataCell(
                  label: sectionLabel,
                  value: sectionValue,
                  monospace: true,
                ),
              ),
            ],
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Divider(height: 1, color: AppColors.surfaceHighest),
          ),
          _MetadataCell(
            label: isNkp ? 'MATTER / CLASSIFICATION' : 'CHAPTER / PART',
            value: statute.chapter.isNotEmpty ? statute.chapter : '—',
          ),
          if (statute.sectionTitle.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              statute.sectionTitle,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.textOnVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MetadataCell extends StatelessWidget {
  final String label;
  final String value;
  final bool monospace;

  const _MetadataCell({
    required this.label,
    required this.value,
    this.monospace = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
            color: AppColors.textMuted,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            fontFamily: monospace ? 'monospace' : null,
            color: AppColors.textPrimary,
          ),
        ),
      ],
    );
  }
}

/// Segmented tab bar toggling between authentic Nepali statutory text and
/// authorized English translation inside the Statute Bottom Sheet (`US-31`).
class StatuteLanguageTabBar extends StatelessWidget {
  /// Currently selected language tab.
  final StatuteLanguageTab selectedTab;

  /// Callback invoked when the user switches tabs.
  final ValueChanged<StatuteLanguageTab> onChanged;

  /// Creates a [StatuteLanguageTabBar].
  const StatuteLanguageTabBar({
    super.key,
    required this.selectedTab,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('statute_language_tab_bar'),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.surfaceHighest),
      ),
      child: Row(
        children: [
          for (final tab in StatuteLanguageTab.values)
            Expanded(
              child: GestureDetector(
                key: ValueKey<String>('statute_tab_${tab.name}'),
                onTap: () => onChanged(tab),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: selectedTab == tab
                        ? AppColors.primaryBlack
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Text(
                    tab.label,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: selectedTab == tab
                          ? AppColors.surfacePure
                          : AppColors.textOnVariant,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Conditional Supreme Court of Nepal (NKP) Precedent Note callout box
/// displayed inside the Statute Bottom Sheet (`US-32`).
class StatutePrecedentCallout extends StatelessWidget {
  /// Linked NKP precedent note.
  final NkpPrecedentNote precedent;

  /// Active language tab determining English vs Nepali summary when available.
  final StatuteLanguageTab languageTab;

  /// Creates a [StatutePrecedentCallout].
  const StatutePrecedentCallout({
    super.key,
    required this.precedent,
    this.languageTab = StatuteLanguageTab.english,
  });

  @override
  Widget build(BuildContext context) {
    final summaryText = (languageTab == StatuteLanguageTab.nepali &&
            precedent.nepaliSummary != null &&
            precedent.nepaliSummary!.trim().isNotEmpty)
        ? precedent.nepaliSummary!
        : precedent.summary;

    return Container(
      key: const Key('statute_precedent_note_box'),
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.balance_outlined,
                size: 14,
                color: AppColors.primaryBlack,
              ),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Supreme Court Precedent Note',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              Container(
                key: const Key('statute_precedent_bench_badge'),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.surfacePure,
                  borderRadius: BorderRadius.circular(9999),
                  border: Border.all(color: AppColors.surfaceHighest),
                ),
                child: Text(
                  precedent.benchType,
                  style: const TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textOnVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            precedent.decisionId,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              fontFamily: 'monospace',
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            summaryText,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: AppColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

/// One-tap "Copy Text" button inside the verbatim statute card (`US-33`).
class StatuteCopyButton extends StatelessWidget {
  /// Callback triggered when tapped.
  final VoidCallback onCopy;

  /// Whether the button should show a transient copied confirmation label.
  final bool justCopied;

  /// Creates a [StatuteCopyButton].
  const StatuteCopyButton({
    super.key,
    required this.onCopy,
    this.justCopied = false,
  });

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      key: const Key('statute_copy_text_button'),
      onPressed: onCopy,
      icon: Icon(
        justCopied ? Icons.check_rounded : Icons.copy_rounded,
        size: 16,
        color: AppColors.primaryBlack,
      ),
      label: Text(
        justCopied ? 'Copied' : 'Copy Text',
        style: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: AppColors.primaryBlack,
        ),
      ),
      style: OutlinedButton.styleFrom(
        backgroundColor: AppColors.surfacePure,
        side: const BorderSide(color: AppColors.outlineVariant),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
    );
  }
}
