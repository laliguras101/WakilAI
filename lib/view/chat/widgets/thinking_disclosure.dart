import 'dart:async';

import 'package:flutter/material.dart';

import '../../../constants/app_colors.dart';

/// Gemini-style collapsible thinking disclosure with:
/// - A single dynamic collapsed heading derived from live thought headings,
///   latest reasoning line, or active tool step (never a static "Show thinking").
/// - Live elapsed time while streaming and total time taken once finished.
/// - Smooth token-by-token reveal inside a capped scrollable dropdown with
///   coalesced eased auto-scrolling (pauses if the user scrolls up manually).
class ThinkingDisclosure extends StatefulWidget {
  final String thinking;
  final List<String> toolSteps;
  final bool isStreaming;
  final bool isNepali;
  final bool initiallyExpanded;
  /// Optional wall-clock start timestamp so switching away from an in-flight
  /// chat and returning preserves the true elapsed thinking duration.
  final DateTime? startedAt;

  const ThinkingDisclosure({
    super.key,
    required this.thinking,
    required this.toolSteps,
    required this.isStreaming,
    required this.isNepali,
    this.initiallyExpanded = false,
    this.startedAt,
  });

  static final RegExp _boldHeadingPattern = RegExp(r'\*\*([^*\n]{3,90})\*\*');
  static final RegExp _leadingMarkerPattern = RegExp(r'^(?:#+\s*|[-*•>]\s*)+');
  static final RegExp _inlineMarkdownPattern = RegExp(r'(\*\*|__|\*|`)+');

  /// Formats elapsed seconds cleanly (`4s`, `18s`, `1m 4s`).
  static String formatDuration(int seconds, {bool isNepali = false}) {
    final safe = seconds < 0 ? 0 : seconds;
    if (safe < 60) {
      return isNepali ? '$safe से.' : '${safe}s';
    }
    final mins = safe ~/ 60;
    final rem = safe % 60;
    if (isNepali) {
      return rem == 0 ? '$mins मि.' : '$mins मि. $rem से.';
    }
    return rem == 0 ? '${mins}m' : '${mins}m ${rem}s';
  }

  /// Cleans doubled quotes in tool step labels (e.g. `""Muluki Civil Code"`).
  static String cleanStepLabel(String raw) {
    var cleaned = raw.trim();
    cleaned = cleaned.replaceAll('""', '"');
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ');
    return cleaned;
  }

  /// Extracts a concise dynamic 1-line heading from real thought text or tool
  /// steps. Never returns a generic static "Show thinking" label when any
  /// thought text or step exists.
  static String extractDynamicHeading({
    required String thinking,
    required List<String> toolSteps,
    required bool isStreaming,
    required bool isNepali,
    int? elapsedSeconds,
  }) {
    final trimmedThinking = thinking.trim();
    final headings = <String>[];
    if (trimmedThinking.isNotEmpty) {
      for (final match in _boldHeadingPattern.allMatches(trimmedThinking)) {
        final cleaned = _cleanHeadingLine(match.group(1) ?? '');
        if (cleaned.length >= 3) {
          headings.add(cleaned);
        }
      }
    }

    String? coreHeading;
    if (isStreaming) {
      if (headings.isNotEmpty) {
        coreHeading = headings.last;
      } else if (trimmedThinking.isNotEmpty) {
        final lines = trimmedThinking
            .split('\n')
            .map(_cleanHeadingLine)
            .where((line) => line.length >= 3)
            .toList();
        if (lines.isNotEmpty) {
          coreHeading = _clampAtWordBoundary(lines.last, 56);
        }
      }
      coreHeading ??= toolSteps.isNotEmpty
          ? _clampAtWordBoundary(cleanStepLabel(toolSteps.last), 56)
          : (isNepali ? 'सोच्दै...' : 'Thinking...');
      return coreHeading;
    }

    // Completed state: prefer the most informative bold heading, else first
    // clean sentence, else summarized tool step count.
    if (headings.isNotEmpty) {
      coreHeading = _clampAtWordBoundary(headings.last, 52);
    } else if (trimmedThinking.isNotEmpty) {
      final firstLine = trimmedThinking
          .split('\n')
          .map(_cleanHeadingLine)
          .firstWhere((line) => line.length >= 3, orElse: () => '');
      if (firstLine.isNotEmpty) {
        coreHeading = _clampAtWordBoundary(firstLine, 52);
      }
    } else if (toolSteps.isNotEmpty) {
      final lastStep = _clampAtWordBoundary(cleanStepLabel(toolSteps.last), 40);
      coreHeading = isNepali
          ? '${toolSteps.length} चरण · $lastStep'
          : '${toolSteps.length} ${toolSteps.length == 1 ? 'step' : 'steps'} · $lastStep';
    }

    coreHeading ??= isNepali ? 'विश्लेषण पूरा भयो' : 'Thought process';
    if (elapsedSeconds != null && elapsedSeconds >= 1) {
      final prefix = isNepali
          ? '${formatDuration(elapsedSeconds, isNepali: true)} सोचियो'
          : 'Thought for ${formatDuration(elapsedSeconds)}';
      return '$prefix · $coreHeading';
    }
    return coreHeading;
  }

  static String _cleanHeadingLine(String raw) {
    var line = raw.trim().replaceFirst(_leadingMarkerPattern, '');
    line = line.replaceAll(_inlineMarkdownPattern, '');
    line = line.replaceAll(RegExp(r'\s+'), ' ').trim();
    line = line.replaceAll(RegExp(r'[:;—–\-]+$'), '').trim();
    return line;
  }

  static String _clampAtWordBoundary(String text, int maxChars) {
    final compact = text.trim();
    if (compact.length <= maxChars) return compact;
    final slice = compact.substring(0, maxChars);
    final lastSpace = slice.lastIndexOf(' ');
    if (lastSpace >= maxChars ~/ 2) {
      return '${slice.substring(0, lastSpace).trimRight()}…';
    }
    return '${slice.trimRight()}…';
  }

  @override
  State<ThinkingDisclosure> createState() => _ThinkingDisclosureState();
}

class _ThinkingDisclosureState extends State<ThinkingDisclosure> {
  final ScrollController _scrollController = ScrollController();
  late bool _expanded = widget.initiallyExpanded;
  bool _autoScroll = true;
  bool _scrollScheduled = false;
  bool _hasStreamedThisTurn = false;
  int _elapsedSeconds = 0;
  int? _finalElapsedSeconds;
  int _revealedLength = 0;
  Timer? _revealTimer;
  Timer? _elapsedTimer;
  Timer? _scrollThrottleTimer;

  int _currentElapsedSeconds() {
    if (widget.startedAt != null) {
      final secs = DateTime.now().difference(widget.startedAt!).inSeconds;
      return secs < 0 ? 0 : secs;
    }
    return _elapsedSeconds;
  }

  @override
  void initState() {
    super.initState();
    if (widget.isStreaming) {
      _hasStreamedThisTurn = true;
      _elapsedSeconds = widget.startedAt != null ? _currentElapsedSeconds() : 0;
      _finalElapsedSeconds = null;
      _startElapsedTimer();
      _revealedLength = _expanded ? 0 : widget.thinking.length;
      if (_expanded && widget.thinking.isNotEmpty) {
        _ensureRevealTimer();
      }
    } else {
      _revealedLength = widget.thinking.length;
    }
  }

  @override
  void didUpdateWidget(covariant ThinkingDisclosure oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isStreaming && widget.isStreaming) {
      _hasStreamedThisTurn = true;
      _elapsedSeconds = widget.startedAt != null ? _currentElapsedSeconds() : 0;
      _finalElapsedSeconds = null;
      _startElapsedTimer();
    } else if (oldWidget.isStreaming && !widget.isStreaming) {
      _stopElapsedTimer();
      _revealTimer?.cancel();
      _revealTimer = null;
      _revealedLength = widget.thinking.length;
      if (_hasStreamedThisTurn) {
        final secs = widget.startedAt != null
            ? _currentElapsedSeconds()
            : _elapsedSeconds;
        _finalElapsedSeconds = secs >= 1 ? secs : 1;
        _elapsedSeconds = _finalElapsedSeconds!;
      }
      _scheduleSmoothAutoScroll(immediate: true);
      return;
    }

    if (widget.thinking.length < _revealedLength) {
      _revealedLength = widget.thinking.length;
    }

    if (widget.isStreaming && _expanded) {
      if (_revealedLength < widget.thinking.length) {
        _ensureRevealTimer();
      }
    } else {
      _revealTimer?.cancel();
      _revealTimer = null;
      _revealedLength = widget.thinking.length;
    }

    if (widget.toolSteps.length > oldWidget.toolSteps.length ||
        widget.thinking.length > oldWidget.thinking.length) {
      _scheduleSmoothAutoScroll();
    }
  }

  @override
  void dispose() {
    _stopElapsedTimer();
    _revealTimer?.cancel();
    _scrollThrottleTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _startElapsedTimer() {
    _elapsedTimer?.cancel();
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !widget.isStreaming) {
        _stopElapsedTimer();
        return;
      }
      setState(() {
        _elapsedSeconds = widget.startedAt != null
            ? _currentElapsedSeconds()
            : _elapsedSeconds + 1;
      });
    });
  }

  void _stopElapsedTimer() {
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
  }

  void _ensureRevealTimer() {
    if (_revealTimer != null) return;
    _revealTimer = Timer.periodic(const Duration(milliseconds: 22), (timer) {
      if (!mounted || !widget.isStreaming || !_expanded) {
        timer.cancel();
        _revealTimer = null;
        return;
      }
      final target = widget.thinking.length;
      final remaining = target - _revealedLength;
      if (remaining <= 0) {
        timer.cancel();
        _revealTimer = null;
        return;
      }
      final step = remaining > 240
          ? 24
          : remaining > 120
          ? 14
          : remaining > 48
          ? 8
          : 4;
      setState(() {
        _revealedLength = (_revealedLength + step).clamp(0, target);
      });
      _scheduleSmoothAutoScroll();
    });
  }

  void _scheduleSmoothAutoScroll({bool immediate = false}) {
    if (!_expanded || !_autoScroll) return;
    if (immediate) {
      _scrollThrottleTimer?.cancel();
      _scrollThrottleTimer = null;
      _scrollScheduled = false;
      _runSmoothScroll();
      return;
    }
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    // Coalesce rapid token updates so animateTo glides smoothly instead of
    // restarting its easing curve every 22ms.
    _scrollThrottleTimer?.cancel();
    _scrollThrottleTimer = Timer(const Duration(milliseconds: 90), () {
      _scrollScheduled = false;
      _runSmoothScroll();
    });
  }

  void _runSmoothScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_expanded || !_autoScroll) return;
      if (!_scrollController.hasClients) return;
      final maxExtent = _scrollController.position.maxScrollExtent;
      final delta = (maxExtent - _scrollController.offset).abs();
      if (delta <= 1.5) return;
      final durationMs = delta > 240
          ? 260
          : delta > 80
          ? 200
          : 150;
      _scrollController.animateTo(
        maxExtent,
        duration: Duration(milliseconds: durationMs),
        curve: Curves.easeOutCubic,
      );
    });
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      final metrics = notification.metrics;
      final atBottom = (metrics.maxScrollExtent - metrics.pixels) <= 28.0;
      _autoScroll = atBottom;
    } else if (notification is ScrollEndNotification) {
      final metrics = notification.metrics;
      if ((metrics.maxScrollExtent - metrics.pixels) <= 28.0) {
        _autoScroll = true;
      }
    }
    return false;
  }

  void _toggleExpanded() {
    setState(() {
      _expanded = !_expanded;
      if (_expanded) {
        _autoScroll = true;
        if (!widget.isStreaming) {
          _revealedLength = widget.thinking.length;
        } else if (_revealedLength < widget.thinking.length) {
          _ensureRevealTimer();
        } else {
          _revealedLength = widget.thinking.length;
        }
      } else {
        _revealTimer?.cancel();
        _revealTimer = null;
      }
    });
    if (_expanded) {
      _scheduleSmoothAutoScroll(immediate: true);
    }
  }

  String _visibleThinking() {
    final full = widget.thinking;
    if (!widget.isStreaming || _revealedLength >= full.length) {
      return full.trim();
    }
    return full.substring(0, _revealedLength).trimRight();
  }

  List<TextSpan> _buildThoughtSpans(String text) {
    final spans = <TextSpan>[];
    final pattern = RegExp(r'\*\*([^*\n]+)\*\*');
    var cursor = 0;
    for (final match in pattern.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      spans.add(
        TextSpan(
          text: match.group(1),
          style: const TextStyle(
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
      );
      cursor = match.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final previewHeading = ThinkingDisclosure.extractDynamicHeading(
      thinking: widget.thinking,
      toolSteps: widget.toolSteps,
      isStreaming: widget.isStreaming,
      isNepali: widget.isNepali,
      elapsedSeconds: widget.isStreaming ? null : _finalElapsedSeconds,
    );
    final visibleThinking = _visibleThinking();
    final showLiveElapsed = widget.isStreaming && _elapsedSeconds >= 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          key: const Key('thinking_disclosure_toggle'),
          borderRadius: BorderRadius.circular(10),
          onTap: _toggleExpanded,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.isStreaming)
                  const Padding(
                    padding: EdgeInsets.only(right: 7),
                    child: SizedBox(
                      width: 11,
                      height: 11,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  )
                else
                  const Padding(
                    padding: EdgeInsets.only(right: 6),
                    child: Icon(
                      Icons.auto_awesome_outlined,
                      size: 13.5,
                      color: AppColors.textMuted,
                    ),
                  ),
                Flexible(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    layoutBuilder: (currentChild, previousChildren) => Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        ...previousChildren,
                        if (currentChild != null) currentChild,
                      ],
                    ),
                    child: Text(
                      previewHeading,
                      key: ValueKey<String>(previewHeading),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ),
                ),
                if (showLiveElapsed) ...[
                  const SizedBox(width: 6),
                  Text(
                    ThinkingDisclosure.formatDuration(
                      _elapsedSeconds,
                      isNepali: widget.isNepali,
                    ),
                    key: const Key('thinking_elapsed_badge'),
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textMuted,
                      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                const SizedBox(width: 2),
                AnimatedRotation(
                  turns: _expanded ? 0.5 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: const Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topLeft,
          child: _expanded
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(6, 4, 4, 6),
                  child: Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxHeight: 220),
                    decoration: const BoxDecoration(
                      border: Border(
                        left: BorderSide(color: AppColors.hairline, width: 2),
                      ),
                    ),
                    child: ShaderMask(
                      blendMode: BlendMode.dstIn,
                      shaderCallback: (bounds) => const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Color(0x00FFFFFF),
                          Colors.white,
                          Colors.white,
                        ],
                        stops: <double>[0.0, 0.06, 1.0],
                      ).createShader(bounds),
                      child: NotificationListener<ScrollNotification>(
                        onNotification: _onScrollNotification,
                        child: SingleChildScrollView(
                          key: const Key('thinking_disclosure_scroll'),
                          controller: _scrollController,
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final step in widget.toolSteps)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 5),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Padding(
                                        padding: EdgeInsets.only(top: 2.5),
                                        child: Icon(
                                          Icons.search_rounded,
                                          size: 12,
                                          color: AppColors.textMuted,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          ThinkingDisclosure.cleanStepLabel(
                                            step,
                                          ),
                                          style: const TextStyle(
                                            fontSize: 12,
                                            height: 1.38,
                                            color: AppColors.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              if (visibleThinking.isEmpty &&
                                  widget.toolSteps.isEmpty &&
                                  widget.isStreaming)
                                Text(
                                  widget.isNepali
                                      ? 'सुरु हुँदै...'
                                      : 'Starting…',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    height: 1.45,
                                    color: AppColors.textMuted,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              if (visibleThinking.isNotEmpty) ...[
                                if (widget.toolSteps.isNotEmpty)
                                  const SizedBox(height: 6),
                                Text.rich(
                                  TextSpan(
                                    children: _buildThoughtSpans(
                                      visibleThinking,
                                    ),
                                  ),
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    height: 1.5,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}
