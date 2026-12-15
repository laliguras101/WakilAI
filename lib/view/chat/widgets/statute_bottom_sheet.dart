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
