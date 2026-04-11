import 'package:flutter/widgets.dart';

/// Spacing tokens. Use these everywhere instead of raw magic numbers so
/// layout stays consistent across screens.
///
/// Scale (4pt grid):
///   xxs  2   - hairline gaps (between icon + tiny label)
///   xs   4   - inline gaps
///   sm   8   - tight vertical / horizontal spacing
///   md   12  - default card internal padding
///   lg   16  - screen horizontal padding, common gap between cards
///   xl   20  - section spacing
///   xxl  24  - large section separation
///   xxxl 32  - hero sections / empty-state padding
class AppSpacing {
  AppSpacing._();

  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double xxxl = 32;
  static const double huge = 48;

  // Gap widgets - prefer these over SizedBox(height/width: X)
  static const Widget gapXxs = SizedBox(height: xxs, width: xxs);
  static const Widget gapXs = SizedBox(height: xs, width: xs);
  static const Widget gapSm = SizedBox(height: sm, width: sm);
  static const Widget gapMd = SizedBox(height: md, width: md);
  static const Widget gapLg = SizedBox(height: lg, width: lg);
  static const Widget gapXl = SizedBox(height: xl, width: xl);
  static const Widget gapXxl = SizedBox(height: xxl, width: xxl);
  static const Widget gapXxxl = SizedBox(height: xxxl, width: xxxl);

  // Vertical-only (for Column children)
  static const Widget vXs = SizedBox(height: xs);
  static const Widget vSm = SizedBox(height: sm);
  static const Widget vMd = SizedBox(height: md);
  static const Widget vLg = SizedBox(height: lg);
  static const Widget vXl = SizedBox(height: xl);
  static const Widget vXxl = SizedBox(height: xxl);
  static const Widget vXxxl = SizedBox(height: xxxl);

  // Horizontal-only (for Row children)
  static const Widget hXs = SizedBox(width: xs);
  static const Widget hSm = SizedBox(width: sm);
  static const Widget hMd = SizedBox(width: md);
  static const Widget hLg = SizedBox(width: lg);
  static const Widget hXl = SizedBox(width: xl);
  static const Widget hXxl = SizedBox(width: xxl);
}

/// Reusable EdgeInsets presets so every screen uses the same padding.
class AppInsets {
  AppInsets._();

  /// Standard horizontal padding for a screen body.
  static const EdgeInsets screenHorizontal =
      EdgeInsets.symmetric(horizontal: AppSpacing.lg);

  /// Screen body with both horizontal and a vertical breathing room.
  static const EdgeInsets screen = EdgeInsets.symmetric(
    horizontal: AppSpacing.lg,
    vertical: AppSpacing.md,
  );

  /// Default card internal padding.
  static const EdgeInsets card = EdgeInsets.all(AppSpacing.lg);

  /// Compact card padding (chips, pills, dense cards).
  static const EdgeInsets cardDense = EdgeInsets.symmetric(
    horizontal: AppSpacing.md,
    vertical: AppSpacing.sm,
  );

  /// A row inside a list (e.g. stops list).
  static const EdgeInsets listItem = EdgeInsets.symmetric(
    horizontal: AppSpacing.lg,
    vertical: AppSpacing.md,
  );

  /// Bottom sheet outer padding.
  static const EdgeInsets sheet = EdgeInsets.fromLTRB(
    AppSpacing.lg,
    AppSpacing.md,
    AppSpacing.lg,
    AppSpacing.xxl,
  );

  /// Floating pill padding (Google-Maps style chips).
  static const EdgeInsets pill = EdgeInsets.symmetric(
    horizontal: AppSpacing.md,
    vertical: AppSpacing.sm,
  );
}
