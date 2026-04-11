import 'package:flutter/widgets.dart';

/// Elevation tokens. Google Maps uses very subtle shadows; these mirror that.
class AppShadows {
  AppShadows._();

  /// Resting card — barely-there lift, good for list rows.
  static List<BoxShadow> rest(BuildContext context) => [
        BoxShadow(
          color: const Color(0x1A000000),
          blurRadius: 4,
          offset: const Offset(0, 1),
        ),
      ];

  /// Raised card / floating pill (Google Maps top chips, FABs).
  static List<BoxShadow> raised(BuildContext context) => [
        BoxShadow(
          color: const Color(0x1F000000),
          blurRadius: 8,
          offset: const Offset(0, 2),
        ),
        BoxShadow(
          color: const Color(0x14000000),
          blurRadius: 2,
          offset: const Offset(0, 1),
        ),
      ];

  /// Sheet / dialog — stronger shadow, distinct from content below.
  static List<BoxShadow> overlay(BuildContext context) => [
        BoxShadow(
          color: const Color(0x26000000),
          blurRadius: 24,
          offset: const Offset(0, 8),
        ),
        BoxShadow(
          color: const Color(0x1A000000),
          blurRadius: 6,
          offset: const Offset(0, 2),
        ),
      ];
}
