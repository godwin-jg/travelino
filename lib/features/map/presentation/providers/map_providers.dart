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

/// First photo URL from any stop of the trip, for use as trip card cover image.
/// Falls back to fetching from Google Places API if stops have placeId but no photos.
final tripCoverImageUrlProvider =
    FutureProvider.family<String?, String>((ref, tripId) async {
  final stops = await ref.watch(tripStopsProvider(tripId).future);

  // First pass: use existing photo URLs
  for (final stop in stops) {
    if (stop.photoUrls.isNotEmpty) return stop.photoUrls.first;
  }

  // Second pass: fetch from Places API for stops that have a placeId
  final placesService = ref.read(placesServiceProvider);
  for (final stop in stops) {
    if (stop.placeId == null) continue;
    try {
      final details = await placesService.getPlaceDetails(placeId: stop.placeId!);
      final photos = details['photos'] as List?;
      if (photos != null && photos.isNotEmpty) {
        final ref = (photos.first as Map<String, dynamic>)['photo_reference'] as String?;
        if (ref != null) {
          return placesService.getPlacePhotoUrl(photoReference: ref, maxWidth: 800);
        }
      }
    } catch (_) {
      continue;
    }
  }
  return null;
});

/// Stop count for a trip (selected / total).
typedef StopCounts = ({int selected, int total});

final tripStopCountsProvider =
    FutureProvider.family<StopCounts, String>((ref, tripId) async {
  final stops = await ref.watch(tripStopsProvider(tripId).future);
  return (selected: stops.where((s) => s.isSelected).length, total: stops.length);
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
