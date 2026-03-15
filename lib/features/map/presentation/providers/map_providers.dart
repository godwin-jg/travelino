import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/map/data/directions_service.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/shared/models/stop.dart';

final tripStopsProvider =
    FutureProvider.family<List<Stop>, String>((ref, tripId) async {
  final repo = ref.watch(stopRepositoryProvider);
  return repo.getStopsForTrip(tripId);
});

typedef NearbyQuery = ({double lat, double lng, String? category});

final nearbyPlacesProvider =
    FutureProvider.family<List<Map<String, dynamic>>, NearbyQuery>(
        (ref, query) async {
  final service = ref.watch(placesServiceProvider);
  return service.searchNearby(
    lat: query.lat,
    lng: query.lng,
    radius: AppConstants.defaultSearchRadius,
    category: query.category,
  );
});

typedef CorridorQuery = ({double startLat, double startLng, double endLat, double endLng, String? category});

final corridorPlacesProvider =
    FutureProvider.family<List<Map<String, dynamic>>, CorridorQuery>(
        (ref, query) async {
  final service = ref.watch(placesServiceProvider);

  final points = _sampleCorridorPoints(
    query.startLat, query.startLng,
    query.endLat, query.endLng,
    numSamples: 5,
  );

  final allPlaces = <String, Map<String, dynamic>>{};
  for (final point in points) {
    try {
      final results = await service.searchNearby(
        lat: point.$1,
        lng: point.$2,
        radius: 50000,
        category: query.category,
      );
      for (final place in results) {
        final placeId = place['place_id'] as String?;
        if (placeId != null) {
          allPlaces[placeId] = place;
        }
      }
    } catch (_) {}
  }

  return allPlaces.values.toList();
});

List<(double, double)> _sampleCorridorPoints(
  double startLat, double startLng,
  double endLat, double endLng,
  {int numSamples = 5}
) {
  final points = <(double, double)>[];
  for (var i = 0; i <= numSamples; i++) {
    final t = i / numSamples;
    points.add((
      startLat + (endLat - startLat) * t,
      startLng + (endLng - startLng) * t,
    ));
  }
  return points;
}

final directionsProvider = FutureProvider.family<DirectionsResult,
    ({LatLng origin, LatLng destination, List<LatLng>? waypoints})>(
  (ref, params) async {
    final service = ref.watch(directionsServiceProvider);
    return service.getDirections(
      origin: params.origin,
      destination: params.destination,
      waypoints: params.waypoints,
    );
  },
);

final selectedRouteIndexProvider = StateProvider<int>((ref) => 0);

final mapTypeProvider = StateProvider<MapType>((ref) => MapType.normal);

final showPriceTagsProvider = StateProvider<bool>((ref) => true);
