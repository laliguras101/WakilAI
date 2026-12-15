import 'package:flutter/material.dart';

import '../../../constants/app_colors.dart';
import '../../../models/grounding_citation.dart';

/// Figma `29:267` Swiss / Gemini Light Monochrome capsule badge for an inline
/// legal grounding citation (`US-29`).
///
/// Renders [chip.label] verbatim in a high-contrast monospace capsule with a
/// legal source-type icon, optional verified badge, and trailing `north_east`
/// (`29:274`) arrow, supporting accessible tap inspection and localized
/// `EN / ने` tooltips.
class GroundingCitationChipWidget extends StatelessWidget {
  /// Domain metadata for the grounded statute, NKP precedent, regulation, or web source.
  final GroundingCitationChip chip;

  /// Callback invoked when the user taps the chip to inspect provenance.
  final VoidCallback? onTap;

  /// Overrides or augments [chip.verified] with workspace verification state.
  final bool isVerified;

  /// Whether this chip is currently selected / active in the inspector sheet.
  final bool isSelected;

  /// Whether localized Nepali accessibility tooltips should be displayed.
  final bool isNepali;

  /// Uses tighter padding and `11.5px` monospace text for takeaway sub-cards.
  final bool compact;

  /// Monospace font family fallback chain for cross-platform rendering.
  static const List<String> monospaceFontFallback = <String>[
    'RobotoMono',
    'Consolas',
    'Courier New',
  ];

  /// Creates a [GroundingCitationChipWidget].
  const GroundingCitationChipWidget({
    super.key,
    required this.chip,
    this.onTap,
    this.isVerified = false,
    this.isSelected = false,
    this.isNepali = false,
    this.compact = false,
  });

  /// Returns the Figma `29:267` background surface token for [sourceType].
  static Color backgroundColorFor(GroundingSourceType sourceType) {
    switch (sourceType) {
      case GroundingSourceType.statute:
        return AppColors.surfaceHigh;
      case GroundingSourceType.nkpPrecedent:
      case GroundingSourceType.regulation:
      case GroundingSourceType.web:
        return AppColors.surfaceContainer;
    }
  }

  /// Returns the leading legal provenance icon for [sourceType].
  static IconData iconFor(GroundingSourceType sourceType) {
    switch (sourceType) {
      case GroundingSourceType.statute:
        return Icons.gavel_outlined;
      case GroundingSourceType.nkpPrecedent:
        return Icons.account_balance_outlined;
      case GroundingSourceType.regulation:
        return Icons.description_outlined;
      case GroundingSourceType.web:
        return Icons.public_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final effectiveVerified = isVerified || chip.verified;
    final hasAccentBorder = effectiveVerified || isSelected;
    final displayText = chip.label.trim().isNotEmpty
        ? chip.label
        : chip.displayBadge;
    final tooltipMessage = isNepali
        ? 'कानुनी स्रोत प्रमाणित गर्न थिच्नुहोस्'
        : 'Tap to verify legal source';
    final backgroundColor = backgroundColorFor(chip.sourceType);
    final leadingIcon = iconFor(chip.sourceType);
    final iconSize = compact ? 12.0 : 13.0;
    final fontSize = compact ? 11.5 : 12.0;
    final horizontalPadding = compact ? 9.0 : 10.0;
    final verticalPadding = compact ? 4.5 : 5.5;
    final boxDecoration = BoxDecoration(
      color: backgroundColor,
      borderRadius: BorderRadius.circular(9999),
      border: Border.all(
        color: hasAccentBorder
            ? AppColors.primaryBlack
            : AppColors.outlineVariant.withValues(alpha: 0.7),
        width: hasAccentBorder ? 1.2 : 1.0,
      ),
    );

    return Tooltip(
      message: tooltipMessage,
      child: Semantics(
        button: true,
        enabled: onTap != null,
        selected: isSelected,
        label: '$displayText — $tooltipMessage',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(9999),
            onTap: onTap,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: horizontalPadding,
                vertical: verticalPadding,
              ),
              decoration: boxDecoration,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    leadingIcon,
                    size: iconSize,
                    color: AppColors.textPrimary,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      displayText,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontFamilyFallback: monospaceFontFallback,
                        fontSize: fontSize,
                        height: 1.25,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.1,
                        color: hasAccentBorder
                            ? AppColors.primaryBlack
                            : AppColors.textPrimary,
                      ),
                    ),
                  ),
                  if (effectiveVerified) ...[
                    const SizedBox(width: 4),
                    Icon(
                      Icons.verified_rounded,
                      size: compact ? 11.5 : 12.5,
                      color: AppColors.primaryBlack,
                    ),
                  ],
                  const SizedBox(width: 4),
                  Icon(
                    Icons.north_east,
                    size: 11,
                    color: hasAccentBorder
                        ? AppColors.primaryBlack
                        : AppColors.textSecondary,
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
