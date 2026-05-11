import 'dart:ui';

import 'package:flutter/material.dart';

/// Reusable bottom action container used across screens.
///
/// Gives consistent spacing, safe-area handling and modern visual treatment
/// so CTAs don't feel cramped or mismatched page to page.
class BottomActionBar extends StatelessWidget {
  const BottomActionBar({
    super.key,
    required this.child,
    this.floating = false,
    this.padding = const EdgeInsets.fromLTRB(20, 12, 20, 12),
  });

  final Widget child;
  final bool floating;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    final panel = SafeArea(
      top: false,
      child: Padding(
        padding: padding,
        child: child,
      ),
    );

    if (floating) {
      return ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colorScheme.surface.withAlpha(222),
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(24)),
              boxShadow: [
                BoxShadow(
                  color: colorScheme.shadow.withAlpha(18),
                  blurRadius: 18,
                  offset: const Offset(0, -5),
                ),
              ],
            ),
            child: panel,
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          top: BorderSide(color: colorScheme.outlineVariant.withAlpha(60)),
        ),
        boxShadow: [
          BoxShadow(
            color: colorScheme.shadow.withAlpha(10),
            blurRadius: 12,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: panel,
    );
  }
}
