import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/map/data/directions_service.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/shared/models/stop.dart';

final tripStopsProvider =
    FutureProvider.family<List<Stop>, String>((ref, tripId) async {
  final repo = ref.watch(stopRepositoryProvider);
  return repo.getStopsForTrip(tripId);
});

/// Photo lookups this session (stopId -> URL, or null when the place has no
/// photos). The in-flight lookup is stored, so the cover and slideshow
/// providers — and re-runs after a stops refresh — share one Details call
/// per stop. A failed lookup is dropped, so a later run retries it.
final _sessionStopPhotos = <String, Future<String?>>{};

/// Lazily finds a Place photo for each of [stops] (stops with a placeId but
/// no stored photos) and persists it onto the stop via
/// [StopRepository.setPhotoUrls], so each stop costs one Place Details call
/// ever instead of one per launch. Returns one URL (or null) per stop, in
/// input order.
Future<List<String?>> _lookupStopPhotos(Ref ref, List<Stop> stops) {
  final placesService = ref.read(placesServiceProvider);
  final repo = ref.read(stopRepositoryProvider);
  return Future.wait(stops.map((stop) async {
    final lookup = _sessionStopPhotos[stop.id] ??=
        _fetchStopPhoto(placesService, repo, stop);
    try {
      return await lookup;
    } catch (e) {
      // Transient (network, quota): not remembered, so a later run retries.
      debugPrint('[TripPhotos] lookup failed for ${stop.id}: $e');
      if (identical(_sessionStopPhotos[stop.id], lookup)) {
        _sessionStopPhotos.remove(stop.id);
      }
      return null;
    }
  }));
}

/// The stop's first Place photo URL, or null when the place genuinely has
/// none (or no longer exists). Throws on transient failures.
Future<String?> _fetchStopPhoto(
  PlacesService placesService,
  StopRepository repo,
  Stop stop,
) async {
  final Map<String, dynamic> details;
  try {
    details = await placesService.getPlaceDetails(
      placeId: stop.placeId!,
      fields: PlaceFields.photos,
    );
  } on PlacesException catch (e) {
    // A place id Google no longer knows won't gain photos on a retry.
    if (e.message.contains('NOT_FOUND')) return null;
    rethrow;
  }
  final photos = details['photos'] as List?;
  final first = (photos != null && photos.isNotEmpty) ? photos.first : null;
  final photoRef = first is Map ? first['photo_reference'] as String? : null;
  final url = photoRef == null
      ? null
      : placesService.getPlacePhotoUrl(
          photoReference: photoRef,
          maxWidth: PlacePhotoUrls.large,
        );
  if (url != null) {
    // Best-effort: a view-only collaborator can't update stops (RLS), in
    // which case the session cache still prevents repeat lookups.
    unawaited(
      repo.setPhotoUrls(stop.id, [url]).catchError((Object e) {
        debugPrint('[TripPhotos] persist failed for ${stop.id}: $e');
      }),
    );
  }
  return url;
}

/// First photo URL from any stop of the trip, for use as trip card cover image.
/// Falls back to fetching from Google Places API if stops have placeId but no photos.
final tripCoverImageUrlProvider =
    FutureProvider.family<String?, String>((ref, tripId) async {
  final stops = await ref.watch(tripStopsProvider(tripId).future);

  // First pass: use existing photo URLs (free, no network).
  for (final stop in stops) {
    if (stop.photoUrls.isNotEmpty) return stop.photoUrls.first;
  }

  // Second pass: look up stops that have a Google placeId (an OSM place's
  // photo, if it has one, is already stored on the stop), a few in parallel
  // per round (latency) but stopping at the first round that yields a photo
  // (cost). Found photos are persisted, so this runs once per stop.
  const maxLookups = 6;
  const perRound = 3;
  final candidates = stops
      .where((s) => PlacesService.isGooglePlaceId(s.placeId))
      .take(maxLookups)
      .toList();
  for (var i = 0; i < candidates.length; i += perRound) {
    final round = candidates.skip(i).take(perRound).toList();
    final urls = await _lookupStopPhotos(ref, round);
    // Future.wait preserves order, so the first non-null keeps stop priority.
    for (final url in urls) {
      if (url != null) return url;
    }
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
    } else if (PlacesService.isGooglePlaceId(stop.placeId)) {
      needLookup.add(stop);
    }
  }

  // Top up via Places only if we don't already have a few photos. Found
  // photos are persisted onto the stops, so each stop is looked up once.
  const target = 6;
  if (urls.length < target && needLookup.isNotEmpty) {
    final candidates = needLookup.take(target - urls.length).toList();
    final fetched = await _lookupStopPhotos(ref, candidates);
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

/// Callers should pass a fixed (not live-GPS) centre: every distinct key is a
/// new search. autoDispose so abandoned keys don't pile up for the session;
/// PlacesService's own cache absorbs re-opens. Build keys with
/// [nearbyQueryFor] so nearby centres share one.
typedef NearbyQuery = ({double lat, double lng, String? category});

/// A [NearbyQuery] with its centre snapped to a 0.01° (~1 km) grid. The
/// search radius is tens of km, so the snap doesn't change the results, but
/// re-opening the sheet a few hundred metres on reuses the same key (and the
/// cached search) instead of billing a new Nearby Search.
NearbyQuery nearbyQueryFor({
  required double lat,
  required double lng,
  String? category,
}) =>
    (lat: _snap(lat), lng: _snap(lng), category: category);

double _snap(double degrees) => (degrees * 100).roundToDouble() / 100;

/// The trip map's nearby list for [NearbyQuery]: the OSM places table first
/// (free); Google Nearby Search only when it has fewer than
/// [osmNearbyMinResults] places for the request, or for categories it
/// doesn't hold (food, fuel, lodging, parking, markets). See
/// [osmFirstNearby].
final nearbyPlacesProvider =
    FutureProvider.autoDispose.family<List<Map<String, dynamic>>, NearbyQuery>(
        (ref, query) async {
  final service = ref.watch(placesServiceProvider);
  final osm = ref.watch(osmPlacesServiceProvider);
  return nearbyPlacesFor(places: service, osm: osm, query: query);
});

/// What [nearbyPlacesProvider] loads for [query] (testable without a
/// container).
Future<List<Map<String, dynamic>>> nearbyPlacesFor({
  required PlacesService places,
  required OsmPlacesService? osm,
  required NearbyQuery query,
}) {
  return osmFirstNearby(
    osm: osm,
    lat: query.lat,
    lng: query.lng,
    radiusMeters: AppConstants.defaultSearchRadius,
    filter: OsmCategoryFilter.forStopCategory(query.category),
    searchGoogle: () => places.searchNearby(
      lat: query.lat,
      lng: query.lng,
      radius: AppConstants.defaultSearchRadius,
      category: query.category,
    ),
  );
}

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

/// The origin must be a throttled anchor (see MapViewScreen), never the raw
/// GPS fix: each distinct key is a billed Distance Matrix request.
typedef StopTravelEstimateQuery = ({
  String tripId,
  double? originLat,
  double? originLng,
});

final stopTravelEstimatesProvider = FutureProvider.autoDispose
    .family<Map<String, StopTravelEstimate>, StopTravelEstimateQuery>(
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
