import 'package:flutter/material.dart';
import 'package:travelino/features/map/data/predictive_service.dart';

class BestTimeCard extends StatelessWidget {
  const BestTimeCard({
    super.key,
    required this.placeId,
    required this.predictiveService,
    this.category,
    this.openingHours,
  });

  final String placeId;
  final PredictiveService predictiveService;
  final String? category;
  final Map<String, dynamic>? openingHours;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bestTime =
        predictiveService.getBestTimeToVisit(placeId, category: category);
    final weekdayRec =
        predictiveService.getWeekdayRecommendation(category: category);
    final hourlyLevels = predictiveService.getHourlyCrowdLevels(
      placeId,
      category: category,
      openingHours: openingHours,
    );

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.schedule_rounded,
                    size: 20,
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Best Time to Visit',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        'Visit at ${bestTime.format(context)}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _CrowdChart(hourlyLevels: hourlyLevels),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.lightbulb_outline_rounded,
                    size: 16,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      weekdayRec,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_getCategoryTip(category) != null) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.tertiaryContainer
                      .withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.tips_and_updates_rounded,
                      size: 16,
                      color: theme.colorScheme.tertiary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _getCategoryTip(category)!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.tertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String? _getCategoryTip(String? category) {
    final cat = category?.toLowerCase() ?? '';
    if (cat.contains('temple') || cat.contains('place_of_worship')) {
      return 'Arrive early at temples for the morning pooja ceremony';
    }
    if (cat.contains('beach')) {
      return 'Sunrise and sunset offer the best light and fewer crowds';
    }
    if (cat.contains('museum')) {
      return 'Weekday afternoons are ideal for a quieter museum experience';
    }
    if (cat.contains('waterfall')) {
      return 'Visit during monsoon season for the most spectacular views';
    }
    if (cat.contains('viewpoint') || cat.contains('mountain')) {
      return 'Clear mornings offer the best visibility and photo opportunities';
    }
    return null;
  }
}

class _CrowdChart extends StatelessWidget {
  const _CrowdChart({required this.hourlyLevels});

  final Map<int, CrowdLevel> hourlyLevels;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = hourlyLevels.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Crowd Levels by Hour',
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 60,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: entries.map((entry) {
              final height = _barHeight(entry.value);
              final color = _barColor(entry.value);
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: Tooltip(
                    message:
                        '${_formatHour(entry.key)}: ${_crowdLabel(entry.value)}',
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 300),
                          height: height,
                          decoration: BoxDecoration(
                            color: color,
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(3),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('6am',
                style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant, fontSize: 9)),
            Text('12pm',
                style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant, fontSize: 9)),
            Text('6pm',
                style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant, fontSize: 9)),
            Text('10pm',
                style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant, fontSize: 9)),
          ],
        ),
      ],
    );
  }

  double _barHeight(CrowdLevel level) => switch (level) {
        CrowdLevel.low => 12,
        CrowdLevel.moderate => 25,
        CrowdLevel.busy => 40,
        CrowdLevel.veryBusy => 52,
      };

  Color _barColor(CrowdLevel level) => switch (level) {
        CrowdLevel.low => const Color(0xFF4CAF50),
        CrowdLevel.moderate => const Color(0xFFFFC107),
        CrowdLevel.busy => const Color(0xFFFF9800),
        CrowdLevel.veryBusy => const Color(0xFFF44336),
      };

  String _crowdLabel(CrowdLevel level) => switch (level) {
        CrowdLevel.low => 'Quiet',
        CrowdLevel.moderate => 'Moderate',
        CrowdLevel.busy => 'Busy',
        CrowdLevel.veryBusy => 'Very Busy',
      };

  String _formatHour(int hour) {
    if (hour == 0 || hour == 12) return hour == 0 ? '12am' : '12pm';
    return hour < 12 ? '${hour}am' : '${hour - 12}pm';
  }
}
