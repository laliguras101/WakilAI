import 'package:flutter/material.dart';

import '../../../constants/app_colors.dart';
import '../../../models/statutory_takeaway.dart';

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

String _sanitizeLegalDisplayText(String raw) {
  var text = raw;
  // Remove stray empty backticks left behind when inline `[Citation]` tags
  // were wrapped in code ticks (e.g. `` `[Muluki Civil Code 2074, Sec. 386]` ``).
  text = text.replaceAll(RegExp(r'`\s*`'), '');
  text = text.replaceAll(RegExp(r'(?<!\S)`(?=[.,।;:!?)\s]|$)'), '');
  text = text.replaceAllMapped(
    RegExp(r'[ \t]+([.,।;:!?])'),
    (match) => match.group(1)!,
  );
  text = text.replaceAll(RegExp(r'[ \t]{2,}'), ' ');
  return text.trim();
}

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
  final normalizedText = _sanitizeLegalDisplayText(
    _normalizeMarkdownBulletsForDisplay(text),
  );
  final spans = _parseInlineLegalSpans(normalizedText, baseStyle);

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

Widget _buildTakeawayBodyWithBlockquotes(String raw, TextStyle baseStyle) {
  final cleaned = _sanitizeLegalDisplayText(raw);
  // Split inline or newline-prefixed blockquotes (`: > "..."` or `\n> ...`)
  // into crisp styled quote callouts instead of literal `> ` characters.
  final quoteMatch = RegExp(
    r'(?:^|\n|(?<=[:：।.]))\s*>\s*([\s\S]+?)(?=\n(?!\s*>)|\s*\([^()]{12,}\)\s*$|\s*\*[^*\n]{12,}\*\s*$|$)',
  ).firstMatch(cleaned);
  if (quoteMatch == null) {
    return buildFormattedLegalText(cleaned, style: baseStyle);
  }
  final before = cleaned.substring(0, quoteMatch.start).trim();
  final quoted = quoteMatch
      .group(1)!
      .split('\n')
      .map((l) => l.replaceFirst(RegExp(r'^\s*>\s?'), '').trim())
      .join(' ')
      .trim();
  final after = cleaned.substring(quoteMatch.end).trim();

  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (before.isNotEmpty) buildFormattedLegalText(before, style: baseStyle),
      if (quoted.isNotEmpty)
        Container(
          margin: EdgeInsets.only(
            top: before.isNotEmpty ? 7 : 2,
            bottom: after.isNotEmpty ? 7 : 2,
          ),
          padding: const EdgeInsets.fromLTRB(11, 6, 10, 6),
          decoration: const BoxDecoration(
            color: AppColors.surfaceLow,
            border: Border(
              left: BorderSide(color: AppColors.textMuted, width: 2.5),
            ),
            borderRadius: BorderRadius.only(
              topRight: Radius.circular(8),
              bottomRight: Radius.circular(8),
            ),
          ),
          child: buildFormattedLegalText(
            quoted,
            style: baseStyle.copyWith(
              fontSize: (baseStyle.fontSize ?? 14.5) - 0.5,
              fontStyle: FontStyle.italic,
              color: AppColors.textSecondary,
              height: 1.5,
            ),
          ),
        ),
      if (after.isNotEmpty) buildFormattedLegalText(after, style: baseStyle),
    ],
  );
}

String _normalizeMarkdownBulletsForDisplay(String raw) {
  if (raw.isEmpty || !raw.contains('* ')) {
    return raw;
  }
  final lines = raw.split('\n');
  final out = <String>[];
  for (final line in lines) {
    final trimmedLeft = line.trimLeft();
    if (trimmedLeft.startsWith('* ')) {
      out.add('• ${trimmedLeft.substring(2)}');
    } else {
      out.add(line);
    }
  }
  return out
      .join('\n')
      .replaceAllMapped(
        RegExp(r'([.।!?])\s+\*\s+(?=[A-Za-z0-9\u0900-\u097F"“‘(\[])'),
        (match) => '${match.group(1)}\n• ',
      )
      .replaceFirst(RegExp(r'^\*\s+'), '• ');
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

  /// Tapped citation label handler (`US-29`); renders chips inert when null.
  final ValueChanged<String>? onCitationTap;

  /// Creates a [StatutoryTakeawaysSection].
  const StatutoryTakeawaysSection({
    super.key,
    required this.messageId,
    required this.takeaways,
    this.isNepali = false,
    this.onCitationTap,
  });

  @override
  Widget build(BuildContext context) {
    if (takeaways.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      key: ValueKey<String>('statutory_takeaways_section_$messageId'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < takeaways.length; i++) ...[
          _StatutoryTakeawayCard(
            messageId: messageId,
            takeaway: takeaways[i],
            onCitationTap: onCitationTap,
          ),
        ],
      ],
    );
  }
}

class _StatutoryTakeawayCard extends StatelessWidget {
  final String messageId;
  final StatutoryTakeaway takeaway;
  final ValueChanged<String>? onCitationTap;

  const _StatutoryTakeawayCard({
    required this.messageId,
    required this.takeaway,
    this.onCitationTap,
  });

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

    var cleanTitle = titleText;
    if (cleanTitle.contains(':')) {
      final beforeColon = cleanTitle.split(':').first.trim();
      if (beforeColon.isNotEmpty &&
          (cleanTitle.contains('*') || cleanTitle.contains('•'))) {
        cleanTitle = beforeColon;
      }
    }
    var cleanSummary = takeaway.summary.trim();
    if (cleanTitle.isNotEmpty && cleanSummary.startsWith('$cleanTitle:')) {
      cleanSummary = cleanSummary.substring(cleanTitle.length + 1).trim();
    } else if (cleanTitle.isNotEmpty &&
        cleanSummary.startsWith('$cleanTitle\n')) {
      cleanSummary = cleanSummary.substring(cleanTitle.length + 1).trim();
    }

    // Gemini-style open editorial takeaway item: NO heavy card border or shadow.
    return Container(
      key: ValueKey<String>(
        'statutory_takeaway_card_${messageId}_${takeaway.index}',
      ),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 10),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.hairline, width: 0.7)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            key: ValueKey<String>(
              'statutory_takeaway_code_${messageId}_${takeaway.code}',
            ),
            constraints: const BoxConstraints(minWidth: 26, minHeight: 22),
            margin: const EdgeInsets.only(top: 1),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: AppColors.surfaceLow,
              borderRadius: BorderRadius.circular(9999),
            ),
            alignment: Alignment.center,
            child: Text(
              badgeCode,
              style: const TextStyle(
                fontSize: 10.5,
                height: 1.1,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3,
                color: AppColors.textSecondary,
                fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasTitle || hasHighlight)
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (hasTitle)
                        buildFormattedLegalText(
                          cleanTitle,
                          style: const TextStyle(
                            fontSize: 15,
                            height: 1.38,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                            letterSpacing: -0.15,
                          ),
                        ),
                      if (hasHighlight)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceLow,
                            borderRadius: BorderRadius.circular(9999),
                          ),
                          child: Text(
                            highlightTag,
                            style: const TextStyle(
                              fontSize: 10.5,
                              height: 1.2,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                if (hasSummary && cleanSummary.isNotEmpty) ...[
                  if (hasTitle || hasHighlight) const SizedBox(height: 4),
                  _buildTakeawayBodyWithBlockquotes(
                    cleanSummary,
                    const TextStyle(
                      fontSize: 14.5,
                      height: 1.56,
                      fontWeight: FontWeight.w400,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
                if (hasCitation) ...[
                  const SizedBox(height: 8),
                  _buildTakeawayCitationChips(citation),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTakeawayCitationChips(String rawCitation) {
    final parts = rawCitation
        .split(';')
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList(growable: false);
    if (parts.isEmpty) {
      return const SizedBox.shrink();
    }
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: <Color>[Colors.white, Colors.white, Color(0x00FFFFFF)],
        stops: <double>[0.0, 0.9, 1.0],
      ).createShader(bounds),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: const EdgeInsets.only(right: 16),
        child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < parts.length; i++) ...[
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onCitationTap == null ? null : () => onCitationTap!(parts[i]),
              child: Container(
                key: ValueKey<String>(
                  i == 0
                      ? 'statutory_takeaway_citation_${messageId}_${takeaway.index}'
                      : 'statutory_takeaway_citation_${messageId}_${takeaway.index}_$i',
                ),
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLow,
                  borderRadius: BorderRadius.circular(9999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.link_rounded,
                      size: 12,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      parts[i],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        height: 1.2,
                        fontWeight: FontWeight.w500,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (i < parts.length - 1) const SizedBox(width: 6),
          ],
        ],
      ),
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
        color: AppColors.surfaceLow.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              Icons.info_outline,
              size: 15,
              color: AppColors.accent,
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
