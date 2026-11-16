import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/features/plans/data/plan_privacy.dart';

/// The author's real start (Bengaluru, from GPS).
const _origin = (lat: 12.9716, lng: 77.5946);

Map<String, dynamic> _itinerary() => {
      'route_label': 'Current Location (12.9716, 77.5946) to Mysuru',
      'route_summary': 'Leave from 12.97, 77.59 before 7 am.',
      'custom_narrative': 'My flat is at 12.9716, 77.5946',
      'ai_narrative': 'A story about my home street',
      'private_notes': 'Spare key under the mat',
      'total_distance_km': 290,
      'budget_breakdown': {'food': 500, 'total': 900},
      'pro_tips': [
        'Leave My location early.',
        'Budget 12.50, 7.25 for snacks',
        'Visit Lalbagh (12.9507, 77.5848).',
      ],
      'pros_cons': {
        'pros': ['Near 77.59, 12.97 there is parking'],
        'cons': ['None'],
      },
      'warnings': ['Traffic near 12.97°N, 77.59°E at 9am'],
      'timeline': [
        {
          'type': 'depart',
          'time': '07:00',
          'title': 'Depart Current Location',
          'subtitle': 'From home',
          'tip': 'Gate code 1234',
          'lat': 12.9716,
          'lng': 77.5946,
          'notes': 'private',
        },
        {
          'type': 'attraction',
          'title': 'Cubbon Park',
          'lat': 12.9763,
          'lng': 77.5929,
        },
        {'type': 'lunch', 'title': 'Lunch', 'lat': 12.971, 'lng': 77.591},
        {
          'type': 'attraction',
          'title': 'Mysore Palace',
          'lat': 12.3052,
          'lng': 76.6552,
        },
        {
          'type': 'arrive',
          'title': 'Return to Current Location (12.97, 77.59).',
          'lat': '12.9716',
          'lng': '77.5946',
          'road_info': 'NH 275 via 12.97 77.59',
        },
      ],
    };

List<Map<String, dynamic>> _timeline(Map<String, dynamic> itinerary) =>
    (itinerary['timeline'] as List).cast<Map<String, dynamic>>();

/// Every string value (not key) anywhere inside [value].
Iterable<String> _strings(Object? value) sync* {
  if (value is String) {
    yield value;
  } else if (value is Map) {
    for (final v in value.values) {
      yield* _strings(v);
    }
  } else if (value is List) {
    for (final v in value) {
      yield* _strings(v);
    }
  }
}

void main() {
  group('PlanPrivacy.itinerary', () {
    test('returns null for a null itinerary', () {
      expect(PlanPrivacy.itinerary(null), isNull);
    });

    test('drops narratives and private keys, keeps public ones', () {
      final out = PlanPrivacy.itinerary(_itinerary())!;

      expect(out.containsKey('custom_narrative'), isFalse);
      expect(out.containsKey('ai_narrative'), isFalse);
      expect(out.containsKey('private_notes'), isFalse);
      expect(out['total_distance_km'], 290);
      expect(out['budget_breakdown'], {'food': 500, 'total': 900});
      expect(_timeline(out), hasLength(5));
      expect(_timeline(out).first.containsKey('notes'), isFalse);
    });

    test('without a private origin, coordinates and text are kept', () {
      final out = PlanPrivacy.itinerary(_itinerary())!;
      final depart = _timeline(out).first;

      expect(depart['lat'], 12.9716);
      expect(depart['lng'], 77.5946);
      expect(out['route_label'],
          'Current Location (12.9716, 77.5946) to Mysuru');
    });

    test('does not modify the input itinerary', () {
      final input = _itinerary();
      PlanPrivacy.itinerary(input,
          privateOrigin: _origin, publicStartName: 'Bengaluru');

      expect(input, _itinerary());
    });

    group('with a private origin', () {
      late Map<String, dynamic> out;
      late List<Map<String, dynamic>> timeline;

      setUp(() {
        out = PlanPrivacy.itinerary(_itinerary(),
            privateOrigin: _origin, publicStartName: 'Bengaluru')!;
        timeline = _timeline(out);
      });

      test('the depart event loses coordinates and free text', () {
        final depart = timeline[0];

        expect(depart.containsKey('lat'), isFalse);
        expect(depart.containsKey('lng'), isFalse);
        expect(depart.containsKey('subtitle'), isFalse);
        expect(depart.containsKey('tip'), isFalse);
        expect(depart['title'], 'Depart from Bengaluru');
        expect(depart['time'], '07:00');
      });

      test('an arrive event back at the origin loses its coordinates', () {
        final arrive = timeline[4];

        // String coordinates from the model are recognised too.
        expect(arrive.containsKey('lat'), isFalse);
        expect(arrive.containsKey('lng'), isFalse);
        expect(arrive['title'], 'Return to Bengaluru.');
        expect(arrive['road_info'], 'NH 275 via');
      });

      test('non-place events near the origin lose their coordinates', () {
        final lunch = timeline[2];

        expect(lunch.containsKey('lat'), isFalse);
        expect(lunch.containsKey('lng'), isFalse);
      });

      test('public places keep their coordinates, even near the origin', () {
        expect(timeline[1]['lat'], 12.9763);
        expect(timeline[1]['lng'], 77.5929);
        expect(timeline[3]['lat'], 12.3052);
        expect(timeline[3]['lng'], 76.6552);
      });

      test("scrubs 'Current Location (lat, lng)' from published text", () {
        expect(out['route_label'], 'Bengaluru to Mysuru');
        expect((out['pro_tips'] as List).first, 'Leave Bengaluru early.');
      });

      test('removes 2-decimal and reversed echoes of the origin', () {
        expect(out['route_summary'], 'Leave from before 7 am.');
        expect((out['pros_cons'] as Map)['pros'], ['Near there is parking']);
        expect(out['warnings'], ['Traffic near at 9am']);
      });

      test('removes other precise coordinate pairs, keeps plain numbers', () {
        final tips = out['pro_tips'] as List;

        expect(tips[1], 'Budget 12.50, 7.25 for snacks');
        expect(tips[2], 'Visit Lalbagh.');
        expect(out['budget_breakdown'], {'food': 500, 'total': 900});
      });

      test('no published string still names or echoes the origin', () {
        for (final text in _strings(out)) {
          expect(text, isNot(contains('Current Location')));
          expect(text, isNot(contains('My location')));
          expect(text, isNot(contains('12.97')));
          expect(text, isNot(contains('77.59')));
        }
      });
    });

    test('falls back to a neutral label without a public start name', () {
      final out =
          PlanPrivacy.itinerary(_itinerary(), privateOrigin: _origin)!;

      expect(_timeline(out).first['title'], 'Depart');
      expect(out['route_label'], 'the start to Mysuru');
    });
  });

  group('PlanPrivacy.publicStart', () {
    Future<({String name, double lat, double lng})> start(
      String name, {
      double lat = 12.9716,
      double lng = 77.5946,
      Future<String?> Function(double lat, double lng)? cityLookup,
    }) =>
        PlanPrivacy.publicStart(
          startName: name,
          startLat: lat,
          startLng: lng,
          endName: 'Mysuru',
          endLat: 12.2958,
          endLng: 76.6394,
          cityLookup: cityLookup ?? (_, _) async => 'Bengaluru',
        );

    test('a GPS start is renamed to its city and coarsened', () async {
      final result = await start('Current Location');

      expect(result.name, 'Bengaluru');
      expect(result.lat, 13.0);
      expect(result.lng, 77.6);
    });

    test('a searched start keeps its name but not its exact point', () async {
      final result = await start('Indiranagar, Bengaluru');

      expect(result.name, 'Indiranagar, Bengaluru');
      expect(result.lat, 13.0);
      expect(result.lng, 77.6);
    });

    test('a GPS start whose city is unknown collapses onto the destination',
        () async {
      final missing = await start('My location', cityLookup: (_, _) async => null);
      final failing = await start('',
          cityLookup: (_, _) async => throw Exception('offline'));

      for (final result in [missing, failing]) {
        expect(result.name, 'Mysuru');
        expect(result.lat, 12.2958);
        expect(result.lng, 76.6394);
      }
    });

    test('a start next to the destination is published as the destination',
        () async {
      final result =
          await start('Current Location', lat: 12.30, lng: 76.64);

      expect(result.name, 'Mysuru');
      expect(result.lat, 12.2958);
    });
  });
}
