import 'package:flutter/material.dart';

/// Semantic variants for [TravelButton].
/// Each variant maps to a specific travel-app context:
///
/// - [primary]   → Main CTAs (Generate Plan, Start Planning, Continue)
/// - [secondary] → Secondary actions with accent urgency (Save, Confirm)
/// - [danger]    → Destructive actions (Discard, Delete)
/// - [ghost]     → Outlined, low-emphasis (Cancel, Back, Toggle)
/// - [subtle]    → Text-only, minimal (Skip, View all)
enum TravelButtonVariant {
  primary,
  secondary,
  danger,
  ghost,
  subtle,
}

/// A unified, travel-themed button widget for the Travelino app.
///
/// Supports both light and dark themes automatically.
/// Each [variant] carries a contextual personality (see [TravelButtonVariant]).
///
/// Usage examples:
/// ```dart
/// TravelButton(
///   label: 'Generate Plan',
///   icon: Icons.auto_awesome_rounded,
///   variant: TravelButtonVariant.primary,
///   onPressed: _generate,
/// )
///
/// TravelButton(
///   label: 'Discard',
///   variant: TravelButtonVariant.danger,
///   onPressed: _delete,
/// )
/// ```
class TravelButton extends StatefulWidget {
  const TravelButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.variant = TravelButtonVariant.primary,
    this.isLoading = false,
    this.isFullWidth = false,
    this.size = TravelButtonSize.medium,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final TravelButtonVariant variant;
  final bool isLoading;
  final bool isFullWidth;
  final TravelButtonSize size;

  @override
  State<TravelButton> createState() => _TravelButtonState();
}

enum TravelButtonSize { small, medium, large }

class _TravelButtonState extends State<TravelButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shimmerController;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _shimmerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    );
    if (widget.variant == TravelButtonVariant.primary) {
      _shimmerController.repeat(reverse: false);
    }
  }

  @override
  void dispose() {
    _shimmerController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = cs.brightness == Brightness.dark;

    final disabled = widget.onPressed == null || widget.isLoading;

    final _Spec spec = _specFor(widget.variant, cs, isDark, disabled);

    final (double hPad, double vPad, double fontSize) = switch (widget.size) {
      TravelButtonSize.small => (14.0, 8.0, 13.0),
      TravelButtonSize.medium => (20.0, 13.0, 15.0),
      TravelButtonSize.large => (24.0, 16.0, 16.0),
    };

    final borderRadius = switch (widget.size) {
      TravelButtonSize.small => 10.0,
      TravelButtonSize.medium => 14.0,
      TravelButtonSize.large => 16.0,
    };

    final iconSize = switch (widget.size) {
      TravelButtonSize.small => 14.0,
      TravelButtonSize.medium => 17.0,
      TravelButtonSize.large => 20.0,
    };

    Widget content = Row(
      mainAxisSize:
          widget.isFullWidth ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.isLoading)
          SizedBox(
            width: iconSize,
            height: iconSize,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation(spec.foreground),
            ),
          )
        else if (widget.icon != null) ...[
          Icon(widget.icon, size: iconSize, color: spec.foreground),
          const SizedBox(width: 7),
        ],
        Text(
          widget.label,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
            color: spec.foreground,
            letterSpacing: -0.2,
          ),
        ),
      ],
    );

    // Primary variant gets a shimmer sweep
    if (widget.variant == TravelButtonVariant.primary && !disabled) {
      content = Stack(
        alignment: Alignment.center,
        children: [
          content,
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _shimmerController,
              builder: (_, __) {
                return ClipRRect(
                  borderRadius: BorderRadius.circular(borderRadius),
                  child: CustomPaint(
                    painter: _ShimmerPainter(
                      progress: _shimmerController.value,
                      color: Colors.white,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      );
    }

    Widget button = GestureDetector(
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) {
        setState(() => _pressed = false);
        if (!disabled) widget.onPressed!();
      },
      onTapCancel: () => setState(() => _pressed = false),
      child: AnimatedScale(
        scale: _pressed && !disabled ? 0.96 : 1.0,
        duration: const Duration(milliseconds: 100),
        child: AnimatedOpacity(
          opacity: disabled ? 0.46 : 1.0,
          duration: const Duration(milliseconds: 200),
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
            decoration: BoxDecoration(
              color: spec.background,
              borderRadius: BorderRadius.circular(borderRadius),
              border: spec.border,
              boxShadow: spec.shadow,
            ),
            child: content,
          ),
        ),
      ),
    );

    if (widget.isFullWidth) {
      button = SizedBox(width: double.infinity, child: button);
    }

    return button;
  }

  _Spec _specFor(
    TravelButtonVariant variant,
    ColorScheme cs,
    bool isDark,
    bool disabled,
  ) {
    switch (variant) {
      case TravelButtonVariant.primary:
        return _Spec(
          background: cs.primary,
          foreground: cs.onPrimary,
          border: null,
          shadow: disabled
              ? null
              : [
                  BoxShadow(
                    color: cs.primary.withAlpha(isDark ? 60 : 70),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
        );

      case TravelButtonVariant.secondary:
        final bg = cs.secondary;
        return _Spec(
          background: bg,
          foreground: cs.onSecondary,
          border: null,
          shadow: disabled
              ? null
              : [
                  BoxShadow(
                    color: bg.withAlpha(60),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  ),
                ],
        );

      case TravelButtonVariant.danger:
        return _Spec(
          background: isDark
              ? cs.error.withAlpha(30)
              : cs.errorContainer,
          foreground: isDark ? cs.error : cs.onErrorContainer,
          border: Border.all(
            color: cs.error.withAlpha(isDark ? 80 : 60),
          ),
          shadow: null,
        );

      case TravelButtonVariant.ghost:
        return _Spec(
          background: Colors.transparent,
          foreground: cs.primary,
          border: Border.all(color: cs.primary.withAlpha(isDark ? 100 : 80)),
          shadow: null,
        );

      case TravelButtonVariant.subtle:
        return _Spec(
          background: Colors.transparent,
          foreground: cs.onSurfaceVariant,
          border: null,
          shadow: null,
        );
    }
  }
}

class _Spec {
  const _Spec({
    required this.background,
    required this.foreground,
    required this.border,
    required this.shadow,
  });

  final Color background;
  final Color foreground;
  final Border? border;
  final List<BoxShadow>? shadow;
}

/// Paints a diagonal shimmer sweep across the button.
class _ShimmerPainter extends CustomPainter {
  _ShimmerPainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // The shimmer sweeps across every ~3s (0.0 → 1.0 looped)
    // Only visible in a 0.25 window of the loop
    final phase = (progress * 3) % 1.0;
    if (phase > 0.3) return;

    final t = phase / 0.3; // 0→1 during the active window
    final sweepX = -size.width * 0.4 + (size.width * 1.8) * t;

    final gradient = LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: [
        color.withAlpha(0),
        color.withAlpha(30),
        color.withAlpha(0),
      ],
      stops: const [0.0, 0.5, 1.0],
    );

    final rect = Rect.fromLTWH(
      sweepX - size.width * 0.4,
      0,
      size.width * 0.8,
      size.height,
    );

    final paint = Paint()
      ..shader = gradient.createShader(rect)
      ..blendMode = BlendMode.srcOver;

    canvas.drawRect(rect, paint);
  }

  @override
  bool shouldRepaint(_ShimmerPainter old) => old.progress != progress;
}
