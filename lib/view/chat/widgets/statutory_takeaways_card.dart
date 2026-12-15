import 'package:flutter/material.dart';

import '../../../constants/app_colors.dart';
import '../../../models/grounding_citation.dart';
import '../../../models/statutory_takeaway.dart';
import 'grounding_citation_chip.dart';

final RegExp _inlineMarkdownRegex = RegExp(
  r'\*\*(.+?)\*\*|(?<!\*)\*([^\s*](?:[^*\n]*?[^\s*])?)\*(?!\*)',
  dotAll: true,
);

final RegExp _trailingUnclosedBoldRegex = RegExp(
  r'(?:^|(?<=[\s(\["'
  "'"
  r'‘“]))\*\*([^\s*].*)$',
  dotAll: true,
);

/// Builds a [Text.rich] widget supporting inline `**bold**` and `*italic*`
/// spans without raw markdown markers while keeping `find.text` and
/// `find.textContaining` matches intact in Flutter widget tests.
Widget buildFormattedLegalText(
  String text, {
  TextStyle? style,
  int? maxLines,
  TextOverflow? overflow,
  TextAlign textAlign = TextAlign.start,
}) {
  final baseStyle =
      style ??
      const TextStyle(fontSize: 14, height: 1.5, color: AppColors.textPrimary);
  final spans = _parseInlineLegalSpans(text, baseStyle);

  if (spans.length == 1 && spans.first.style == null) {
    return Text.rich(
      TextSpan(text: spans.first.text, style: baseStyle),
      maxLines: maxLines,
      overflow: overflow,
      textAlign: textAlign,
    );
  }

  return Text.rich(
    TextSpan(style: baseStyle, children: spans),
    maxLines: maxLines,
    overflow: overflow,
    textAlign: textAlign,
  );
}

List<TextSpan> _parseInlineLegalSpans(String text, TextStyle baseStyle) {
  if (text.isEmpty || !text.contains('*')) {
    return <TextSpan>[TextSpan(text: text)];
  }

  final boldColor =
      (baseStyle.color == AppColors.textOnVariant ||
          baseStyle.color == AppColors.textSecondary)
      ? AppColors.textPrimary
      : baseStyle.color;
  final boldStyle = baseStyle.copyWith(
    fontWeight: FontWeight.w700,
    color: boldColor,
  );

  final spans = <TextSpan>[];
  var cursor = 0;

  for (final match in _inlineMarkdownRegex.allMatches(text)) {
    if (match.start > cursor) {
      spans.add(TextSpan(text: text.substring(cursor, match.start)));
    }
    final boldText = match.group(1);
    final italicText = match.group(2);
    if (boldText != null) {
      spans.add(TextSpan(text: boldText, style: boldStyle));
    } else if (italicText != null) {
      spans.add(
        TextSpan(
          text: italicText,
          style: baseStyle.copyWith(fontStyle: FontStyle.italic),
        ),
      );
    }
    cursor = match.end;
  }

  if (cursor < text.length) {
    final remainder = text.substring(cursor);
    final unclosedBold = _trailingUnclosedBoldRegex.firstMatch(remainder);
    if (unclosedBold != null) {
      if (unclosedBold.start > 0) {
        spans.add(TextSpan(text: remainder.substring(0, unclosedBold.start)));
      }
      spans.add(TextSpan(text: unclosedBold.group(1), style: boldStyle));
    } else {
      spans.add(TextSpan(text: remainder));
    }
  }

  if (spans.isEmpty) {
    return <TextSpan>[TextSpan(text: text)];
  }
  return spans;
}

/// Figma `29:238` Swiss / Gemini Light Monochrome numbered statutory takeaways
/// section rendered inside active assistant response turns (`US-25`).
class StatutoryTakeawaysSection extends StatelessWidget {
  /// Message identifier used to construct deterministic widget keys.
  final String messageId;

  /// Ordered statutory takeaways to render as numbered monochrome sub-cards.
  final List<StatutoryTakeaway> takeaways;

  /// Whether localized Nepali headings should be displayed.
  final bool isNepali;

  /// Legacy tapped citation label handler (`US-32`); renders chips inert
  /// when both this and [onCitationChipTap] are null.
  final ValueChanged<String>? onCitationTap;

  /// Optional callback invoked when a takeaway's grounding citation chip is tapped (`US-29`).
  final ValueChanged<GroundingCitationChip>? onCitationChipTap;

  /// Normalized citation keys marked verified locally for visual check state.
  final Set<String> verifiedCitationKeys;

  /// Optional rich grounding chip metadata from the parent message for excerpt hydration.
  final List<GroundingCitationChip> groundingChips;

  /// Creates a [StatutoryTakeawaysSection].
  const StatutoryTakeawaysSection({
    super.key,
    required this.messageId,
    required this.takeaways,
    this.isNepali = false,
    this.onCitationTap,
    this.onCitationChipTap,
    this.verifiedCitationKeys = const <String>{},
    this.groundingChips = const <GroundingCitationChip>[],
  });

  @override
  Widget build(BuildContext context) {
    if (takeaways.isEmpty) {
      return const SizedBox.shrink();
    }

    final countLabel = StatutoryTakeaway.formatCode(takeaways.length);
    final sectionTitle = isNepali
        ? 'मुख्य कानुनी बुँदाहरू'
        : 'KEY STATUTORY TAKEAWAYS';

    return Column(
      key: ValueKey<String>('statutory_takeaways_section_$messageId'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            const Icon(
              Icons.format_list_numbered_rounded,
              size: 14,
              color: AppColors.textMuted,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                sectionTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11,
                  height: 14 / 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                  color: AppColors.textMuted,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              key: ValueKey<String>('statutory_takeaways_count_$messageId'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.surfaceContainer,
                borderRadius: BorderRadius.circular(9999),
                border: Border.all(color: AppColors.surfaceHighest),
              ),
              child: Text(
                countLabel,
                style: const TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                  color: AppColors.textPrimary,
                  fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < takeaways.length; i++) ...[
          _StatutoryTakeawayCard(
            messageId: messageId,
            takeaway: takeaways[i],
            isNepali: isNepali,
            onCitationTap: onCitationTap,
            onCitationChipTap: onCitationChipTap,
            verifiedCitationKeys: verifiedCitationKeys,
            groundingChips: groundingChips,
          ),
          if (i < takeaways.length - 1) const SizedBox(height: 8),
        ],
      ],
    );
  }
}

class _StatutoryTakeawayCard extends StatelessWidget {
  final String messageId;
  final StatutoryTakeaway takeaway;
  final bool isNepali;
  final ValueChanged<String>? onCitationTap;
  final ValueChanged<GroundingCitationChip>? onCitationChipTap;
  final Set<String> verifiedCitationKeys;
  final List<GroundingCitationChip> groundingChips;

  const _StatutoryTakeawayCard({
    required this.messageId,
    required this.takeaway,
    this.isNepali = false,
    this.onCitationTap,
    this.onCitationChipTap,
    this.verifiedCitationKeys = const <String>{},
    this.groundingChips = const <GroundingCitationChip>[],
  });

  GroundingCitationChip _resolveCitationChip(String rawCitation) {
    final normalizedKey = GroundingCitationExtractor.normalizeKey(rawCitation);
    GroundingCitationChip? matched;
    for (final candidate in groundingChips) {
      if (GroundingCitationExtractor.normalizeKey(candidate.label) ==
          normalizedKey) {
        matched = candidate;
        break;
      }
    }
    final classified = GroundingCitationExtractor.classifyLabel(rawCitation);
    final baseChip = matched != null
        ? matched.copyWith(
            label: rawCitation,
            actName: (matched.actName != null && matched.actName!.isNotEmpty)
                ? matched.actName
                : classified.actName,
            sectionNum: (matched.sectionNum != null &&
                    matched.sectionNum!.isNotEmpty)
                ? matched.sectionNum
                : classified.sectionNum,
            decisionNumber: (matched.decisionNumber != null &&
                    matched.decisionNumber!.isNotEmpty)
                ? matched.decisionNumber
                : classified.decisionNumber,
          )
        : classified;
    final isVerified = baseChip.verified ||
        verifiedCitationKeys.contains(
          GroundingCitationExtractor.normalizeKey(baseChip.label),
        );
    return isVerified && !baseChip.verified
        ? baseChip.copyWith(verified: true)
        : baseChip;
  }

  @override
  Widget build(BuildContext context) {
    final badgeCode = takeaway.code.isNotEmpty
        ? takeaway.code
        : StatutoryTakeaway.formatCode(takeaway.index);
    final titleText = takeaway.title.trim();
    final highlightTag = takeaway.highlightTag?.trim();
    final citation = takeaway.citation?.trim();
    final hasTitle = titleText.isNotEmpty;
    final hasHighlight = highlightTag != null && highlightTag.isNotEmpty;
    final hasSummary = takeaway.summary.trim().isNotEmpty;
    final hasCitation = citation != null && citation.isNotEmpty;

    return Container(
      key: ValueKey<String>(
        'statutory_takeaway_card_${messageId}_${takeaway.index}',
      ),
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.surfaceHighest, width: 1),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            key: ValueKey<String>(
              'statutory_takeaway_code_${messageId}_${takeaway.code}',
            ),
            constraints: const BoxConstraints(minWidth: 32, minHeight: 24),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.primaryBlack,
              borderRadius: BorderRadius.circular(9999),
            ),
            alignment: Alignment.center,
            child: Text(
              badgeCode,
              style: const TextStyle(
                fontSize: 11,
                height: 1.1,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
                color: AppColors.surfacePure,
                fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasTitle || hasHighlight)
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (hasTitle)
                        buildFormattedLegalText(
                          titleText,
                          style: const TextStyle(
                            fontSize: 13.5,
                            height: 1.35,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      if (hasHighlight)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceContainer,
                            borderRadius: BorderRadius.circular(9999),
                            border: Border.all(color: AppColors.surfaceHighest),
                          ),
                          child: Text(
                            highlightTag,
                            style: const TextStyle(
                              fontSize: 10.5,
                              height: 1.2,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textOnVariant,
                            ),
                          ),
                        ),
                    ],
                  ),
                if (hasSummary) ...[
                  if (hasTitle || hasHighlight) const SizedBox(height: 5),
                  buildFormattedLegalText(
                    takeaway.summary.trim(),
                    style: const TextStyle(
                      fontSize: 13.5,
                      height: 1.48,
                      fontWeight: FontWeight.w400,
                      color: AppColors.textOnVariant,
                    ),
                  ),
                ],
                if (hasCitation) ...[
                  const SizedBox(height: 8),
                  Builder(
                    builder: (_) {
                      final citationChip = _resolveCitationChip(citation);
                      return GroundingCitationChipWidget(
                        key: ValueKey<String>(
                          'statutory_takeaway_citation_${messageId}_${takeaway.index}',
                        ),
                        chip: citationChip,
                        compact: true,
                        isNepali: isNepali,
                        isVerified: citationChip.verified,
                        onTap: (onCitationChipTap == null &&
                                onCitationTap == null)
                            ? null
                            : () {
                                if (onCitationChipTap != null) {
                                  onCitationChipTap!(citationChip);
                                } else {
                                  onCitationTap!(citationChip.label);
                                }
                              },
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Figma `29:296` Secondary Statutory Context Summary callout card rendered
/// beneath numbered takeaways when an assistant response ends with a
/// statutory disclaimer or note (`US-25`).
class StatutoryDisclaimerCallout extends StatelessWidget {
  /// Message identifier used to construct a deterministic widget key.
  final String messageId;

  /// Extracted disclaimer or secondary statutory context note.
  final String note;

  /// Whether localized Nepali heading text should be displayed.
  final bool isNepali;

  /// Creates a [StatutoryDisclaimerCallout].
  const StatutoryDisclaimerCallout({
    super.key,
    required this.messageId,
    required this.note,
    this.isNepali = false,
  });

  @override
  Widget build(BuildContext context) {
    final cleanNote = note.trim();
    if (cleanNote.isEmpty) {
      return const SizedBox.shrink();
    }

    return Container(
      key: ValueKey<String>('statutory_disclaimer_card_$messageId'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfacePure,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.surfaceHighest),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              Icons.info_outline,
              size: 15,
              color: AppColors.textMuted,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isNepali
                      ? 'द्वितीयक कानुनी सन्दर्भ'
                      : 'SECONDARY STATUTORY CONTEXT',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10,
                    height: 1.25,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 3),
                buildFormattedLegalText(
                  cleanNote,
                  style: const TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    fontWeight: FontWeight.w400,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
