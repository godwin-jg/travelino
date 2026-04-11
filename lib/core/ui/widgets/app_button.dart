import 'package:flutter/material.dart';
import 'package:travelino/core/ui/radii.dart';
import 'package:travelino/core/ui/spacing.dart';

/// Button variants used across the app.
enum AppButtonVariant {
  /// Solid fill with primary color — main call to action on a screen.
  primary,

  /// Dark tonal fill — used for secondary but still prominent actions.
  secondary,

  /// Outlined — tertiary actions, usually paired next to a primary button.
  outline,

  /// Text only — least prominent, inline actions.
  ghost,

  /// Destructive — deletes, removes, irreversible actions.
  danger,
}

/// Button sizes. Matches Google Maps pill heights.
enum AppButtonSize { small, medium, large }

/// A unified button primitive. Use this instead of mixing ElevatedButton /
/// FilledButton / TextButton / OutlinedButton across screens.
class AppButton extends StatelessWidget {
  const AppButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.variant = AppButtonVariant.primary,
    this.size = AppButtonSize.medium,
    this.icon,
    this.trailingIcon,
    this.loading = false,
    this.expand = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final AppButtonVariant variant;
  final AppButtonSize size;
  final IconData? icon;
  final IconData? trailingIcon;
  final bool loading;

  /// If true, the button will expand to fill the available width.
  final bool expand;

  EdgeInsets get _padding {
    switch (size) {
      case AppButtonSize.small:
        return const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        );
      case AppButtonSize.medium:
        return const EdgeInsets.symmetric(
          horizontal: AppSpacing.xl,
          vertical: AppSpacing.md + 2,
        );
      case AppButtonSize.large:
        return const EdgeInsets.symmetric(
          horizontal: AppSpacing.xxl,
          vertical: AppSpacing.lg,
        );
    }
  }

  double get _fontSize {
    switch (size) {
      case AppButtonSize.small:
        return 13;
      case AppButtonSize.medium:
        return 14.5;
      case AppButtonSize.large:
        return 16;
    }
  }

  double get _iconSize {
    switch (size) {
      case AppButtonSize.small:
        return 16;
      case AppButtonSize.medium:
        return 18;
      case AppButtonSize.large:
        return 20;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    late final Color bg;
    late final Color fg;
    late final Color? borderColor;

    switch (variant) {
      case AppButtonVariant.primary:
        bg = cs.primary;
        fg = cs.onPrimary;
        borderColor = null;
        break;
      case AppButtonVariant.secondary:
        bg = cs.secondary;
        fg = cs.onSecondary;
        borderColor = null;
        break;
      case AppButtonVariant.outline:
        bg = Colors.transparent;
        fg = cs.onSurface;
        borderColor = cs.outlineVariant;
        break;
      case AppButtonVariant.ghost:
        bg = Colors.transparent;
        fg = cs.primary;
        borderColor = null;
        break;
      case AppButtonVariant.danger:
        bg = cs.error;
        fg = cs.onError;
        borderColor = null;
        break;
    }

    final isDisabled = onPressed == null || loading;
    final effectiveBg = isDisabled
        ? bg.withValues(alpha: bg == Colors.transparent ? 1 : 0.5)
        : bg;
    final effectiveFg = isDisabled ? fg.withValues(alpha: 0.5) : fg;

    final child = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (loading) ...[
          SizedBox(
            width: _iconSize,
            height: _iconSize,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: effectiveFg,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
        ] else if (icon != null) ...[
          Icon(icon, size: _iconSize, color: effectiveFg),
          const SizedBox(width: AppSpacing.sm),
        ],
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              color: effectiveFg,
              fontSize: _fontSize,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.1,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (trailingIcon != null && !loading) ...[
          const SizedBox(width: AppSpacing.sm),
          Icon(trailingIcon, size: _iconSize, color: effectiveFg),
        ],
      ],
    );

    return Material(
      color: effectiveBg,
      borderRadius: AppRadii.brPill,
      child: InkWell(
        onTap: isDisabled ? null : onPressed,
        borderRadius: AppRadii.brPill,
        child: Container(
          padding: _padding,
          decoration: BoxDecoration(
            borderRadius: AppRadii.brPill,
            border: borderColor != null
                ? Border.all(color: borderColor, width: 1.2)
                : null,
          ),
          child: child,
        ),
      ),
    );
  }
}
