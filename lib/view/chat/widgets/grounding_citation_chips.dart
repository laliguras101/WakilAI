import 'package:flutter/material.dart';

import '../../../constants/app_colors.dart';
import '../../../models/statute_models.dart';

/// Interactive monospace inline citation badge strip rendered beneath AI legal
/// answers (`US-29`). Tapping a chip opens the Verbatim Statute Bottom Sheet.
class GroundingCitationChips extends StatelessWidget {
  /// Message identifier owning these citations.
  final String messageId;

  /// Ordered statutory and NKP precedent citation labels.
  final List<String> citations;

  /// Callback invoked when the user taps a citation chip.
  final ValueChanged<String>? onTapCitation;

  /// Creates a [GroundingCitationChips] widget.
  const GroundingCitationChips({
    super.key,
    required this.messageId,
    required this.citations,
    this.onTapCitation,
  });

  @override
  Widget build(BuildContext context) {
    if (citations.isEmpty) {
      return const SizedBox.shrink();
    }

    return Wrap(
      key: ValueKey<String>('grounding_citation_chips_$messageId'),
      spacing: 6,
      runSpacing: 6,
      children: [
        for (int i = 0; i < citations.length; i++)
          _CitationChip(
            chipKey: ValueKey<String>('us17_citation_${messageId}_$i'),
            label: citations[i],
            onTap: onTapCitation == null
                ? null
                : () => onTapCitation!(citations[i]),
          ),
      ],
    );
  }
}

class _CitationChip extends StatelessWidget {
  final Key chipKey;
  final String label;
  final VoidCallback? onTap;

  const _CitationChip({
    required this.chipKey,
    required this.label,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isNkp = StatuteCitationParser.isNkpCitation(label);
    return Semantics(
      button: onTap != null,
      label: isNkp
          ? 'View Supreme Court precedent $label'
          : 'View verbatim statute $label',
      child: Tooltip(
        message: 'Tap to inspect verbatim source',
        child: Material(
          color: AppColors.surfaceLow,
          borderRadius: BorderRadius.circular(9999),
          child: InkWell(
            key: chipKey,
            onTap: onTap,
            borderRadius: BorderRadius.circular(9999),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(9999),
                border: Border.all(
                  color: AppColors.outlineVariant.withValues(alpha: 0.7),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isNkp ? Icons.balance_outlined : Icons.gavel_outlined,
                    size: 12,
                    color: AppColors.textPrimary,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      label,
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w600,
                        color: AppColors.textOnVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
