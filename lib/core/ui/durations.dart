/// Animation duration tokens.
///
/// Using these instead of raw Duration literals ensures the whole app
/// feels consistent when in motion.
class AppDurations {
  AppDurations._();

  /// Instant — for micro-interactions you still want animated (ripple, hover).
  static const Duration instant = Duration(milliseconds: 80);

  /// Fast — button press feedback, small state toggles.
  static const Duration fast = Duration(milliseconds: 150);

  /// Medium — sheet opens, chip expansion, list reorders.
  static const Duration medium = Duration(milliseconds: 250);

  /// Slow — page transitions, hero animations.
  static const Duration slow = Duration(milliseconds: 400);

  /// Extra slow — onboarding / feature intro transitions.
  static const Duration xSlow = Duration(milliseconds: 600);
}
