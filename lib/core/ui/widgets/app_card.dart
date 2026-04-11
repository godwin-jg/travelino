import 'package:flutter/material.dart';
import 'package:travelino/core/ui/radii.dart';
import 'package:travelino/core/ui/shadows.dart';
import 'package:travelino/core/ui/spacing.dart';

/// A consistent container primitive for list rows, panels, and sheet cards.
///
/// Prefer this over hand-rolled `Container(decoration: BoxDecoration(...))`
/// blocks — it pulls from the shared token system so every card has the same
/// radius, border, surface color, and optional elevation.
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding = AppInsets.card,
    this.margin,
    this.onTap,
    this.elevated = false,
    this.selected = false,
    this.border = true,
    this.borderRadius,
    this.color,
  });

  final Widget child;
  final EdgeInsets padding;
  final EdgeInsets? margin;
  final VoidCallback? onTap;

  /// If true, a raised-pill shadow is drawn. Use for floating panels that
  /// sit over a map or image.
  final bool elevated;

  /// When true, a primary-tinted border + subtle fill highlights the card.
  final bool selected;

  final bool border;
  final BorderRadius? borderRadius;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final effectiveRadius = borderRadius ?? AppRadii.brLg;

    final effectiveBorder = border
        ? Border.all(
            color: selected ? cs.primary : cs.outlineVariant,
            width: selected ? 1.5 : 1,
          )
        : null;

    final bg = color ??
        (selected
            ? cs.primary.withValues(alpha: 0.05)
            : cs.surfaceContainerLow);

    final decoration = BoxDecoration(
      color: bg,
      borderRadius: effectiveRadius,
      border: effectiveBorder,
      boxShadow: elevated ? AppShadows.raised(context) : null,
    );

    Widget content = Padding(padding: padding, child: child);

    if (onTap != null) {
      content = Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: effectiveRadius,
          child: content,
        ),
      );
    }

    return Container(
      margin: margin,
      decoration: decoration,
      clipBehavior: Clip.antiAlias,
      child: content,
    );
  }
}
