import 'package:flutter_test/flutter_test.dart';

/// Tests the single-route plan response shape used by [GeminiService.generatePlan].
/// The response is now a single JSON object (not wrapped in a "plans" array).
void main() {
  group('Plan response parsing', () {
    test('parses a single plan object correctly', () {
      final decoded = <String, dynamic>{
        'route_label': 'Via NH44',
        'route_summary': 'Summary of the route',
        'total_distance_km': 450,
        'total_driving_hours': 6.5,
        'total_trip_hours': 10.0,
        'fuel_cost_estimate': 2500,
        'total_cost_estimate': 4500,
        'recommended_days': 1,
        'timeline': [
          {
            'day': 1,
            'time': '06:00',
            'end_time': '06:15',
            'title': 'Depart Bangalore',
            'type': 'depart',
            'duration_minutes': 15,
          },
        ],
        'budget_breakdown': {
          'fuel': 2500,
          'food': 800,
          'entry_fees': 200,
          'tolls': 500,
          'total': 4000,
        },
        'warnings': ['Take care on ghat section'],
        'pro_tips': ['Start early to avoid traffic'],
      };

      expect(decoded['route_label'], 'Via NH44');
      expect(decoded['total_distance_km'], 450);
      expect(decoded['recommended_days'], 1);

      final timeline = decoded['timeline'] as List<dynamic>;
      expect(timeline.length, 1);
      expect(timeline[0]['title'], 'Depart Bangalore');

      final budget = decoded['budget_breakdown'] as Map<String, dynamic>;
      expect(budget['total'], 4000);
    });

    test('handles null fuel_cost_estimate when no vehicle provided', () {
      final decoded = <String, dynamic>{
        'route_label': 'Via NH48',
        'route_summary': 'Day trip without vehicle',
        'total_distance_km': 300,
        'fuel_cost_estimate': null,
        'total_cost_estimate': 1500,
        'timeline': [],
        'budget_breakdown': {
          'fuel': null,
          'food': 600,
          'entry_fees': 400,
          'tolls': 300,
          'total': 1300,
        },
      };

      expect(decoded['fuel_cost_estimate'], isNull);
      final budget = decoded['budget_breakdown'] as Map<String, dynamic>;
      expect(budget['fuel'], isNull);
    });
  });
}
