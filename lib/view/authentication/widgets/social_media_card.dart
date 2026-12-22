import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../../constants/app_colors.dart';
import '../../../widgets/modern_ui.dart';

/// Social Media Sign-In Pill Card with a soft elevated modern surface.
class SocialMediaCard extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final Widget? leading;

  const SocialMediaCard({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    this.leading,
  });

  @override
  Widget build(BuildContext context) {
    final Widget resolvedLeading = leading ??
        (label.toLowerCase().contains('google')
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CustomPaint(painter: _GoogleLogoPainter()),
              )
            : Icon(icon, size: 18, color: AppColors.primaryBlack));

    return PressableScale(
      onTap: onTap,
      child: Material(
        color: AppColors.surfacePure,
        shape: StadiumBorder(
          side: BorderSide(color: AppColors.outlineVariant.withValues(alpha: 0.8)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              boxShadow: AppColors.softShadow(alpha: 0.05, blur: 18, y: 6),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                resolvedLeading,
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                      height: 18 / 14,
                      color: AppColors.textPrimary,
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

class _GoogleLogoPainter extends CustomPainter {
  const _GoogleLogoPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final double scale = math.min(size.width, size.height) / 24.0;
    canvas.save();
    canvas.scale(scale, scale);

    const Offset center = Offset(12, 12);
    const double strokeRadius = 8.5;
    const double strokeWidth = 4.4;
    const double outerRadius = strokeRadius + (strokeWidth / 2);
    final Rect arcRect = Rect.fromCircle(center: center, radius: strokeRadius);

    Paint arcPaint(Color color) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.butt;

    // Green bottom arc
    canvas.drawArc(
      arcRect,
      0.72,
      1.96,
      false,
      arcPaint(AppColors.googleGreen),
    );

    // Yellow left arc
    canvas.drawArc(
      arcRect,
      2.68,
      0.94,
      false,
      arcPaint(AppColors.googleYellow),
    );

    // Red top arc
    canvas.drawArc(
      arcRect,
      3.62,
      1.90,
      false,
      arcPaint(AppColors.googleRed),
    );

    // Blue right-bottom arc
    canvas.drawArc(
      arcRect,
      0.0,
      0.74,
      false,
      arcPaint(AppColors.googleBlue),
    );

    // Blue horizontal crossbar clipped cleanly to the outer circle perimeter
    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(center: center, radius: outerRadius)),
    );
    canvas.drawRect(
      const Rect.fromLTRB(12.0, 9.9, 23.0, 14.1),
      Paint()..color = AppColors.googleBlue,
    );
    canvas.restore();

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
