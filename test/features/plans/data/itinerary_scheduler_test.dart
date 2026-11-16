import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/features/plans/data/builder_event.dart';
import 'package:travelino/features/plans/data/itinerary_scheduler.dart';

/// Two days: a drive between two places on day 1, a pinned breakfast on day 2.
List<BuilderEvent> _events() => [
      BuilderEvent(
        localId: 'fort',
        day: 1,
        type: 'attraction',
        title: 'Fort',
        lat: 12.0,
        lng: 77.0,
        costEstimate: 100,
      ),
      BuilderEvent(
        localId: 'lake',
        day: 1,
        type: 'attraction',
        title: 'Lake',
        lat: 12.2, // ~22.2 km north of the fort
        lng: 77.0,
        durationMinutes: 90,
      ),
      BuilderEvent(
        localId: 'lunch',
        day: 1,
        type: 'lunch',
        title: 'Lunch',
        costEstimate: 250,
      ),
      BuilderEvent(
        localId: 'breakfast',
        day: 2,
        type: 'breakfast',
        title: 'Breakfast',
        durationMinutes: 30,
        costEstimate: 80,
        time: '08:30',
      ),
      BuilderEvent(
        localId: 'peak',
        day: 2,
        type: 'viewpoint',
        title: 'Peak',
        lat: 12.5,
        lng: 77.0,
        costEstimate: 20,
      ),
    ];

List<Map<String, dynamic>> _timeline(Map<String, dynamic> itinerary) =>
    (itinerary['timeline'] as List).cast<Map<String, dynamic>>();

void main() {
  group('ItineraryScheduler.build', () {
    late Map<String, dynamic> itinerary;

    setUp(() => itinerary = ItineraryScheduler.build(_events()));

    test('sums distance, driving, trip hours and days', () {
      expect(itinerary['total_distance_km'], 22.2);
      // One 30-minute drive (22.2 km at 45 km/h).
      expect(itinerary['total_driving_hours'], 0.5);
      // Day 1: 09:00-13:00 (240 min); day 2: 08:30-10:00 (90 min).
      expect(itinerary['total_trip_hours'], 5.5);
      expect(itinerary['recommended_days'], 2);
    });

    test('buckets meal costs as food and the rest as entry fees', () {
      expect(itinerary['budget_breakdown'], {
        'food': 330,
        'entry_fees': 120,
        'total': 450,
      });
      expect(itinerary['total_cost_estimate'], 450);
    });

    test('sequences times and inserts a drive only between places', () {
      final timeline = _timeline(itinerary);

      expect(
        [for (final e in timeline) '${e['day']} ${e['time']}-${e['end_time']} ${e['title']}'],
        [
          '1 09:00-10:00 Fort',
          '1 10:00-10:30 Drive to Lake',
          '1 10:30-12:00 Lake',
          '1 12:00-13:00 Lunch',
          '2 08:30-09:00 Breakfast',
          '2 09:00-10:00 Peak',
        ],
      );
      final drive = timeline[1];
      expect(drive['type'], 'drive');
      expect(drive['distance_km'], 22.2);
      expect(drive['duration_minutes'], 30);
      expect(drive.containsKey('_local_id'), isFalse);
    });

    test('unpinned days start at dayStarts, then dayStartMinutes', () {
      final events = [
        BuilderEvent(localId: 'a', day: 1, type: 'lunch', title: 'A'),
        BuilderEvent(localId: 'b', day: 2, type: 'dinner', title: 'B'),
      ];
      final timeline = _timeline(ItineraryScheduler.build(events,
          dayStartMinutes: 8 * 60, dayStarts: const {2: 18 * 60}));

      expect(timeline[0]['time'], '08:00');
      expect(timeline[1]['time'], '18:00');
    });

    test('places closer than 300 m get no drive leg', () {
      final events = [
        BuilderEvent(
            localId: 'a', day: 1, type: 'attraction', title: 'A',
            lat: 12.0, lng: 77.0),
        BuilderEvent(
            localId: 'b', day: 1, type: 'photo_op', title: 'B',
            lat: 12.001, lng: 77.0),
      ];
      final itinerary = ItineraryScheduler.build(events);

      expect(_timeline(itinerary).map((e) => e['type']),
          ['attraction', 'photo_op']);
      expect(itinerary['total_distance_km'], 0.0);
      expect(itinerary['total_driving_hours'], 0.0);
    });

    test('an empty plan has zero totals and one day', () {
      final itinerary = ItineraryScheduler.build(const []);

      expect(itinerary['timeline'], isEmpty);
      expect(itinerary['total_trip_hours'], 0.0);
      expect(itinerary['total_cost_estimate'], 0);
      expect(itinerary['recommended_days'], 1);
    });
  });

  test('stripTimeline removes the transient local ids', () {
    final stripped =
        ItineraryScheduler.stripTimeline(ItineraryScheduler.build(_events()));

    for (final e in _timeline(stripped)) {
      expect(e.containsKey('_local_id'), isFalse);
    }
    expect(stripped['total_trip_hours'], 5.5);
  });
}
