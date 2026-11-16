import 'package:flutter/material.dart';
import 'package:travelino/core/ui/ui.dart';
import 'package:travelino/core/utils/currency_utils.dart';

/// Aggregated stats for one day of an itinerary, derived from its events.
class PlanDaySummary {
  const PlanDaySummary({
    required this.day,
    required this.placeCount,
    required this.distanceKm,
    required this.cost,
  });

  final int day;
  final int placeCount;
  final double distanceKm;
  final double cost;

  /// Builds a summary from the raw timeline events belonging to a single day.
  factory PlanDaySummary.fromEvents(int day, List<Map<String, dynamic>> events) {
    const placeTypes = {
      'attraction',
      'viewpoint',
      'hidden_gem',
      'photo_op',
      'hotel',
    };
    var places = 0;
    var dist = 0.0;
    var cost = 0.0;
    for (final e in events) {
      if (placeTypes.contains(e['type'])) places++;
      dist += _asDouble(e['distance_km']) ?? 0;
      cost += _asDouble(e['cost_estimate']) ?? 0;
    }
    return PlanDaySummary(
      day: day,
      placeCount: places,
      distanceKm: dist,
      cost: cost,
    );
  }

  /// Saved and template itineraries are model output: numbers may arrive as
  /// `"12.5"`, `"₹1,200"` or "Free". Null (counted as 0) without a number.
  static double? _asDouble(Object? value) {
    if (value is num) return value.isFinite ? value.toDouble() : null;
    if (value is! String) return null;
    final match =
        RegExp(r'-?\d+(?:\.\d+)?').firstMatch(value.replaceAll(',', ''));
    final parsed = match == null ? null : double.tryParse(match.group(0)!);
    return parsed != null && parsed.isFinite ? parsed : null;
  }
}

/// Day header shown above each day's events. Renders "Day N" alongside compact
/// chips summarising stops / distance / estimated cost for that day. When
/// [single] is true (single-day plan) it renders a plain "Itinerary" title.
class PlanDayHeader extends StatelessWidget {
  const PlanDayHeader({
    super.key,
    required this.summary,
    this.single = false,
    this.currencyCode = 'USD',
    this.profileCurrencyCode = 'USD',
  });

  final PlanDaySummary summary;
  final bool single;
  final String currencyCode;
  final String profileCurrencyCode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final chips = <Widget>[
      if (summary.placeCount > 0)
        _chip(theme, Icons.place_rounded,
            '${summary.placeCount} ${summary.placeCount == 1 ? 'stop' : 'stops'}'),
      if (summary.distanceKm >= 1)
        _chip(theme, Icons.straighten_rounded,
            '${summary.distanceKm.toStringAsFixed(0)} km'),
      if (summary.cost > 0)
        _chip(
          theme,
          Icons.account_balance_wallet_rounded,
          formatPrice(summary.cost,
              currencyCode: currencyCode,
              profileCurrencyCode: profileCurrencyCode),
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          single ? 'Itinerary' : 'Day ${summary.day}',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w800,
            letterSpacing: -0.2,
          ),
        ),
        if (chips.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          Wrap(spacing: 8, runSpacing: 6, children: chips),
        ],
      ],
    );
  }

  Widget _chip(ThemeData theme, IconData icon, String label) {
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: colorScheme.onSurfaceVariant),
          const SizedBox(width: 5),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
