import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/map/data/directions_service.dart';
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

  // First pass: use existing photo URLs (free, no network).
  for (final stop in stops) {
    if (stop.photoUrls.isNotEmpty) return stop.photoUrls.first;
  }

  // Second pass: fetch from Places API for stops that have a placeId. Run a
  // bounded number of lookups *in parallel* (instead of one-at-a-time, which
  // made the trips screen wait on a chain of round-trips on first load), then
  // pick the first stop — in original order — that yields a photo.
  final placesService = ref.read(placesServiceProvider);
  const maxLookups = 6;
  final candidates =
      stops.where((s) => s.placeId != null).take(maxLookups).toList();
  if (candidates.isEmpty) return null;

  final urls = await Future.wait(candidates.map((stop) async {
    try {
      final details = await placesService.getPlaceDetails(placeId: stop.placeId!);
      final photos = details['photos'] as List?;
      if (photos != null && photos.isNotEmpty) {
        final photoRef =
            (photos.first as Map<String, dynamic>)['photo_reference'] as String?;
        if (photoRef != null) {
          return placesService.getPlacePhotoUrl(
            photoReference: photoRef,
            maxWidth: 800,
          );
        }
      }
    } catch (_) {
      // Ignore this candidate and let the others race.
    }
    return null;
  }));

  // Future.wait preserves order, so the first non-null keeps stop priority.
  for (final url in urls) {
    if (url != null) return url;
  }
  return null;
});

/// All usable photo URLs across a trip's stops — backs the home active-trip
/// card's auto-rotating slideshow. Existing stop photos first (free), then a
/// bounded number of parallel Places lookups to top up the set.
final tripPhotoUrlsProvider =
    FutureProvider.family<List<String>, String>((ref, tripId) async {
  final stops = await ref.watch(tripStopsProvider(tripId).future);

  final urls = <String>[];
  final needLookup = <Stop>[];
  for (final stop in stops) {
    if (stop.photoUrls.isNotEmpty) {
      urls.add(stop.photoUrls.first);
    } else if (stop.placeId != null) {
      needLookup.add(stop);
    }
  }

  // Top up via Places only if we don't already have a few photos.
  const target = 6;
  if (urls.length < target && needLookup.isNotEmpty) {
    final placesService = ref.read(placesServiceProvider);
    final candidates = needLookup.take(target - urls.length).toList();
    final fetched = await Future.wait(candidates.map((stop) async {
      try {
        final details =
            await placesService.getPlaceDetails(placeId: stop.placeId!);
        final photos = details['photos'] as List?;
        if (photos != null && photos.isNotEmpty) {
          final photoRef =
              (photos.first as Map<String, dynamic>)['photo_reference']
                  as String?;
          if (photoRef != null) {
            return placesService.getPlacePhotoUrl(
              photoReference: photoRef,
              maxWidth: 800,
            );
          }
        }
      } catch (_) {
        // Skip this candidate.
      }
      return null;
    }));
    for (final url in fetched) {
      if (url != null) urls.add(url);
    }
  }

  return urls;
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

class StopTravelEstimate {
  const StopTravelEstimate({
    required this.durationText,
    required this.distanceText,
    required this.durationMinutes,
  });

  final String durationText;
  final String distanceText;
  final int durationMinutes;
}

typedef StopTravelEstimateQuery = ({
  String tripId,
  double? originLat,
  double? originLng,
});

final stopTravelEstimatesProvider =
    FutureProvider.family<Map<String, StopTravelEstimate>, StopTravelEstimateQuery>(
  (ref, query) async {
    final stops = await ref.watch(tripStopsProvider(query.tripId).future);
    if (stops.isEmpty) return const {};

    final selected = stops.where((s) => s.isSelected).toList()
      ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
    if (selected.isEmpty) return const {};

    final originLat = query.originLat;
    final originLng = query.originLng;
    if (originLat == null || originLng == null) return const {};

    final destinationLatLng =
        selected.map((s) => LatLng(s.lat, s.lng)).toList(growable: false);
    final directions = ref.read(directionsServiceProvider);
    final locationService = ref.read(locationServiceProvider);

    try {
      final estimates = await directions.getTravelEstimates(
        origin: LatLng(originLat, originLng),
        destinations: destinationLatLng,
      );

      final byStopId = <String, StopTravelEstimate>{};
      for (var i = 0; i < selected.length && i < estimates.length; i++) {
        final estimate = estimates[i];
        if (estimate == null) continue;
        byStopId[selected[i].id] = StopTravelEstimate(
          durationText: estimate.durationText,
          distanceText: estimate.distanceText,
          durationMinutes: estimate.durationMinutes,
        );
      }
      if (byStopId.isNotEmpty) return byStopId;
    } catch (_) {
      // Fall through to heuristic estimate if Distance Matrix is unavailable.
    }

    // Heuristic fallback to keep the UI populated when API quota/network fails.
    const avgSpeedKmh = 45.0;
    final fallback = <String, StopTravelEstimate>{};
    for (final stop in selected) {
      final km =
          locationService.calculateDistance(originLat, originLng, stop.lat, stop.lng);
      final mins = ((km / avgSpeedKmh) * 60).round().clamp(1, 24 * 60);
      fallback[stop.id] = StopTravelEstimate(
        durationText: mins >= 60
            ? '${mins ~/ 60}h ${mins % 60}m'
            : '${mins}m',
        distanceText: km >= 1 ? '${km.toStringAsFixed(1)} km' : '${(km * 1000).round()} m',
        durationMinutes: mins,
      );
    }
    return fallback;
  },
);
