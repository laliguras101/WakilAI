import 'dart:convert';

import 'package:flutter/foundation.dart';

/// A single respondable clarifying question presented beneath an assistant turn
/// (Gemini / `ask_question` style, always paired with a custom "Other" input).
@immutable
class ClarifyingQuestion {
  /// Short question prompt shown to the user.
  final String question;

  /// Predefined selectable answers (may be empty for open-ended questions).
  final List<String> options;

  /// Whether multiple options can be selected simultaneously.
  final bool allowMultiple;

  /// Placeholder text hint for the built-in "Other" typing field.
  final String? otherHint;

  const ClarifyingQuestion({
    required this.question,
    this.options = const <String>[],
    this.allowMultiple = false,
    this.otherHint,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ClarifyingQuestion &&
        other.question == question &&
        listEquals(other.options, options) &&
        other.allowMultiple == allowMultiple &&
        other.otherHint == otherHint;
  }

  @override
  int get hashCode => Object.hash(
    question,
    Object.hashAll(options),
    allowMultiple,
    otherHint,
  );
}

/// Output of extracting `<wakil-choices>` or trailing clarifying questions from
/// an assistant chat message.
@immutable
class ParsedClarifyingChoices {
  /// Response prose with the interactive choice block/questions removed.
  final String cleanedText;

  /// Ordered clarifying questions to render interactively.
  final List<ClarifyingQuestion> questions;

  /// True while streaming an unclosed `<wakil-choices>` tag.
  final bool isUnclosedStreaming;

  const ParsedClarifyingChoices({
    required this.cleanedText,
    this.questions = const <ClarifyingQuestion>[],
    this.isUnclosedStreaming = false,
  });

  bool get hasChoices => questions.isNotEmpty;
}

/// Parses structured `<wakil-choices>` JSON blocks and legacy/fallback
/// clarifying questions (trailing A/B/C option groups or trailing `?` numbered
/// follow-up questions) out of assistant responses.
class ClarifyingChoicesParser {
  ClarifyingChoicesParser._();

  static final RegExp _closedTagRe = RegExp(
    r'<\s*wakil-choices\b[^>]*>([\s\S]*?)</\s*wakil-choices\s*>',
    caseSensitive: false,
  );
  static final RegExp _openTagRe = RegExp(
    r'<\s*wakil-choices\b[^>]*>[\s\S]*$',
    caseSensitive: false,
  );
  static final RegExp _orphanCloseTagRe = RegExp(
    r'</\s*wakil-choices\s*>',
    caseSensitive: false,
  );

  static final RegExp _numberedLineRe = RegExp(
    r'^\s*(?:#{1,4}\s+)?(?:\*{1,2})?(?:[-*]\s+)?(?:\(([0-9\u0966-\u096F]{1,2})\)|([0-9\u0966-\u096F]{1,2})[.)])\s+(?:\*{1,2})?(.+?)\s*$',
  );
  static final RegExp _optionLineRe = RegExp(
    r'^\s*(?:[-*•]\s+)?(?:\*{1,2})?\(?([A-Da-dक-घ])\s*[).:]\s*(?:\*{1,2})?\s*(.+?)\s*$',
  );
  static final RegExp _citationBracketRe = RegExp(r'\[[^\[\]]+\]');
  static final RegExp _disclaimerLineRe = RegExp(
    r'^\s*(?:\*{0,2})(?:this\s+is\s+(?:only\s+)?general\s+legal\s+information|'
    r'general\s+legal\s+information,\s+not\s+formal|'
    r'yo\s+samanya\s+kanuni|यो\s+सामान्य\s+कान[ुू]नी\s+जानकारी|'
    r'(?:note|disclaimer|नोट|अस्वीकरण)\s*[:：])',
    caseSensitive: false,
  );
  static final RegExp _leadInPromptRe = RegExp(
    r'^\s*(?:if\s+you\s+(?:are|want|have)|to\s+(?:give|provide|help|narrow|tailor)|'
    r'please\s+(?:share|tell|clarify|confirm)|could\s+you\s+(?:share|clarify)|'
    r'it\s+(?:is|would\s+be)\s+helpful\s+to\s+know|for\s+more\s+specific|'
    r'तपाईंलाई\s+थप\s+स्पष्ट|थप\s+जानकारीका\s+लागि|कृपया\s+(?:बताउनुहोस्|स्पष्ट))',
    caseSensitive: false,
  );
  static final RegExp _yesNoEnRe = RegExp(
    r'^\s*(?:is|are|was|were|do|does|did|have|has|had|can|could|will|would|should)\b',
    caseSensitive: false,
  );
  static final RegExp _yesNoNpRe = RegExp(
    r'^\s*के\b.*(?:छ|छन्|हो|हुन्|थियो|थिए|सक्नुहुन्छ|गर्नुभयो|भएको)\s*[?？]\s*$',
  );
  static final RegExp _openEndedWhRe = RegExp(
    r'^\s*(?:what|which|when|where|who|whom|whose|why|how\s+(?:much|many|long)|'
    r'कति|कहाँ|कहिले|किन|कसरी|कुन|के\s+कारण)',
    caseSensitive: false,
  );
  static final RegExp _devanagariRe = RegExp(r'[\u0900-\u097F]');

  /// Strips raw `<wakil-choices>` markup (for clipboard copy/share).
  static String stripRawTag(String raw) {
    return raw
        .replaceAll(_closedTagRe, '')
        .replaceAll(_openTagRe, '')
        .replaceAll(_orphanCloseTagRe, '')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  /// Extracts interactive clarifying questions from [raw].
  ///
  /// When [allowFallbackParsing] is true (default), also detects trailing
  /// numbered A/B/C option blocks and trailing standalone numbered `?`
  /// questions (only when complete / not mid-stream) so older replies and
  /// free-form models automatically render respondable choice cards.
  static ParsedClarifyingChoices parse(
    String raw, {
    bool allowFallbackParsing = true,
  }) {
    if (raw.trim().isEmpty) {
      return const ParsedClarifyingChoices(cleanedText: '');
    }

    // 1. Explicit closed `<wakil-choices>...</wakil-choices>` JSON block.
    final closed = _closedTagRe.firstMatch(raw);
    if (closed != null) {
      final jsonPayload = (closed.group(1) ?? '').trim();
      final parsedQuestions = _parseJsonPayload(jsonPayload);
      final cleaned = raw
          .replaceRange(closed.start, closed.end, '')
          .replaceAll(_orphanCloseTagRe, '')
          .replaceAll(RegExp(r'\n{3,}'), '\n\n')
          .trim();
      return ParsedClarifyingChoices(
        cleanedText: cleaned,
        questions: parsedQuestions,
      );
    }

    // 2. Unclosed `<wakil-choices>` while streaming: hide partial JSON.
    final open = _openTagRe.firstMatch(raw);
    if (open != null) {
      final cleaned = raw
          .substring(0, open.start)
          .replaceAll(_orphanCloseTagRe, '')
          .trimRight();
      return ParsedClarifyingChoices(
        cleanedText: cleaned,
        isUnclosedStreaming: true,
      );
    }

    final cleanNoOrphan = raw.replaceAll(_orphanCloseTagRe, '');
    if (!allowFallbackParsing) {
      return ParsedClarifyingChoices(cleanedText: cleanNoOrphan.trim());
    }

    // 3. Fallback: trailing numbered questions with A/B/C options OR trailing
    //    numbered clarifying questions ending with `?` (no statutory citations).
    final fallback = _parseTrailingQuestions(cleanNoOrphan);
    if (fallback != null) {
      return fallback;
    }

    return ParsedClarifyingChoices(cleanedText: cleanNoOrphan.trim());
  }

  /// Returns true when [text] looks like a clarifying question (used to keep
  /// `explicitTakeaways` from showing extracted questions as static `01`/`02`
  /// statutory cards).
  static bool isClarifyingQuestionText(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    final endsWithQ = trimmed.endsWith('?') || trimmed.endsWith('？');
    if (!endsWithQ) return false;
    return !_citationBracketRe.hasMatch(trimmed);
  }

  static List<ClarifyingQuestion> _parseJsonPayload(String payload) {
    if (payload.isEmpty) return const <ClarifyingQuestion>[];
    var normalized = payload;
    // Tolerate accidental ```json ... ``` fences inside the tag.
    normalized = normalized
        .replaceFirst(RegExp(r'^```(?:json)?\s*', caseSensitive: false), '')
        .replaceFirst(RegExp(r'\s*```$'), '')
        .trim();
    try {
      final decoded = jsonDecode(normalized);
      final List<dynamic> list;
      if (decoded is List) {
        list = decoded;
      } else if (decoded is Map && decoded['questions'] is List) {
        list = decoded['questions'] as List<dynamic>;
      } else {
        return const <ClarifyingQuestion>[];
      }
      final out = <ClarifyingQuestion>[];
      for (final entry in list) {
        if (entry is! Map) continue;
        final question = (entry['question'] ?? entry['prompt'] ?? '')
            .toString()
            .trim();
        if (question.isEmpty) continue;
        final rawOptions = entry['options'];
        final options = <String>[];
        if (rawOptions is List) {
          for (final opt in rawOptions) {
            final label = opt.toString().trim();
            if (label.isEmpty) continue;
            // Avoid duplicating our built-in "Other" option.
            final lower = label.toLowerCase();
            if (lower == 'other' ||
                lower == 'other (specify)' ||
                lower == 'अन्य') {
              continue;
            }
            if (!options.contains(label)) {
              options.add(label);
            }
          }
        }
        out.add(
          ClarifyingQuestion(
            question: question,
            options: List<String>.unmodifiable(options.take(6)),
            allowMultiple: entry['allow_multiple'] == true ||
                entry['multi_select'] == true,
            otherHint: (entry['other_hint'] ?? '').toString().trim().isEmpty
                ? null
                : entry['other_hint'].toString().trim(),
          ),
        );
        if (out.length >= 4) break;
      }
      return List<ClarifyingQuestion>.unmodifiable(out);
    } catch (_) {
      return const <ClarifyingQuestion>[];
    }
  }

  static ParsedClarifyingChoices? _parseTrailingQuestions(String text) {
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    while (lines.isNotEmpty && lines.last.trim().isEmpty) {
      lines.removeLast();
    }
    if (lines.isEmpty) return null;

    // Scan upward from the bottom collecting numbered question blocks (with
    // optional A/B/C/D options), allowing a trailing disclaimer line either
    // below or just above the trailing question block.
    final collectedBlocks = <_TrailingBlock>[];
    String? preservedTrailingDisclaimer;
    var cursor = lines.length - 1;

    // Optional disclaimer at the very end.
    if (cursor >= 0 && _disclaimerLineRe.hasMatch(lines[cursor].trim())) {
      preservedTrailingDisclaimer = lines[cursor].trim();
      cursor -= 1;
      while (cursor >= 0 && lines[cursor].trim().isEmpty) {
        cursor -= 1;
      }
    }

    // Collect 1..4 contiguous trailing blocks from bottom to top.
    while (cursor >= 0 && collectedBlocks.length < 4) {
      final optionsReversed = <String>[];
      var optCursor = cursor;
      while (optCursor >= 0) {
        final line = lines[optCursor].trim();
        if (line.isEmpty) {
          if (optionsReversed.isEmpty) {
            optCursor -= 1;
            continue;
          }
          break;
        }
        final optMatch = _optionLineRe.firstMatch(line);
        if (optMatch != null) {
          final label = _stripBold((optMatch.group(2) ?? '').trim());
          final lower = label.toLowerCase();
          if (label.isNotEmpty &&
              lower != 'other' &&
              lower != 'अन्य' &&
              !lower.startsWith('other (')) {
            optionsReversed.add(label);
          }
          optCursor -= 1;
        } else {
          break;
        }
      }

      // Skip blank line between question and its options.
      var qLineIdx = optCursor;
      while (qLineIdx >= 0 && lines[qLineIdx].trim().isEmpty) {
        qLineIdx -= 1;
      }
      if (qLineIdx < 0) break;

      final qLine = lines[qLineIdx].trim();
      final numMatch = _numberedLineRe.firstMatch(qLine);
      if (numMatch == null) {
        // Accept a plain single question ending in `?` when A/B/C options exist.
        if (optionsReversed.length >= 2 &&
            (qLine.endsWith('?') || qLine.endsWith('？')) &&
            !_citationBracketRe.hasMatch(qLine)) {
          collectedBlocks.add(
            _TrailingBlock(
              startLine: qLineIdx,
              question: _stripBold(qLine),
              options: optionsReversed.reversed.toList(),
            ),
          );
          cursor = qLineIdx - 1;
          while (cursor >= 0 && lines[cursor].trim().isEmpty) {
            cursor -= 1;
          }
          continue;
        }
        break;
      }

      final qText = _stripBold((numMatch.group(3) ?? '').trim());
      final isQuestion =
          (qText.endsWith('?') || qText.endsWith('？')) &&
          !_citationBracketRe.hasMatch(qText);
      if (!isQuestion) {
        break;
      }

      collectedBlocks.add(
        _TrailingBlock(
          startLine: qLineIdx,
          question: qText,
          options: optionsReversed.reversed.toList(),
        ),
      );
      cursor = qLineIdx - 1;
      while (cursor >= 0 && lines[cursor].trim().isEmpty) {
        cursor -= 1;
      }
    }

    if (collectedBlocks.isEmpty) return null;

    final ordered = collectedBlocks.reversed.toList();
    // Require a clear clarifying-question signal (options OR non-empty lead
    // text above) so we never hijack an entire legal Q&A that happens to be
    // numbered questions.
    var cutIndex = ordered.first.startLine;
    // Remove blank lines immediately before the question block.
    while (cutIndex > 0 && lines[cutIndex - 1].trim().isEmpty) {
      cutIndex -= 1;
    }

    // If a disclaimer sat immediately above the trailing questions, move it
    // cleanly to the end of the prose body (or keep it beneath the prose).
    String? movedDisclaimer;
    if (cutIndex > 0 && _disclaimerLineRe.hasMatch(lines[cutIndex - 1].trim())) {
      movedDisclaimer = lines[cutIndex - 1].trim();
      cutIndex -= 1;
      while (cutIndex > 0 && lines[cutIndex - 1].trim().isEmpty) {
        cutIndex -= 1;
      }
    }

    // Drop conversational lead-in line ("If you are currently facing...").
    if (cutIndex > 0 && _leadInPromptRe.hasMatch(lines[cutIndex - 1].trim())) {
      final candidate = lines[cutIndex - 1].trim();
      if (candidate.endsWith(':') || candidate.endsWith('：')) {
        cutIndex -= 1;
        while (cutIndex > 0 && lines[cutIndex - 1].trim().isEmpty) {
          cutIndex -= 1;
        }
      }
    }

    final remainingLines = lines.sublist(0, cutIndex);
    final bodyParts = <String>[
      if (remainingLines.join('\n').trim().isNotEmpty)
        remainingLines.join('\n').trim(),
      ?movedDisclaimer,
      if (preservedTrailingDisclaimer != null &&
          preservedTrailingDisclaimer != movedDisclaimer)
        preservedTrailingDisclaimer,
    ];
    final cleanedText = bodyParts.join('\n\n').trim();
    if (cleanedText.isEmpty && ordered.every((b) => b.options.length < 2)) {
      return null;
    }

    final questions = <ClarifyingQuestion>[
      for (final block in ordered)
        ClarifyingQuestion(
          question: block.question,
          options: block.options.isNotEmpty
              ? List<String>.unmodifiable(block.options)
              : _inferDefaultOptions(block.question),
        ),
    ];

    return ParsedClarifyingChoices(
      cleanedText: cleanedText,
      questions: List<ClarifyingQuestion>.unmodifiable(questions),
    );
  }

  static List<String> _inferDefaultOptions(String question) {
    final trimmed = question.trim();
    if (_openEndedWhRe.hasMatch(trimmed)) {
      return const <String>[];
    }
    final isNp = _devanagariRe.hasMatch(trimmed);
    if (_yesNoNpRe.hasMatch(trimmed) || (!isNp && _yesNoEnRe.hasMatch(trimmed))) {
      return isNp
          ? const <String>['हो / छ', 'होइन / छैन', 'थाहा छैन']
          : const <String>['Yes', 'No', 'Not sure'];
    }
    return const <String>[];
  }

  static String _stripBold(String text) {
    return text.replaceAll('**', '').replaceAll('__', '').trim();
  }
}

class _TrailingBlock {
  final int startLine;
  final String question;
  final List<String> options;

  const _TrailingBlock({
    required this.startLine,
    required this.question,
    required this.options,
  });
}
