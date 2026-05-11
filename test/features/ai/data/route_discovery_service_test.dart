import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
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

  @override
  Future<List<Map<String, dynamic>>> searchNearby({
    required double lat,
    required double lng,
    required double radius,
    String? category,
    List<String>? types,
    int maxPages = 1,
  }) async => results;
}

void main() {
  setUpAll(() async {
    try {
      await dotenv.load(fileName: '.env');
    } catch (_) {
      // .env may be missing in CI; tests that use FakePlacesService may fail
    }
  });

  group('RouteDiscoveryService', () {
    test('returns empty result when directions has no routes', () async {
      final directions = FakeDirectionsService(const DirectionsResult(routes: []));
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
      final directions = FakeDirectionsService(DirectionsResult(routes: [route1, route2]));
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

    test('discovers places from searchNearby and auto-selects must-visit', () async {
      final route = RouteInfo(
        polylinePoints: [
          const LatLng(12.97, 77.59),
          const LatLng(12.30, 76.65),
        ],
        distance: '150 km',
        duration: '2h 30m',
        summary: 'Direct',
      );
      final directions = FakeDirectionsService(DirectionsResult(routes: [route]));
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
      expect(result.places[0].isSelected, isTrue);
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
      final directions = FakeDirectionsService(DirectionsResult(routes: [route]));
      final placePayload = {
        'place_id': 'small-place',
        'name': 'Small Viewpoint',
        'geometry': {'location': {'lat': 12.2, 'lng': 76.5}},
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
  });
}
