import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// The single source of truth for Wakil branding.
///
/// Every logo / emblem / app-mark in the UI must render this widget so that
/// the whole app shares one SVG asset (`assets/images/wakil_logo.svg`).
class WakilLogo extends StatelessWidget {
  /// Edge length (width = height) of the square emblem.
  final double size;

  /// Optional semantic label used by accessibility tooling and tests.
  final String semanticLabel;

  const WakilLogo({
    super.key,
    this.size = 48,
    this.semanticLabel = 'Wakil emblem',
  });

  @override
  Widget build(BuildContext context) {
    return SvgPicture.asset(
      'assets/images/wakil_logo.svg',
      width: size,
      height: size,
      semanticsLabel: semanticLabel,
      fit: BoxFit.contain,
    );
  }
}

/// Wakil emblem + wordmark lockup used in headers and hero areas.
class WakilBrandLockup extends StatelessWidget {
  /// Edge length of the [WakilLogo] emblem.
  final double logoSize;

  /// Font size of the "Wakil" wordmark when [showWordmark] is true.
  final double wordmarkSize;

  /// Whether the wordmark text is rendered next to the emblem.
  final bool showWordmark;

  /// Optional subtitle shown beneath the wordmark.
  final String? tagline;

  /// Text colour for the wordmark.
  final Color wordmarkColor;

  /// Text colour for the optional [tagline].
  final Color taglineColor;

  const WakilBrandLockup({
    super.key,
    this.logoSize = 36,
    this.wordmarkSize = 20,
    this.showWordmark = true,
    this.tagline,
    this.wordmarkColor = const Color(0xFF0B0C0E),
    this.taglineColor = const Color(0xFF5D5E66),
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        WakilLogo(size: logoSize),
        if (showWordmark) ...[
          const SizedBox(width: 10),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Wakil',
                style: TextStyle(
                  fontSize: wordmarkSize,
                  height: 1.1,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.5,
                  color: wordmarkColor,
                ),
              ),
              if (tagline != null)
                Text(
                  tagline!,
                  style: TextStyle(
                    fontSize: (wordmarkSize * 0.5).clamp(10, 13),
                    height: 1.3,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0.2,
                    color: taglineColor,
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
