import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/core/services/places_service.dart';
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

final selectedRouteIndexProvider = StateProvider<int>((ref) => 0);

final mapTypeProvider = StateProvider<MapType>((ref) => MapType.normal);

final showPriceTagsProvider = StateProvider<bool>((ref) => true);
