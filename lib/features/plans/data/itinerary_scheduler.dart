import 'package:travelino/core/utils/geo_utils.dart';
import 'package:travelino/features/plans/data/builder_event.dart';

/// Turns a flat list of [BuilderEvent]s into the `ai_itinerary` JSON the rest
/// of the app renders, adopts and publishes — computing per-event times,
/// auto-inserting `drive` legs between adjacent geo-located places, and summing
/// totals. Pure, deterministic, no network: this is the "auto-schedule" the
/// manual builder runs.
///
/// Manual times are honoured when an event has [BuilderEvent.time] set; events
/// without a time are sequenced from the running clock, which starts each day
/// at `dayStarts[day]` (falling back to [defaultDayStartMinutes]). Calling with
/// events whose times were cleared yields a fully auto-scheduled plan.
class ItineraryScheduler {
  const ItineraryScheduler._();

  static const int defaultDayStartMinutes = 9 * 60; // 09:00

  /// Builds the timeline + totals. Each non-drive event carries a transient
  /// `_local_id` so the builder UI can map a rendered card back to its event;
  /// strip it before persisting with [stripTimeline].
  static Map<String, dynamic> build(
    List<BuilderEvent> events, {
    int dayStartMinutes = defaultDayStartMinutes,
    Map<int, int> dayStarts = const {},
  }) {
    final byDay = <int, List<BuilderEvent>>{};
    for (final e in events) {
      byDay.putIfAbsent(e.day, () => []).add(e);
    }
    final days = byDay.keys.toList()..sort();

    final timeline = <Map<String, dynamic>>[];
    double totalDistance = 0;
    double foodCost = 0;
    double entryCost = 0;
    var driveMinutesTotal = 0;
    // Sum over days of first start to last end (drives included).
    var tripMinutesTotal = 0;

    for (final day in days) {
      final dayEvents = byDay[day]!;
      var clock = dayStarts[day] ?? dayStartMinutes;
      int? dayFirst;
      int? dayLast;

      for (var i = 0; i < dayEvents.length; i++) {
        final e = dayEvents[i];
        final pinned = _parseHhmm(e.time);
        final start = pinned ?? clock;
        final end = start + e.durationMinutes;
        if (dayFirst == null || start < dayFirst) dayFirst = start;
        if (dayLast == null || end > dayLast) dayLast = end;

        timeline.add({
          '_local_id': e.localId,
          'day': day,
          'time': _hhmm(start),
          'end_time': _hhmm(end),
          'title': e.title,
          if (e.subtitle != null && e.subtitle!.isNotEmpty)
            'subtitle': e.subtitle,
          'type': e.type,
          'duration_minutes': e.durationMinutes,
          if (e.lat != null) 'lat': e.lat,
          if (e.lng != null) 'lng': e.lng,
          if (e.costEstimate != null) 'cost_estimate': e.costEstimate,
          if (e.tip != null && e.tip!.isNotEmpty) 'tip': e.tip,
          'is_hidden_gem': e.isHiddenGem,
        });

        if (e.costEstimate != null) {
          if (isMealEvent(e.type)) {
            foodCost += e.costEstimate!;
          } else {
            entryCost += e.costEstimate!;
          }
        }

        clock = end;

        // Insert a drive leg before the next event when both are geo-located
        // places on the same day (mirrors AIRepository._fillDriveGaps).
        if (i + 1 < dayEvents.length) {
          final next = dayEvents[i + 1];
          if (e.isPlace &&
              next.isPlace &&
              e.lat != null &&
              e.lng != null &&
              next.lat != null &&
              next.lng != null) {
            final km = haversineKm(e.lat!, e.lng!, next.lat!, next.lng!);
            if (km >= 0.3) {
              final mins = driveMinutes(km);
              timeline.add({
                'day': day,
                'time': _hhmm(clock),
                'end_time': _hhmm(clock + mins),
                'title': 'Drive to ${next.title}',
                'type': 'drive',
                'duration_minutes': mins,
                'distance_km': double.parse(km.toStringAsFixed(1)),
                'is_hidden_gem': false,
              });
              totalDistance += km;
              driveMinutesTotal += mins;
              clock += mins;
              if (clock > dayLast) dayLast = clock;
            }
          }
        }
      }
      if (dayFirst != null && dayLast != null) {
        tripMinutesTotal += dayLast - dayFirst;
      }
    }

    double hours(int minutes) => double.parse((minutes / 60).toStringAsFixed(1));
    final totalCost = foodCost + entryCost;
    return {
      'total_distance_km': double.parse(totalDistance.toStringAsFixed(1)),
      'total_driving_hours': hours(driveMinutesTotal),
      'total_trip_hours': hours(tripMinutesTotal),
      'total_cost_estimate': totalCost.round(),
      'recommended_days': days.isEmpty ? 1 : days.last,
      'timeline': timeline,
      'budget_breakdown': {
        'food': foodCost.round(),
        'entry_fees': entryCost.round(),
        'total': totalCost.round(),
      },
    };
  }

  /// Returns a copy of [itinerary] with the transient `_local_id` keys removed,
  /// ready to persist on the trip / publish as a template.
  static Map<String, dynamic> stripTimeline(Map<String, dynamic> itinerary) {
    final timeline = (itinerary['timeline'] as List?) ?? const [];
    final cleaned = timeline.map((e) {
      final m = Map<String, dynamic>.from(e as Map);
      m.remove('_local_id');
      return m;
    }).toList();
    return {...itinerary, 'timeline': cleaned};
  }

  /// Parses "HH:mm" into minutes since midnight; null when malformed.
  static int? parseHhmm(String? value) => _parseHhmm(value);

  static int? _parseHhmm(String? value) {
    if (value == null) return null;
    final parts = value.split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0].trim());
    final m = int.tryParse(parts[1].trim());
    if (h == null || m == null) return null;
    return h * 60 + m;
  }

  static String _hhmm(int minutes) {
    final m = minutes % (24 * 60); // wrap if a long day spills past midnight
    return '${(m ~/ 60).toString().padLeft(2, '0')}:'
        '${(m % 60).toString().padLeft(2, '0')}';
  }
}
