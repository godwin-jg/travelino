// Behavioural checks for plan application (food-only plans, meal stops) and
// AIRepository plan acceptance/repair. Pure Dart: fakes only, no network.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/ai/data/ai_repository.dart';
import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/map/data/directions_service.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';

String sse(String text, {String? finish}) => 'data: ${jsonEncode({
      'candidates': [
        {
          'content': {
            'role': 'model',
            'parts': [
              {'text': text},
            ],
          },
          'finishReason': ?finish,
        },
      ],
    })}\n\n';

http.StreamedResponse streamed(List<String> events, {int status = 200}) =>
    http.StreamedResponse(
      Stream.fromIterable(events.map(utf8.encode)),
      status,
    );

http.StreamedResponse jsonResp(Object body) =>
    http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(body))), 200);

Map<String, Object?> textResponse(String text, {String finish = 'STOP'}) => {
      'candidates': [
        {
          'content': {
            'role': 'model',
            'parts': [
              {'text': text},
            ],
          },
          'finishReason': finish,
        },
      ],
    };

// What a thinking model returns when reasoning used the whole cap.
Map<String, Object?> noPartsResponse() => {
      'candidates': [
        {
          'content': {'role': 'model'},
          'finishReason': 'MAX_TOKENS',
        },
      ],
    };

class Recorder {
  final paths = <String>[];
  final bodies = <Map<String, dynamic>>[];
  int get count => paths.length;
  int cap(int i) =>
      (bodies[i]['generationConfig'] as Map)['maxOutputTokens'] as int;
  String prompt(int i) =>
      (((bodies[i]['contents'] as List).first as Map)['parts'] as List)
          .map((p) => (p as Map)['text'])
          .join();
}

GeminiService makeService(
  Recorder r,
  FutureOr<http.StreamedResponse> Function(int n, http.BaseRequest req) on,
) {
  final client = MockClient.streaming((req, b) async {
    r.paths.add(req.url.path);
    r.bodies.add(jsonDecode(await utf8.decodeStream(b)) as Map<String, dynamic>);
    return on(r.count, req);
  });
  GenerativeModel m(String id) =>
      GenerativeModel(model: id, apiKey: 'k', httpClient: client);
  return GeminiService(
    expert: m('e'),
    workhorse: m('w'),
    budget: m('b'),
    planModelId: 'p',
    planBackupModelId: 'pb',
    plan: m('p'),
    planBackup: m('pb'),
  );
}

Stream<String> planStream(GeminiService g, {DateTime? deadline}) =>
    g.generatePlanStream(
      startLocation: 'A',
      endLocation: 'B',
      selectedPlaces: [
        {'place_id': 'ChIJfort', 'name': 'Fort', 'lat': 10.0, 'lng': 10.0},
      ],
      route: {'summary': 'r', 'distance_km': 10, 'duration_minutes': 20},
      durationDays: 1,
      deadline: deadline,
    );

final _now = DateTime(2026);
Trip trip({String status = 'draft', Map<String, dynamic>? itinerary}) => Trip(
      id: 't1',
      userId: 'u',
      startLocationName: 'A',
      startLat: 0,
      startLng: 0,
      endLocationName: 'B',
      endLat: 1,
      endLng: 1,
      budgetSpent: 0,
      status: status,
      vibeTags: const [],
      stayPreference: 'without',
      durationDays: 1,
      aiItinerary: itinerary,
      createdAt: _now,
      updatedAt: _now,
    );

const route = RouteOption(
  index: 0,
  polylinePoints: [],
  distance: '10 km',
  duration: '20 min',
  summary: 'r',
  distanceKm: 10,
  durationMinutes: 20,
);

Future<(List<Map<String, dynamic>>, Object?)> collect(
  Stream<Map<String, dynamic>> s,
) async {
  final values = <Map<String, dynamic>>[];
  Object? err;
  try {
    await for (final v in s) {
      values.add(v);
    }
  } catch (e) {
    err = e;
  }
  return (values, err);
}

// ── plan application fakes ──────────────────────────────────────────────
Stop st(String id, String name, double lat, double lng,
        {bool sel = true, int order = 0, String? placeId}) =>
    Stop(
      id: id, tripId: 't1', placeId: placeId, name: name, lat: lat, lng: lng,
      category: 'attraction', entryFee: 0, vibeTags: const [],
      isHiddenGem: false, isSelected: sel, orderIndex: order,
      photoUrls: const [], createdAt: _now, updatedAt: _now,
    );

class FakeStops implements StopRepository {
  FakeStops(this.stops);
  List<Stop> stops;
  int added = 0;
  @override
  Future<List<Stop>> getStopsForTrip(String tripId) async =>
      ([...stops]..sort((a, b) => a.orderIndex.compareTo(b.orderIndex)));
  @override
  Future<void> bulkSetSelection(List<String> ids,
      {required bool isSelected}) async {
    stops = [
      for (final x in stops)
        ids.contains(x.id) ? x.copyWith(isSelected: isSelected) : x,
    ];
  }

  @override
  Future<void> addStops(List<Stop> n) async {
    stops = [...stops, for (final x in n) x.copyWith(id: 'new${added++}')];
  }

  @override
  Future<void> reorderStops(String tripId, List<Stop> ordered) async {
    stops = [
      for (var i = 0; i < ordered.length; i++)
        stops.firstWhere((x) => x.id == ordered[i].id).copyWith(orderIndex: i),
    ];
  }

  @override
  Future<void> setPhotoUrls(String stopId, List<String> photoUrls) async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeTrips implements TripDetailRepository {
  @override
  Future<void> updateTripStatus(String id, String status) async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

// ── discovery fakes ─────────────────────────────────────────────────────
class FakeDirections extends DirectionsService {
  @override
  Future<DirectionsResult> getDirections({
    required LatLng origin,
    required LatLng destination,
    List<LatLng>? waypoints,
    bool alternatives = true,
  }) async =>
      const DirectionsResult(routes: []);
}

class FlakyPlaces extends PlacesService {
  FlakyPlaces(this.failWhen);
  final bool Function(int n) failWhen;
  int n = 0;
  @override
  Future<List<Map<String, dynamic>>> searchNearby({
    required double lat,
    required double lng,
    required double radius,
    String? category,
    List<String>? types,
    int maxPages = 1,
  }) async {
    n++;
    if (failWhen(n)) throw PlacesException('OVER_QUERY_LIMIT');
    return [
      {
        'place_id': 'id$n',
        'name': 'Place $n',
        'types': ['tourist_attraction'],
        'rating': 4.5,
        'user_ratings_total': 100,
        'geometry': {
          'location': {'lat': lat + n * 0.001, 'lng': lng},
        },
      },
    ];
  }
}

Map<String, dynamic> evt(String title, String type,
        {String? placeId, double? lat, double? lng, int day = 1, String? time, String? end}) =>
    {
      'day': day,
      'title': title,
      'type': type,
      'time': ?time,
      'end_time': ?end,
      'place_id': placeId,
      'lat': lat,
      'lng': lng,
    };

void main() {
  setUpAll(() {
    dotenv.testLoad(fileInput: 'GOOGLE_MAPS_API_KEY=k');
  });

  group('item1 food stops', () {
    const known = [
      PlanPlaceRef(name: 'Bademiya', placeId: 'R1', lat: 18.92, lng: 72.83),
      PlanPlaceRef(name: 'Cafe Mondegar', placeId: 'R2', lat: 18.927, lng: 72.832),
    ];
    test('food-only plan creates restaurant stops named after the place', () async {
      final repo = FakeStops([]);
      final svc = PlanApplicationService(repo, FakeTrips());
      final it = {
        'timeline': [
          evt('Depart', 'depart'),
          evt('Lunch at Bademiya', 'lunch', placeId: 'R1', lat: 18.92, lng: 72.83),
          evt('Snack', 'snack'),
          evt('Dinner at Mondegar', 'dinner', placeId: 'R2'),
          evt('Breakfast again', 'breakfast', placeId: 'R1', day: 2),
        ],
      };
      final r = await svc.applyItinerary(
          trip: trip(status: 'planned'), itinerary: it, knownPlaces: known, deselectUnplanned: true);
      expect(r.addedStops, 2);
      expect(r.totalPlannedStops, 2);
      final names = repo.stops.map((s) => s.name).toList();
      expect(names, ['Bademiya', 'Cafe Mondegar']);
      expect(repo.stops.every((s) => s.category == 'restaurant'), isTrue);
      expect(repo.stops.every((s) => s.entryFee == 0), isTrue);
      expect(repo.stops.map((s) => s.placeId), ['R1', 'R2']);
      expect(repo.stops[1].lat, 18.927);
      expect(svc.isItineraryApplied(itinerary: it, stops: repo.stops), isTrue);
      final again = await svc.applyItinerary(
          trip: trip(status: 'planned'), itinerary: it, knownPlaces: known, deselectUnplanned: true);
      expect(again.alreadySaved, isTrue);
    });

    test('meal with unknown place_id or none stays non-stop', () async {
      final repo = FakeStops([]);
      final svc = PlanApplicationService(repo, FakeTrips());
      final r = await svc.applyItinerary(trip: trip(status: 'planned'), itinerary: {
        'timeline': [
          evt('Lunch', 'lunch', placeId: 'ChIJother', lat: 18.927, lng: 72.832),
          evt('Cafe', 'snack', lat: 18.927, lng: 72.832),
        ],
      }, knownPlaces: known);
      expect(r.totalPlannedStops, 0);
      expect(repo.stops, isEmpty);
    });

    test('meal at an existing unselected stop selects it; plain meal keeps an extra', () async {
      final repo = FakeStops([
        st('a', 'Fort', 10, 10, order: 0),
        st('c', 'Cafe Mondegar', 18.927, 72.832, sel: false, order: 1),
        st('x', 'Leopold', 18.9, 72.8, order: 2),
      ]);
      final svc = PlanApplicationService(repo, FakeTrips());
      final r = await svc.applyItinerary(trip: trip(status: 'planned'), deselectUnplanned: true, itinerary: {
        'timeline': [
          evt('Fort', 'attraction', lat: 10, lng: 10),
          evt('Lunch at Mondegar', 'lunch', placeId: 'existing_c'),
          evt('Leopold', 'dinner', lat: 18.9, lng: 72.8),
        ],
      });
      expect(r.reselectedStops, 1);
      expect(r.reusedStops, 2);
      expect(r.deselectedStops, 0);
      expect(repo.stops.firstWhere((s) => s.id == 'c').isSelected, isTrue);
      expect(repo.stops.firstWhere((s) => s.id == 'x').isSelected, isTrue);
    });

    test('attraction and meal on the same place dedupe', () async {
      final repo = FakeStops([]);
      final svc = PlanApplicationService(repo, FakeTrips());
      final r = await svc.applyItinerary(trip: trip(status: 'planned'), itinerary: {
        'timeline': [
          evt('Cafe Mondegar', 'attraction', placeId: 'R2'),
          evt('Coffee at Mondegar', 'snack', placeId: 'R2'),
        ],
      }, knownPlaces: known);
      expect(r.addedStops, 1);
      expect(repo.stops.single.name, 'Cafe Mondegar');
    });
  });

  group('item2/3 ai_repository', () {
    DiscoveredPlace cafe() => DiscoveredPlace(placeId: 'ChIJcafe', name: 'Cafe Mondegar', lat: 18.927, lng: 72.832,
        category: 'restaurant', onRouteIndices: const [0], distanceFromRouteKm: 0);

    test('generic "Cafe" lunch far away is not a visit -> fallback', () async {
      final r = Recorder();
      final plan = {'timeline': [evt('Cafe', 'lunch', time: '12:00', end: '13:00', lat: 19.5, lng: 73.5)]};
      final g = makeService(r, (n, req) => req.url.path.contains('stream')
          ? streamed([sse(jsonEncode(plan), finish: 'STOP')])
          : jsonResp(textResponse(jsonEncode(plan))));
      final repo = AIRepository(g, SupabaseClient('http://127.0.0.1:9', 'anon'));
      final (_, err) = await collect(repo.generatePlanStream(
          trip: trip(), stops: const [], route: route, selectedPlaces: [cafe()]));
      expect(r.count, 2);
      expect('$err', contains('incomplete plan'));
    });

    test('"Lunch at Cafe Mondegar" is a visit (no fallback)', () async {
      final r = Recorder();
      final plan = {'timeline': [evt('Lunch at Cafe Mondegar', 'lunch', time: '12:00', end: '13:00')]};
      final g = makeService(r, (_, _) => streamed([sse(jsonEncode(plan), finish: 'STOP')]));
      final repo = AIRepository(g, SupabaseClient('http://127.0.0.1:9', 'anon'));
      final (_, err) = await collect(repo.generatePlanStream(
          trip: trip(), stops: const [], route: route, selectedPlaces: [cafe()]));
      expect(r.count, 1);
      expect('$err', contains('could not be saved'));
    });

    test('repair keeps place_id/lat/lng from the original events', () async {
      final r = Recorder();
      final plan = {
        'timeline': [
          evt('Fort A', 'attraction', placeId: 'PA', lat: 10.0, lng: 10.0, time: '09:00', end: '10:00'),
          evt('Lunch at Fort Cafe', 'lunch', placeId: 'PC', lat: 10.001, lng: 10.0, time: '10:00', end: '10:30'),
          evt('Fort B', 'attraction', placeId: 'PB', lat: 10.5, lng: 10.0, time: '10:30', end: '11:30'),
          evt('Fort C', 'attraction', placeId: 'PCC', lat: 11.0, lng: 10.0, time: '11:30', end: '12:30'),
        ],
      };
      final repaired = {
        'timeline': [
          {'day': 1, 'title': 'Fort A', 'type': 'attraction', 'time': '08:00', 'end_time': '09:00'},
          {'day': 1, 'title': 'Lunch at Fort Cafe', 'type': 'lunch', 'time': '09:00', 'end_time': '09:30', 'place_id': 'WRONG'},
          {'day': 1, 'title': 'Drive', 'type': 'drive', 'time': '09:30', 'end_time': '10:45'},
          {'day': 1, 'title': 'Fort B', 'type': 'attraction', 'time': '10:45', 'end_time': '11:45', 'place_id': null, 'lat': 0, 'lng': 0},
          {'day': 1, 'title': 'Drive 2', 'type': 'drive', 'time': '11:45', 'end_time': '13:00'},
          {'day': 1, 'title': 'Fort C', 'type': 'attraction', 'time': '13:00', 'end_time': '14:00'},
        ],
      };
      final g = makeService(r, (n, req) => req.url.path.contains('models/b:')
          ? jsonResp(textResponse(jsonEncode(repaired)))
          : streamed([sse(jsonEncode(plan), finish: 'STOP')]));
      final repo = AIRepository(g, SupabaseClient('http://127.0.0.1:9', 'anon'));
      final (values, _) = await collect(repo.generatePlanStream(
          trip: trip(), stops: const [], route: route,
          selectedPlaces: [
            DiscoveredPlace(placeId: 'PA', name: 'Fort A', lat: 10, lng: 10, onRouteIndices: const [0], distanceFromRouteKm: 0),
          ]));
      expect(r.paths.any((p) => p.contains('models/b:')), isTrue, reason: 'repair ran');
      final tl = (values.last['timeline'] as List).cast<Map>();
      final byTitle = {for (final e in tl) e['title']: e};
      expect(byTitle['Fort A']!['time'], '08:00', reason: 'repair accepted');
      expect(byTitle['Fort A']!['place_id'], 'PA');
      expect(byTitle['Fort A']!['lat'], 10.0);
      expect(byTitle['Fort B']!['place_id'], 'PB');
      expect(byTitle['Fort B']!['lat'], 10.5);
      expect(byTitle['Fort C']!['place_id'], 'PCC');
      expect(byTitle['Lunch at Fort Cafe']!['place_id'], 'PC');
      expect(byTitle['Drive']!.containsKey('place_id'), isFalse);
    });
  });

  group('item4 gemini margin', () {
    test('50 s left -> no request', () async {
      final r = Recorder();
      final g = makeService(r, (_, _) => streamed([sse('{}', finish: 'STOP')]));
      await expectLater(
        planStream(g, deadline: DateTime.now().add(const Duration(seconds: 50))).join(),
        throwsA(isA<GeminiException>().having((e) => e.isTimeout, 'timeout', true)),
      );
      await expectLater(
        g.generatePlan(startLocation: 'A', endLocation: 'B', selectedPlaces: const [], route: const {},
            deadline: DateTime.now().add(const Duration(seconds: 50))),
        throwsA(isA<GeminiException>().having((e) => e.isTimeout, 'timeout', true)),
      );
      expect(r.count, 0);
    });
  });
}
