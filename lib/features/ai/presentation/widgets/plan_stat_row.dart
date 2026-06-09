import 'package:flutter/material.dart';

/// A single headline stat (e.g. Distance / Duration / Est. cost).
class PlanStat {
  const PlanStat({
    required this.icon,
    required this.value,
    required this.label,
  });

  final IconData icon;
  final String value;
  final String label;
}

/// Shared headline stat row used by both the generated plan view and the
/// curated plan template preview so a plan looks the same everywhere.
///
/// Renders each stat as an equal-width tinted tile. Empty/short lists collapse
/// gracefully (a single stat still fills the row).
class PlanStatRow extends StatelessWidget {
  const PlanStatRow({super.key, required this.stats});

  final List<PlanStat> stats;

  @override
  Widget build(BuildContext context) {
    if (stats.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Row(
      children: [
        for (var i = 0; i < stats.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(stats[i].icon, size: 20, color: colorScheme.primary),
                  const SizedBox(height: 8),
                  Text(
                    stats[i].value,
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  Text(
                    stats[i].label,
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}
