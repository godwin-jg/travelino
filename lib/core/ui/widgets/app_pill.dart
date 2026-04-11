import 'package:flutter/material.dart';
import 'package:travelino/core/ui/durations.dart';
import 'package:travelino/core/ui/radii.dart';
import 'package:travelino/core/ui/spacing.dart';

/// Google Maps–style filter pill.
///
/// When [selected] is true, a leading check mark appears *inside* the pill,
/// the label stays in place, and the background fills with the primary color.
/// There is no separate `+`/`-` affordance — tap toggles on, tap again toggles
/// off, matching the Google Maps interaction model.
class AppPill extends StatelessWidget {
  const AppPill({
    super.key,
    required this.label,
    required this.selected,
    this.onTap,
    this.icon,
    this.trailingCount,
    this.enabled = true,
    this.dense = false,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;
  final int? trailingCount;
  final bool enabled;

  /// A compact variant with smaller padding, used inside horizontally-scrolling
  /// filter rows where screen real estate is tight.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fg = selected ? cs.onPrimary : cs.onSurface;
    final bg = selected ? cs.primary : cs.surface;
    final borderColor = selected ? cs.primary : cs.outlineVariant;

    final padding = dense
        ? const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.xs + 2,
          )
        : AppInsets.pill;

    return Opacity(
      opacity: enabled ? 1.0 : 0.5,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: AppRadii.brPill,
          child: AnimatedContainer(
            duration: AppDurations.fast,
            curve: Curves.easeOut,
            padding: padding,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: AppRadii.brPill,
              border: Border.all(color: borderColor, width: 1),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Check mark appears INSIDE the pill when selected — replacing
                // any leading icon. Matches Google Maps filter chip behavior.
                if (selected)
                  Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.xs + 2),
                    child: Icon(
                      Icons.check_rounded,
                      size: 16,
                      color: fg,
                    ),
                  )
                else if (icon != null)
                  Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.xs + 2),
                    child: Icon(icon, size: 16, color: fg),
                  ),
                Text(
                  label,
                  style: TextStyle(
                    color: fg,
                    fontSize: dense ? 12.5 : 13.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.1,
                  ),
                ),
                if (trailingCount != null && trailingCount! > 0) ...[
                  const SizedBox(width: AppSpacing.xs + 2),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: selected
                          ? cs.onPrimary.withValues(alpha: 0.2)
                          : cs.primary.withValues(alpha: 0.12),
                      borderRadius: AppRadii.brSm,
                    ),
                    child: Text(
                      '$trailingCount',
                      style: TextStyle(
                        color: selected ? cs.onPrimary : cs.primary,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
