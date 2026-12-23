import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../constants/app_colors.dart';
import '../../../services/interaction_feedback.dart';
import '../../widgets/bouncy_press.dart';

/// Clean, airy Gemini-style editorial Markdown renderer for legal answers and
/// Canvas previews. Zero extra packages, Devanagari-safe line heights,
/// tappable inline `[Citation]` pills, code blocks, quotes, tables, headings,
/// bullets, and numbered lists.
class LegalMarkdownView extends StatelessWidget {
  final String markdown;
  final TextStyle? baseStyle;
  final ValueChanged<String>? onCitationTap;
  final void Function(String title, String content)? onOpenInCanvas;
  final bool selectable;

  const LegalMarkdownView({
    super.key,
    required this.markdown,
    this.baseStyle,
    this.onCitationTap,
    this.onOpenInCanvas,
    this.selectable = false,
  });

  @override
  Widget build(BuildContext context) {
    final blocks = _parseBlocks(markdown);
    final style =
        baseStyle ??
        const TextStyle(
          fontSize: 15.2,
          height: 1.62,
          color: AppColors.textPrimary,
          letterSpacing: -0.05,
        );
    if (blocks.isEmpty) return const SizedBox.shrink();

    final children = <Widget>[];
    for (int i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      if (i > 0) {
        children.add(
          SizedBox(
            height: switch (block.kind) {
              _BlockKind.heading1 => 18,
              _BlockKind.heading2 => 16,
              _BlockKind.heading3 => 13,
              _BlockKind.divider => 12,
              _BlockKind.bullet || _BlockKind.ordered => 6,
              _ => 10,
            },
          ),
        );
      }
      children.add(_buildBlock(context, block, style));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  Widget _buildBlock(BuildContext context, _MdBlock block, TextStyle base) {
    switch (block.kind) {
      case _BlockKind.heading1:
        return _rich(
          block.text,
          base.copyWith(
            fontSize: (base.fontSize ?? 15) + 5.5,
            height: 1.28,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.4,
            color: AppColors.textPrimary,
          ),
        );
      case _BlockKind.heading2:
        return _rich(
          block.text,
          base.copyWith(
            fontSize: (base.fontSize ?? 15) + 2.2,
            height: 1.34,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.25,
            color: AppColors.textPrimary,
          ),
        );
      case _BlockKind.heading3:
        return _rich(
          block.text,
          base.copyWith(
            fontSize: (base.fontSize ?? 15) + 0.6,
            height: 1.38,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        );
      case _BlockKind.divider:
        return const Divider(color: AppColors.hairline, height: 1, thickness: 0.9);
      case _BlockKind.blockquote:
        return Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: AppColors.surfaceLow.withValues(alpha: 0.72),
            borderRadius: const BorderRadius.horizontal(
              right: Radius.circular(12),
            ),
            border: const Border(
              left: BorderSide(color: Color(0xFF94A3B8), width: 3),
            ),
          ),
          child: _rich(
            block.text,
            base.copyWith(
              fontSize: (base.fontSize ?? 15) - 0.6,
              height: 1.56,
              fontStyle: FontStyle.italic,
              color: AppColors.textOnVariant,
            ),
          ),
        );
      case _BlockKind.code:
        return _CodeOrDraftBlock(
          language: block.meta,
          content: block.text,
          onOpenInCanvas: onOpenInCanvas,
        );
      case _BlockKind.table:
        return _MarkdownTableView(rows: block.tableRows, baseStyle: base);
      case _BlockKind.bullet:
        final leftIndent = (block.level.clamp(0, 3)) * 16.0;
        return Padding(
          padding: EdgeInsets.only(left: leftIndent + 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(
                  top: (base.fontSize ?? 15) * 0.56,
                  right: 10,
                ),
                child: Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: block.level > 0
                        ? AppColors.textMuted
                        : AppColors.textSecondary,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              Expanded(child: _rich(block.text, base)),
            ],
          ),
        );
      case _BlockKind.ordered:
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 28,
              child: Text(
                block.meta,
                style: base.copyWith(
                  fontWeight: FontWeight.w600,
                  color: AppColors.textSecondary,
                  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
            ),
            Expanded(child: _rich(block.text, base)),
          ],
        );
      case _BlockKind.paragraph:
        return _rich(block.text, base);
    }
  }

  Widget _rich(String text, TextStyle style) {
    final span = _buildInlineSpan(
      text,
      style,
      onCitationTap: onCitationTap,
    );
    if (selectable) {
      return SelectableText.rich(span);
    }
    return Text.rich(span);
  }
}

/// Inline Gemini Canvas Document Card shown right inside a chat turn.
class CanvasDocumentCard extends StatelessWidget {
  final String title;
  final String docType;
  final int wordCount;
  final bool isStreaming;
  final VoidCallback onOpen;

  const CanvasDocumentCard({
    super.key,
    required this.title,
    required this.docType,
    required this.wordCount,
    this.isStreaming = false,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final labelType = docType.isEmpty
        ? 'Document'
        : docType[0].toUpperCase() + docType.substring(1).toLowerCase();
    final meta = isStreaming
        ? '$labelType · Drafting…'
        : (wordCount > 0 ? '$labelType · $wordCount words' : labelType);
    return BouncyPress(
      pressedScale: 0.98,
      child: Material(
        color: AppColors.surfacePure,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          key: const Key('canvas_inline_card'),
          borderRadius: BorderRadius.circular(18),
          onTap: isStreaming
              ? null
              : () {
                  InteractionFeedback.tap();
                  onOpen();
                },
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppColors.hairline, width: 1.0),
              color: const Color(0xFFF8F9FB),
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: AppColors.surfacePure,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.hairline),
                  ),
                  child: isStreaming
                      ? const Padding(
                          padding: EdgeInsets.all(11),
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.textPrimary,
                          ),
                        )
                      : const Icon(
                          Icons.description_outlined,
                          size: 20,
                          color: AppColors.textPrimary,
                        ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: isStreaming
                        ? AppColors.surfaceHighest
                        : AppColors.ink,
                    borderRadius: BorderRadius.circular(9999),
                  ),
                  child: Text(
                    isStreaming ? 'Wait' : 'Open',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: isStreaming
                          ? AppColors.textMuted
                          : AppColors.surfacePure,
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

class _CodeOrDraftBlock extends StatelessWidget {
  final String language;
  final String content;
  final void Function(String title, String content)? onOpenInCanvas;

  const _CodeOrDraftBlock({
    required this.language,
    required this.content,
    this.onOpenInCanvas,
  });

  @override
  Widget build(BuildContext context) {
    final label = language.trim().isEmpty ? 'text' : language.trim();
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xFFF4F6F9),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
            color: const Color(0xFFECEFF4),
            child: Row(
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
                const Spacer(),
                if (onOpenInCanvas != null && content.length > 180)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 26),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () =>
                        onOpenInCanvas!('Draft Document', content),
                    icon: const Icon(
                      Icons.open_in_new_rounded,
                      size: 13,
                      color: AppColors.textPrimary,
                    ),
                    label: const Text(
                      'Canvas',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                IconButton(
                  tooltip: 'Copy',
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.all(4),
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  icon: const Icon(
                    Icons.copy_rounded,
                    size: 14,
                    color: AppColors.textSecondary,
                  ),
                  onPressed: () {
                    InteractionFeedback.tap();
                    Clipboard.setData(ClipboardData(text: content));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Copied'),
                        duration: Duration(seconds: 1),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(12),
            child: SelectableText(
              content,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12.8,
                height: 1.5,
                color: AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MarkdownTableView extends StatelessWidget {
  final List<List<String>> rows;
  final TextStyle baseStyle;

  const _MarkdownTableView({required this.rows, required this.baseStyle});

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final cols = rows.first.length;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowColor: WidgetStateProperty.all(const Color(0xFFF3F4F7)),
          dataRowMinHeight: 38,
          dataRowMaxHeight: 72,
          horizontalMargin: 12,
          columnSpacing: 18,
          dividerThickness: 0.7,
          columns: [
            for (int c = 0; c < cols; c++)
              DataColumn(
                label: Text(
                  rows.first[c],
                  style: baseStyle.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
          ],
          rows: [
            for (int r = 1; r < rows.length; r++)
              DataRow(
                cells: [
                  for (int c = 0; c < cols; c++)
                    DataCell(
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 220),
                        child: Text(
                          c < rows[r].length ? rows[r][c] : '',
                          style: baseStyle.copyWith(fontSize: 13, height: 1.35),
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
}

enum _BlockKind {
  heading1,
  heading2,
  heading3,
  paragraph,
  bullet,
  ordered,
  blockquote,
  code,
  table,
  divider,
}

class _MdBlock {
  final _BlockKind kind;
  final String text;
  final String meta;
  final int level;
  final List<List<String>> tableRows;

  const _MdBlock({
    required this.kind,
    this.text = '',
    this.meta = '',
    this.level = 0,
    this.tableRows = const <List<String>>[],
  });
}

List<_MdBlock> _parseBlocks(String raw) {
  final lines = raw.replaceAll('\r\n', '\n').split('\n');
  final blocks = <_MdBlock>[];
  final paraBuf = <String>[];
  var i = 0;

  void flushPara() {
    if (paraBuf.isEmpty) return;
    final joined = paraBuf.join(' ').trim();
    if (joined.isNotEmpty) {
      blocks.add(_MdBlock(kind: _BlockKind.paragraph, text: joined));
    }
    paraBuf.clear();
  }

  while (i < lines.length) {
    final line = lines[i];
    final trimmed = line.trim();

    if (trimmed.isEmpty) {
      flushPara();
      i++;
      continue;
    }

    // Fenced code block
    if (trimmed.startsWith('```')) {
      flushPara();
      final lang = trimmed.substring(3).trim();
      i++;
      final codeBuf = <String>[];
      while (i < lines.length && !lines[i].trim().startsWith('```')) {
        codeBuf.add(lines[i]);
        i++;
      }
      if (i < lines.length) i++;
      blocks.add(
        _MdBlock(kind: _BlockKind.code, meta: lang, text: codeBuf.join('\n')),
      );
      continue;
    }

    // Markdown table
    if (trimmed.contains('|') &&
        i + 1 < lines.length &&
        RegExp(r'^\|?[\s:\-|]+\|?$').hasMatch(lines[i + 1].trim()) &&
        lines[i + 1].contains('-')) {
      flushPara();
      final tableRows = <List<String>>[];
      List<String> splitRow(String r) {
        var clean = r.trim();
        if (clean.startsWith('|')) clean = clean.substring(1);
        if (clean.endsWith('|')) clean = clean.substring(0, clean.length - 1);
        return clean.split('|').map((c) => c.trim()).toList();
      }

      tableRows.add(splitRow(trimmed));
      i += 2;
      while (i < lines.length && lines[i].trim().contains('|')) {
        tableRows.add(splitRow(lines[i].trim()));
        i++;
      }
      blocks.add(_MdBlock(kind: _BlockKind.table, tableRows: tableRows));
      continue;
    }

    // Divider
    if (RegExp(r'^(-{3,}|\*{3,}|_{3,})$').hasMatch(trimmed)) {
      flushPara();
      blocks.add(const _MdBlock(kind: _BlockKind.divider));
      i++;
      continue;
    }

    // Headings
    final hMatch = RegExp(r'^(#{1,6})\s+(.+)$').firstMatch(trimmed);
    if (hMatch != null) {
      flushPara();
      final lvl = hMatch.group(1)!.length;
      blocks.add(
        _MdBlock(
          kind: lvl == 1
              ? _BlockKind.heading1
              : (lvl == 2 ? _BlockKind.heading2 : _BlockKind.heading3),
          text: hMatch.group(2)!.trim(),
        ),
      );
      i++;
      continue;
    }

    // Blockquote
    if (trimmed.startsWith('>')) {
      flushPara();
      final qBuf = <String>[];
      while (i < lines.length && lines[i].trim().startsWith('>')) {
        qBuf.add(lines[i].trim().replaceFirst(RegExp(r'^>\s?'), ''));
        i++;
      }
      blocks.add(_MdBlock(kind: _BlockKind.blockquote, text: qBuf.join('\n')));
      continue;
    }

    // Bullet item
    final bMatch = RegExp(r'^(\s*)([-*•])\s+(.+)$').firstMatch(line);
    if (bMatch != null) {
      flushPara();
      final indent = (bMatch.group(1) ?? '').length;
      blocks.add(
        _MdBlock(
          kind: _BlockKind.bullet,
          level: indent ~/ 2,
          text: bMatch.group(3)!.trim(),
        ),
      );
      i++;
      continue;
    }

    // Ordered item
    final oMatch = RegExp(r'^\s*(\d{1,2}[.)])\s+(.+)$').firstMatch(line);
    if (oMatch != null) {
      flushPara();
      blocks.add(
        _MdBlock(
          kind: _BlockKind.ordered,
          meta: oMatch.group(1)!,
          text: oMatch.group(2)!.trim(),
        ),
      );
      i++;
      continue;
    }

    paraBuf.add(trimmed);
    i++;
  }
  flushPara();
  return blocks;
}

final RegExp _inlineRe = RegExp(
  r'\*\*(.+?)\*\*'
  r'|`([^`\n]+)`'
  r'|\[Web:\s*([^\]]+)\]\((https?://[^)\s]+)\)'
  r'|\[([^\[\]]+)\](?!\()'
  r'|(?<!\*)\*([^\s*](?:[^*\n]*?[^\s*])?)\*(?!\*)',
  dotAll: true,
);

TextSpan _buildInlineSpan(
  String text,
  TextStyle baseStyle, {
  ValueChanged<String>? onCitationTap,
}) {
  if (text.isEmpty) return TextSpan(text: text, style: baseStyle);
  final spans = <InlineSpan>[];
  var cursor = 0;

  for (final m in _inlineRe.allMatches(text)) {
    if (m.start > cursor) {
      spans.add(TextSpan(text: text.substring(cursor, m.start)));
    }
    final bold = m.group(1);
    final code = m.group(2);
    final webTitle = m.group(3);
    final citation = m.group(5);
    final italic = m.group(6);

    if (bold != null) {
      spans.add(
        TextSpan(
          text: bold,
          style: baseStyle.copyWith(fontWeight: FontWeight.w700),
        ),
      );
    } else if (code != null) {
      final trimmedCode = code.trim();
      final wrappedCit = RegExp(r'^\[([^\[\]]+)\]$').firstMatch(trimmedCode);
      final innerCit = wrappedCit?.group(1)?.trim();
      final looksLikeCitation =
          innerCit != null &&
          !RegExp(r'^(PLACEHOLDER|unclear)$', caseSensitive: false)
              .hasMatch(innerCit) &&
          (innerCit.contains(',') ||
              innerCit.contains('Sec') ||
              innerCit.contains('Art') ||
              innerCit.contains('ऐन') ||
              innerCit.contains('संहिता') ||
              innerCit.contains('संविधान'));
      if (looksLikeCitation) {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: GestureDetector(
              onTap: onCitationTap == null
                  ? null
                  : () => onCitationTap(innerCit),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceLow,
                    borderRadius: BorderRadius.circular(9999),
                    border: Border.all(color: AppColors.hairline, width: 0.7),
                  ),
                  child: Text(
                    innerCit,
                    style: const TextStyle(
                      fontSize: 11,
                      height: 1.2,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      } else {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.surfaceLow,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                code,
                style: baseStyle.copyWith(
                  fontFamily: 'monospace',
                  fontSize: (baseStyle.fontSize ?? 15) - 1.5,
                  height: 1.25,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ),
        );
      }
    } else if (webTitle != null) {
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
              decoration: BoxDecoration(
                color: const Color(0xFFEEF2FF),
                borderRadius: BorderRadius.circular(9999),
              ),
              child: Text(
                webTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                  color: Color(0xFF334155),
                ),
              ),
            ),
          ),
        ),
      );
    } else if (citation != null &&
        !RegExp(r'^(PLACEHOLDER|unclear)$', caseSensitive: false)
            .hasMatch(citation.trim()) &&
        (citation.contains(',') ||
            citation.contains('Sec') ||
            citation.contains('Art') ||
            citation.contains('ऐन') ||
            citation.contains('संहिता') ||
            citation.contains('संविधान'))) {
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: GestureDetector(
            onTap: onCitationTap == null ? null : () => onCitationTap(citation),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 7,
                  vertical: 1.5,
                ),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLow,
                  borderRadius: BorderRadius.circular(9999),
                  border: Border.all(color: AppColors.hairline, width: 0.7),
                ),
                child: Text(
                  citation,
                  style: const TextStyle(
                    fontSize: 11,
                    height: 1.2,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    } else if (italic != null) {
      spans.add(
        TextSpan(
          text: italic,
          style: baseStyle.copyWith(fontStyle: FontStyle.italic),
        ),
      );
    } else {
      spans.add(TextSpan(text: m.group(0)));
    }
    cursor = m.end;
  }

  if (cursor < text.length) {
    spans.add(TextSpan(text: text.substring(cursor)));
  }
  return TextSpan(style: baseStyle, children: spans);
}
