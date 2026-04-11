import 'package:flutter/widgets.dart';

/// Border-radius tokens. Keep shape language consistent across the app.
///
/// Scale:
///   xs     4   - tiny accents
///   sm     8   - chip internals
///   md     12  - default input / small card
///   lg     16  - card / sheet content
///   xl     20  - larger card / input
///   xxl    24  - hero card
///   pill   999 - fully rounded capsule (Google Maps style)
class AppRadii {
  AppRadii._();

  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double pill = 999;

  static final BorderRadius brXs = BorderRadius.circular(xs);
  static final BorderRadius brSm = BorderRadius.circular(sm);
  static final BorderRadius brMd = BorderRadius.circular(md);
  static final BorderRadius brLg = BorderRadius.circular(lg);
  static final BorderRadius brXl = BorderRadius.circular(xl);
  static final BorderRadius brXxl = BorderRadius.circular(xxl);
  static final BorderRadius brPill = BorderRadius.circular(pill);

  // Top-only radii (bottom sheets, stacked cards)
  static const BorderRadius brTopLg = BorderRadius.vertical(
    top: Radius.circular(lg),
  );
  static const BorderRadius brTopXl = BorderRadius.vertical(
    top: Radius.circular(xl),
  );
  static const BorderRadius brTopXxl = BorderRadius.vertical(
    top: Radius.circular(xxl),
  );
}
