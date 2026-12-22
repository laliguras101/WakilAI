import 'dart:async';

import 'package:flutter/services.dart';

/// Minimal, system-respecting haptics and native click sound feedback.
///
/// Uses Flutter's built-in [HapticFeedback] and [SystemSound] so Android and
/// iOS automatically respect silent/vibrate mode and system sound settings.
class InteractionFeedback {
  InteractionFeedback._();

  static void tap() {
    unawaited(HapticFeedback.selectionClick());
    unawaited(SystemSound.play(SystemSoundType.click));
  }

  static void toggle() {
    unawaited(HapticFeedback.selectionClick());
  }

  static void send() {
    unawaited(HapticFeedback.lightImpact());
    unawaited(SystemSound.play(SystemSoundType.click));
  }

  static void liveStart() {
    unawaited(HapticFeedback.mediumImpact());
    unawaited(SystemSound.play(SystemSoundType.click));
  }

  static void liveEnd() {
    unawaited(HapticFeedback.lightImpact());
    unawaited(SystemSound.play(SystemSoundType.click));
  }

  static void destructive() {
    unawaited(HapticFeedback.heavyImpact());
  }
}
