import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:travelino/shared/models/trip.dart';

class TripCard extends StatelessWidget {
  const TripCard({
    super.key,
    required this.trip,
    required this.onTap,
  });

  final Trip trip;
  final VoidCallback onTap;

  static const _statusConfig = <String, ({Color color, IconData icon})>{
    'draft': (color: Color(0xFF7A7768), icon: Icons.edit_note_rounded),
    'planned': (color: Color(0xFF138A7D), icon: Icons.event_available_rounded),
    'active': (color: Color(0xFFFFCF36), icon: Icons.navigation_rounded),
    'completed': (color: Color(0xFFE27D60), icon: Icons.check_circle_rounded),
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final config = _statusConfig[trip.status] ?? _statusConfig['draft']!;
    final title =
        trip.title ?? '${trip.startLocationName} → ${trip.endLocationName}';
    final dateFormatted = DateFormat.yMMMd().format(trip.createdAt);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
      child: Material(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: config.color.withAlpha(25),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(config.icon, color: config.color, size: 22),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: config.color.withAlpha(20),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  trip.status[0].toUpperCase() +
                                      trip.status.substring(1),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: config.color,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(Icons.calendar_today_outlined,
                                  size: 12,
                                  color: colorScheme.onSurfaceVariant),
                              const SizedBox(width: 4),
                              Text(
                                dateFormatted,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right_rounded,
                        color: colorScheme.onSurfaceVariant.withAlpha(100),
                        size: 20),
                  ],
                ),
                if (trip.budget != null) ...[
                  const SizedBox(height: 14),
                  _BudgetBar(
                    budget: trip.budget!,
                    spent: trip.budgetSpent,
                    colorScheme: colorScheme,
                  ),
                ],
                if (trip.vibeTags.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: trip.vibeTags
                        .take(3)
                        .map((tag) => Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: colorScheme.primaryContainer.withAlpha(60),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '#$tag',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.primary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ))
                        .toList(),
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

class _BudgetBar extends StatelessWidget {
  const _BudgetBar({
    required this.budget,
    required this.spent,
    required this.colorScheme,
  });

  final double budget;
  final double spent;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    final progress = budget > 0 ? (spent / budget).clamp(0.0, 1.0) : 0.0;
    final progressColor = progress > 0.8
        ? const Color(0xFFEF5350)
        : progress > 0.6
            ? const Color(0xFFFFB74D)
            : colorScheme.primary;

    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '₹${spent.toStringAsFixed(0)} spent',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
            ),
            Text(
              '₹${budget.toStringAsFixed(0)} budget',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: progress,
            backgroundColor: colorScheme.outlineVariant.withAlpha(40),
            valueColor: AlwaysStoppedAnimation(progressColor),
            minHeight: 4,
          ),
        ),
      ],
    );
  }
}
