import 'package:flutter/material.dart';

/// Tactile Gemini-style press animation wrapper adding subtle scale bounce
/// and crisp spring recovery around any interactive button.
class BouncyPress extends StatefulWidget {
  final Widget child;
  final double pressedScale;
  final Duration duration;

  const BouncyPress({
    super.key,
    required this.child,
    this.pressedScale = 0.92,
    this.duration = const Duration(milliseconds: 110),
  });

  @override
  State<BouncyPress> createState() => _BouncyPressState();
}

class _BouncyPressState extends State<BouncyPress> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) {
        if (!_pressed) {
          setState(() => _pressed = true);
        }
      },
      onPointerUp: (_) {
        if (_pressed) {
          setState(() => _pressed = false);
        }
      },
      onPointerCancel: (_) {
        if (_pressed) {
          setState(() => _pressed = false);
        }
      },
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: widget.duration,
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}
