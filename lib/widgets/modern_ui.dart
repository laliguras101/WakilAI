import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../constants/app_colors.dart';
import '../theme/wakil_theme.dart';

/// Calm, layered backdrop used behind auth and hero screens.
///
/// Static and GPU-light: a soft vertical gradient with two blurred colour
/// blooms, so it never causes infinite ticker usage in tests.
class AuroraBackground extends StatelessWidget {
  final Widget child;
  final Color? tint;
  final bool showGrid;

  const AuroraBackground({
    super.key,
    required this.child,
    this.tint,
    this.showGrid = false,
  });

  @override
  Widget build(BuildContext context) {
    final primaryTint = tint ?? AppColors.accent;
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(gradient: AppColors.auroraGradient),
        ),
        Positioned(
          top: -140,
          right: -110,
          child: _Bloom(color: primaryTint.withValues(alpha: 0.20), size: 340),
        ),
        Positioned(
          top: 120,
          left: -150,
          child: _Bloom(color: AppColors.violet.withValues(alpha: 0.12), size: 320),
        ),
        Positioned(
          bottom: -180,
          right: -60,
          child: _Bloom(color: AppColors.emerald.withValues(alpha: 0.10), size: 360),
        ),
        if (showGrid)
          Positioned.fill(
            child: IgnorePointer(child: CustomPaint(painter: _DotGridPainter())),
          ),
        child,
      ],
    );
  }
}

class _Bloom extends StatelessWidget {
  final Color color;
  final double size;

  const _Bloom({required this.color, required this.size});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: 60, sigmaY: 60),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
          ),
        ),
      ),
    );
  }
}

class _DotGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.primaryBlack.withValues(alpha: 0.035)
      ..style = PaintingStyle.fill;
    const spacing = 28.0;
    for (double x = 0; x <= size.width; x += spacing) {
      for (double y = 0; y <= size.height; y += spacing) {
        canvas.drawCircle(Offset(x, y), 1.1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DotGridPainter oldDelegate) => false;
}

/// One-shot staggered fade + slide entrance animation.
class FadeSlideIn extends StatefulWidget {
  final Widget child;
  final Duration delay;
  final Duration duration;
  final Offset beginOffset;

  const FadeSlideIn({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.duration = const Duration(milliseconds: 560),
    this.beginOffset = const Offset(0, 0.08),
  });

  @override
  State<FadeSlideIn> createState() => _FadeSlideInState();
}

class _FadeSlideInState extends State<FadeSlideIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  );
  late final Animation<double> _curve = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
  );
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    if (widget.delay == Duration.zero) {
      _controller.forward();
    } else {
      Future<void>.delayed(widget.delay, () {
        if (!_disposed && mounted) {
          _controller.forward();
        }
      });
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _curve,
      builder: (context, child) {
        return Opacity(
          opacity: _curve.value,
          child: Transform.translate(
            offset: Offset(
              widget.beginOffset.dx * 28 * (1 - _curve.value),
              widget.beginOffset.dy * 28 * (1 - _curve.value),
            ),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Subtle press-down scale with optional callback, used on cards and pills.
class PressableScale extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double pressedScale;

  const PressableScale({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.pressedScale = 0.97,
  });

  @override
  State<PressableScale> createState() => _PressableScaleState();
}

class _PressableScaleState extends State<PressableScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value || !mounted) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.onTap == null ? null : (_) => _setPressed(true),
      onTapUp: widget.onTap == null ? null : (_) => _setPressed(false),
      onTapCancel: widget.onTap == null ? null : () => _setPressed(false),
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: WakilMotion.fast,
        curve: WakilMotion.emphasized,
        child: widget.child,
      ),
    );
  }
}

/// Frosted, softly elevated panel for grouping content.
class GlassPanel extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool tinted;
  final Color? borderColor;
  final List<BoxShadow>? boxShadow;

  const GlassPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.radius = 24,
    this.tinted = false,
    this.borderColor,
    this.boxShadow,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: tinted
            ? AppColors.accentSoft.withValues(alpha: 0.7)
            : AppColors.surfacePure.withValues(alpha: 0.86),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: borderColor ?? AppColors.hairline,
        ),
        boxShadow: boxShadow ?? AppColors.softShadow(),
      ),
      child: child,
    );
  }
}

/// Small gradient callout pill (e.g. "Secure • Bilingual • Nepal Law").
class GradientPill extends StatelessWidget {
  final String label;
  final IconData? icon;
  final Gradient gradient;
  final Color foreground;

  const GradientPill({
    super.key,
    required this.label,
    this.icon,
    this.gradient = AppColors.accentGradient,
    this.foreground = AppColors.surfacePure,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        gradient: gradient,
        borderRadius: BorderRadius.circular(999),
        boxShadow: [
          BoxShadow(
            color: AppColors.primaryBlack.withValues(alpha: 0.10),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: foreground),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
                color: foreground,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
