import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';

void main() {
  group('DiscoveredPlace', () {
    test('isMustVisit is true when rating >= 4 and userRatingsTotal >= 500', () {
      final place = DiscoveredPlace(
        placeId: 'p1',
        name: 'Temple',
        lat: 12.0,
        lng: 77.0,
        onRouteIndices: [0],
        distanceFromRouteKm: 2,
        rating: 4.5,
        userRatingsTotal: 600,
      );
      expect(place.isMustVisit, isTrue);
    });

    test('isMustVisit is false when rating < 4', () {
      final place = DiscoveredPlace(
        placeId: 'p1',
        name: 'Temple',
        lat: 12.0,
        lng: 77.0,
        onRouteIndices: [0],
        distanceFromRouteKm: 2,
        rating: 3.5,
        userRatingsTotal: 600,
      );
      expect(place.isMustVisit, isFalse);
    });

    test('isMustVisit is false when userRatingsTotal < 500', () {
      final place = DiscoveredPlace(
        placeId: 'p1',
        name: 'Temple',
        lat: 12.0,
        lng: 77.0,
        onRouteIndices: [0],
        distanceFromRouteKm: 2,
        rating: 4.5,
        userRatingsTotal: 100,
      );
      expect(place.isMustVisit, isFalse);
    });

    test('copyWith updates only isSelected', () {
      final place = DiscoveredPlace(
        placeId: 'p1',
        name: 'Temple',
        lat: 12.0,
        lng: 77.0,
        onRouteIndices: [0],
        distanceFromRouteKm: 2,
        isSelected: false,
      );
      final updated = place.copyWith(isSelected: true);
      expect(updated.isSelected, isTrue);
      expect(updated.placeId, equals(place.placeId));
    });

    test('toPromptJson contains name, lat, lng, category, rating, review_count', () {
      final place = DiscoveredPlace(
        placeId: 'p1',
        name: 'Mysore Palace',
        lat: 12.3,
        lng: 76.65,
        category: 'museum',
        rating: 4.7,
        userRatingsTotal: 12000,
        onRouteIndices: [0, 1],
        distanceFromRouteKm: 1.5,
      );
      final json = place.toPromptJson();
      expect(json['name'], 'Mysore Palace');
      expect(json['lat'], 12.3);
      expect(json['lng'], 76.65);
      expect(json['category'], 'museum');
      expect(json['rating'], 4.7);
      expect(json['review_count'], 12000);
    });
  });

  group('RouteOption', () {
    test('toPromptJson contains route_index, summary, distance, duration', () {
      const option = RouteOption(
        index: 1,
        polylinePoints: [],
        distance: '450 km',
        duration: '6h 30m',
        summary: 'Via NH44',
        distanceKm: 450,
        durationMinutes: 390,
      );
      final json = option.toPromptJson();
      expect(json['route_index'], 1);
      expect(json['summary'], 'Via NH44');
      expect(json['distance'], '450 km');
      expect(json['duration'], '6h 30m');
      expect(json['distance_km'], 450);
      expect(json['duration_minutes'], 390);
    });
  });

  group('RouteDiscoveryResult', () {
    test('holds routes and places', () {
      const result = RouteDiscoveryResult(
        routes: [],
        places: [],
      );
      expect(result.routes, isEmpty);
      expect(result.places, isEmpty);

      final place = DiscoveredPlace(
        placeId: 'p1',
        name: 'X',
        lat: 0,
        lng: 0,
        onRouteIndices: [0],
        distanceFromRouteKm: 0,
      );
      const route = RouteOption(
        index: 0,
        polylinePoints: [],
        distance: '100 km',
        duration: '2h',
        summary: 'Direct',
        distanceKm: 100,
        durationMinutes: 120,
      );
      final result2 = RouteDiscoveryResult(
        routes: [route],
        places: [place],
      );
      expect(result2.routes.length, 1);
      expect(result2.places.length, 1);
    });
  });
}
