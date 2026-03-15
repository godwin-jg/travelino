import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/shared/models/trip.dart';

class PlanConfirmScreen extends StatelessWidget {
  const PlanConfirmScreen({
    super.key,
    required this.trip,
    required this.plan,
    required this.stopsAdded,
  });

  final Trip trip;
  final Map<String, dynamic> plan;
  final int stopsAdded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final routeLabel = plan['route_label'] as String? ?? 'Your Trip';
    final totalDist = plan['total_distance_km'] as num? ?? 0;
    final totalTripHrs = plan['total_trip_hours'] as num? ?? 0;
    final totalCost = plan['total_cost_estimate'] as num?;
    final timeline = (plan['timeline'] as List<dynamic>?)?.length ?? 0;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            children: [
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: CircleAvatar(
                  backgroundColor: colorScheme.surfaceContainerHighest,
                  child: IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, size: 20),
                    onPressed: () => context.pop(),
                  ),
                ),
              ),
              const Spacer(flex: 2),

              Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colorScheme.primaryContainer,
                ),
                child: Icon(
                  Icons.check_rounded,
                  size: 44,
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(height: 24),

              Text(
                'Plan Ready!',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                routeLabel,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 32),

              // Stats row
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  color: colorScheme.surfaceContainerLow,
                  border: Border.all(color: colorScheme.outlineVariant.withAlpha(60)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _ConfirmStat(
                      icon: Icons.straighten_rounded,
                      value: '${totalDist.toStringAsFixed(0)} km',
                      label: 'Distance',
                    ),
                    Container(width: 1, height: 36, color: colorScheme.outlineVariant.withAlpha(80)),
                    _ConfirmStat(
                      icon: Icons.schedule_rounded,
                      value: '${totalTripHrs.toStringAsFixed(1)}h',
                      label: 'Trip Time',
                    ),
                    Container(width: 1, height: 36, color: colorScheme.outlineVariant.withAlpha(80)),
                    _ConfirmStat(
                      icon: Icons.place_rounded,
                      value: '$stopsAdded',
                      label: 'Stops',
                    ),
                    if (totalCost != null && totalCost > 0) ...[
                      Container(width: 1, height: 36, color: colorScheme.outlineVariant.withAlpha(80)),
                      _ConfirmStat(
                        icon: Icons.currency_rupee_rounded,
                        value: totalCost.toStringAsFixed(0),
                        label: 'Est. Cost',
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '$stopsAdded stops · $timeline events in your itinerary',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant.withAlpha(160),
                ),
              ),

              const Spacer(flex: 3),

              // Action buttons
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () {
                    // Pop back to trip detail, then navigate to drive mode
                    context.go('/trip/${trip.id}/drive');
                  },
                  icon: const Icon(Icons.navigation_rounded, size: 20),
                  label: const Text('Start Navigation Now'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    textStyle: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () {
                    // Go back to trip detail
                    context.go('/trip/${trip.id}');
                  },
                  icon: const Icon(Icons.bookmark_outline_rounded, size: 20),
                  label: const Text('Save for Later'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    textStyle: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              TextButton(
                onPressed: () => context.pop(),
                child: Text(
                  'Review Plan Again',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),

              const Spacer(),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConfirmStat extends StatelessWidget {
  const _ConfirmStat({
    required this.icon,
    required this.value,
    required this.label,
  });

  final IconData icon;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      children: [
        Icon(icon, size: 18, color: colorScheme.primary),
        const SizedBox(height: 6),
        Text(
          value,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
            fontSize: 10,
          ),
        ),
      ],
    );
  }
}
