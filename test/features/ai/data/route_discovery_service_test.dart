import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/api_proxy.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/data/route_discovery_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/map/data/directions_service.dart';

/// Fake directions that return a configurable result (no network).
class FakeDirectionsService extends DirectionsService {
  FakeDirectionsService(this.result);

  final DirectionsResult result;

  @override
  Future<DirectionsResult> getDirections({
    required LatLng origin,
    required LatLng destination,
    List<LatLng>? waypoints,
    bool alternatives = true,
  }) async => result;
}

/// Fake places that return a configurable list (no network).
class FakePlacesService extends PlacesService {
  FakePlacesService(this.results);

  final List<Map<String, dynamic>> results;
  final radii = <double>[];
  final categories = <String?>[];

  @override
  Future<List<Map<String, dynamic>>> searchNearby({
    required double lat,
    required double lng,
    required double radius,
    String? category,
    List<String>? types,
    int maxPages = 1,
  }) async {
    radii.add(radius);
    categories.add(category);
    return results;
  }
}

/// Fake places whose every call is answered by [respond] (call index from 0).
class ScriptedPlacesService extends PlacesService {
  ScriptedPlacesService(this.respond);

  final List<Map<String, dynamic>> Function(int call) respond;
  var calls = 0;

  @override
  Future<List<Map<String, dynamic>>> searchNearby({
    required double lat,
    required double lng,
    required double radius,
    String? category,
    List<String>? types,
    int maxPages = 1,
  }) async =>
      respond(calls++);
}

const _quotaMessage =
    "You've reached today's limit for place searches. It resets at midnight UTC.";

/// What PlacesService throws when the proxy answers its quota 429.
PlacesException _quotaRefusal() => PlacesException(
      _quotaMessage,
      proxyError: ApiQuotaExceededException(
        bucket: 'places_nearby',
        scope: 'user',
        resetsAt: DateTime.utc(2026, 11, 18),
        message: _quotaMessage,
      ),
    );

Map<String, dynamic> _palace(int i) => {
      'place_id': 'palace-$i',
      'name': 'Palace $i',
      'geometry': {
        'location': {'lat': 12.9716 + i * 0.001, 'lng': 77.5946},
      },
      'types': ['tourist_attraction'],
      'rating': 4.5,
      'user_ratings_total': 900,
    };

/// A radial (city) discovery: 5 probes x 4 base types = 20 requests.
Future<RouteDiscoveryResult> _discoverCity(PlacesService places) =>
    RouteDiscoveryService(
      FakeDirectionsService(const DirectionsResult(routes: [])),
      places,
    ).discoverAlongRoute(
      origin: const LatLng(12.9716, 77.5946),
      destination: const LatLng(12.9716, 77.5946),
      searchRadiusMeters: 75000,
    );

void main() {
  setUpAll(() {
    // The fakes' super constructors read the Maps key from dotenv; a stub
    // keeps these offline tests independent of the real .env.
    dotenv.testLoad(fileInput: 'GOOGLE_MAPS_API_KEY=test\n');
  });

  group('RouteDiscoveryService', () {
    test('returns empty result when directions has no routes', () async {
      final directions = FakeDirectionsService(
        const DirectionsResult(routes: []),
      );
      final places = FakePlacesService([]);
      final service = RouteDiscoveryService(directions, places);

      final result = await service.discoverAlongRoute(
        origin: const LatLng(12.97, 77.59),
        destination: const LatLng(12.30, 76.65),
      );

      expect(result.routes, isEmpty);
      expect(result.places, isEmpty);
    });

    test('returns up to 3 routes with correct RouteOption data', () async {
      final route1 = RouteInfo(
        polylinePoints: [
          const LatLng(12.97, 77.59),
          const LatLng(12.30, 76.65),
        ],
        distance: '450 km',
        duration: '6h 30m',
        summary: 'Via NH44',
      );
      final route2 = RouteInfo(
        polylinePoints: [
          const LatLng(12.97, 77.59),
          const LatLng(12.30, 76.65),
        ],
        distance: '480 km',
        duration: '7h 0m',
        summary: 'Via NH48',
      );
      final directions = FakeDirectionsService(
        DirectionsResult(routes: [route1, route2]),
      );
      final places = FakePlacesService([]);
      final service = RouteDiscoveryService(directions, places);

      final result = await service.discoverAlongRoute(
        origin: const LatLng(12.97, 77.59),
        destination: const LatLng(12.30, 76.65),
      );

      expect(result.routes.length, 2);
      expect(result.routes[0].index, 0);
      expect(result.routes[0].summary, 'Via NH44');
      expect(result.routes[0].distance, '450 km');
      expect(result.routes[0].duration, '6h 30m');
      expect(result.routes[0].distanceKm, 450);
      expect(result.routes[0].durationMinutes, 390);

      expect(result.routes[1].index, 1);
      expect(result.routes[1].summary, 'Via NH48');
      expect(result.routes[1].distanceKm, 480);
      expect(result.routes[1].durationMinutes, 420);
    });

    test('discovers places from searchNearby without auto-selecting', () async {
      final route = RouteInfo(
        polylinePoints: [
          const LatLng(12.97, 77.59),
          const LatLng(12.30, 76.65),
        ],
        distance: '150 km',
        duration: '2h 30m',
        summary: 'Direct',
      );
      final directions = FakeDirectionsService(
        DirectionsResult(routes: [route]),
      );
      final placePayload = {
        'place_id': 'chIJxyz',
        'name': 'Mysore Palace',
        'geometry': {
          'location': {'lat': 12.305, 'lng': 76.653},
        },
        'types': ['museum', 'tourist_attraction'],
        'rating': 4.7,
        'user_ratings_total': 12000,
      };
      final places = FakePlacesService([placePayload]);
      final service = RouteDiscoveryService(directions, places);

      final result = await service.discoverAlongRoute(
        origin: const LatLng(12.97, 77.59),
        destination: const LatLng(12.30, 76.65),
      );

      expect(result.routes.length, 1);
      expect(result.places.length, 1);
      expect(result.places[0].placeId, 'chIJxyz');
      expect(result.places[0].name, 'Mysore Palace');
      expect(result.places[0].rating, 4.7);
      expect(result.places[0].userRatingsTotal, 12000);
      expect(result.places[0].isMustVisit, isTrue);
      expect(result.places[0].isSelected, isFalse);
      expect(result.places[0].onRouteIndices, [0]);
    });

    test('does not auto-select when not must-visit', () async {
      final route = RouteInfo(
        polylinePoints: [
          const LatLng(12.97, 77.59),
          const LatLng(12.30, 76.65),
        ],
        distance: '150 km',
        duration: '2h 30m',
        summary: 'Direct',
      );
      final directions = FakeDirectionsService(
        DirectionsResult(routes: [route]),
      );
      final placePayload = {
        'place_id': 'small-place',
        'name': 'Small Viewpoint',
        'geometry': {
          'location': {'lat': 12.2, 'lng': 76.5},
        },
        'types': ['point_of_interest'],
        'rating': 3.5,
        'user_ratings_total': 50,
      };
      final places = FakePlacesService([placePayload]);
      final service = RouteDiscoveryService(directions, places);

      final result = await service.discoverAlongRoute(
        origin: const LatLng(12.97, 77.59),
        destination: const LatLng(12.30, 76.65),
      );

      expect(result.places.length, 1);
      expect(result.places[0].isMustVisit, isFalse);
      expect(result.places[0].isSelected, isFalse);
    });

    test('single-destination discovery uses radial search radius and progress',
        () async {
      final directions = FakeDirectionsService(const DirectionsResult(routes: []));
      final places = FakePlacesService([
        {
          'place_id': 'cubbon',
          'name': 'Cubbon Park',
          'geometry': {
            'location': {'lat': 12.9763, 'lng': 77.5929},
          },
          'types': ['park', 'tourist_attraction'],
          'rating': 4.6,
          'user_ratings_total': 9000,
          'opening_hours': {'open_now': true},
          'price_level': 0,
          'photos': [
            {'photo_reference': 'photo-ref'},
          ],
        }
      ]);
      final service = RouteDiscoveryService(directions, places);
      final progress = <({int done, int total})>[];
      final discovered = <String>[];

      final result = await service.discoverAlongRoute(
        origin: const LatLng(12.9716, 77.5946),
        destination: const LatLng(12.9716, 77.5946),
        searchRadiusMeters: 75000,
        vibeTags: const ['Scenic'],
        onProbeProgress: (done, total) =>
            progress.add((done: done, total: total)),
        onPlaceDiscovered: (place) => discovered.add(place.placeId),
      );

      expect(result.routes, hasLength(1));
      expect(result.routes.first.summary, 'City Stay');
      expect(result.places, hasLength(1));
      expect(result.places.first.category, 'park');
      expect(result.places.first.photoReference, 'photo-ref');
      expect(result.places.first.openNow, isTrue);
      expect(result.places.first.priceLevel, 0);
      expect(discovered, ['cubbon']);
      expect(places.radii, isNotEmpty);
      expect(places.radii.toSet(), {50000.0});
      expect(progress.first, (done: 0, total: places.categories.length));
      expect(progress.last.done, progress.last.total);
    });

    test('filters non-tourist, low-quality, and malformed places', () async {
      final route = RouteInfo(
        polylinePoints: const [
          LatLng(12.97, 77.59),
          LatLng(12.30, 76.65),
        ],
        distance: '150 km',
        duration: '2h 30m',
        summary: 'Direct',
      );
      final directions = FakeDirectionsService(DirectionsResult(routes: [route]));
      final places = FakePlacesService([
        {
          'place_id': 'school',
          'name': 'Regular School',
          'geometry': {
            'location': {'lat': 12.5, 'lng': 77.0},
          },
          'types': ['school'],
          'rating': 4.8,
          'user_ratings_total': 1000,
        },
        {
          'place_id': 'bad-rating',
          'name': 'Poorly Rated View',
          'geometry': {
            'location': {'lat': 12.4, 'lng': 76.8},
          },
          'types': ['point_of_interest'],
          'rating': 3.0,
          'user_ratings_total': 200,
        },
        {
          'place_id': 'no-location',
          'name': 'No Location',
          'types': ['museum'],
        },
        {
          'place_id': 'historic-school',
          'name': 'Historic School Museum',
          'geometry': {
            'location': {'lat': 12.305, 'lng': 76.653},
          },
          'types': ['school', 'tourist_attraction'],
          'rating': 4.5,
          'user_ratings_total': 800,
        },
      ]);
      final service = RouteDiscoveryService(directions, places);

      final result = await service.discoverAlongRoute(
        origin: const LatLng(12.97, 77.59),
        destination: const LatLng(12.30, 76.65),
      );

      expect(result.places.map((p) => p.placeId), ['historic-school']);
      expect(result.places.first.category, 'attraction');
    });

    test('merges duplicate places across route alternatives', () async {
      final route1 = RouteInfo(
        polylinePoints: const [
          LatLng(12.97, 77.59),
          LatLng(12.30, 76.65),
        ],
        distance: '150 km',
        duration: '2h 30m',
        summary: 'Direct',
      );
      final route2 = RouteInfo(
        polylinePoints: const [
          LatLng(12.97, 77.59),
          LatLng(12.40, 76.90),
          LatLng(12.30, 76.65),
        ],
        distance: '160 km',
        duration: '2h 45m',
        summary: 'Scenic hill route',
      );
      final directions = FakeDirectionsService(
        DirectionsResult(routes: [route1, route2]),
      );
      final places = FakePlacesService([
        {
          'place_id': 'shared',
          'name': 'Shared Viewpoint',
          'geometry': {
            'location': {'lat': 12.305, 'lng': 76.653},
          },
          'types': ['natural_feature'],
          'rating': 4.2,
          'user_ratings_total': 700,
        },
      ]);
      final service = RouteDiscoveryService(directions, places);

      final result = await service.discoverAlongRoute(
        origin: const LatLng(12.97, 77.59),
        destination: const LatLng(12.30, 76.65),
      );

      expect(result.routes, hasLength(2));
      expect(result.places, hasLength(1));
      expect(result.places.first.onRouteIndices, containsAll([0, 1]));
      expect(result.places.first.category, 'nature');
    });
  });

  group('RouteDiscoveryService and the API proxy quota', () {
    test('a complete search has no notice', () async {
      final places = ScriptedPlacesService((i) => [_palace(i)]);

      final result = await _discoverCity(places);

      expect(places.calls, 20);
      expect(result.notice, isNull);
    });

    test('quota used up: the proxy message, no Retry, no further requests',
        () async {
      final places = ScriptedPlacesService((_) => throw _quotaRefusal());

      await expectLater(
        _discoverCity(places),
        throwsA(
          isA<PlaceSearchUnavailableException>()
              .having((e) => e.toString(), 'message', _quotaMessage)
              .having((e) => e.isQuotaExceeded, 'isQuotaExceeded', isTrue),
        ),
      );
      // Only the requests already in flight (5 at a time) were sent, not
      // all 20: every later one would be refused too.
      expect(places.calls, lessThanOrEqualTo(5));
    });

    test('quota runs out part-way: places so far plus the proxy message',
        () async {
      final places = ScriptedPlacesService(
        (i) => i < 6 ? [_palace(i)] : throw _quotaRefusal(),
      );

      final result = await _discoverCity(places);

      expect(result.places, hasLength(6));
      expect(result.notice, contains(_quotaMessage));
      expect(places.calls, lessThan(20));
    });

    test('network failures: the generic message, Retry offered, all tried',
        () async {
      final places = ScriptedPlacesService(
        (_) => throw PlacesException('Nearby search failed: offline'),
      );

      await expectLater(
        _discoverCity(places),
        throwsA(
          isA<PlaceSearchUnavailableException>()
              .having((e) => e.toString(), 'message',
                  PlaceSearchUnavailableException.defaultMessage)
              .having((e) => e.isQuotaExceeded, 'isQuotaExceeded', isFalse),
        ),
      );
      expect(places.calls, 20);
    });

    test('the quota message wins over a concurrent network error', () async {
      final places = ScriptedPlacesService(
        (i) => i == 0
            ? throw _quotaRefusal()
            : throw PlacesException('Nearby search failed: offline'),
      );

      await expectLater(
        _discoverCity(places),
        throwsA(isA<PlaceSearchUnavailableException>()
            .having((e) => e.toString(), 'message', _quotaMessage)),
      );
    });
  });
}
