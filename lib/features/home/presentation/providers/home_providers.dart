import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/unsplash_service.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/plans/presentation/providers/plan_teaser_providers.dart';
import 'package:travelino/shared/models/trip.dart';

final recentTripsProvider = FutureProvider<List<Trip>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return const <Trip>[];

  final repo = ref.watch(tripRepositoryProvider);
  return repo.getRecentTrips(limit: 20);
});

/// Photo slideshow data for the home screen discovered-places carousel.
typedef PlacePhoto = ({
  String url,
  String placeName,
  String tripId,
  String? placeId,
  double lat,
  double lng,
});

final allTripPhotosProvider = FutureProvider<List<PlacePhoto>>((ref) async {
  final trips = await ref.watch(recentTripsProvider.future);
  final stopRepo = ref.watch(stopRepositoryProvider);
  final placesService = ref.watch(placesServiceProvider);

  final List<PlacePhoto> photos = [];
  for (final trip in trips) {
    final stops = await stopRepo.getStopsForTrip(trip.id);
    for (final stop in stops) {
      // Use existing photo URLs first
      if (stop.photoUrls.isNotEmpty) {
        photos.add((
          url: stop.photoUrls.first,
          placeName: stop.name,
          tripId: trip.id,
          placeId: stop.placeId,
          lat: stop.lat,
          lng: stop.lng,
        ));
        if (photos.length >= 15) return photos;
        continue;
      }
      // Fallback: fetch from Google Places API if stop has a placeId
      if (stop.placeId != null) {
        try {
          final details = await placesService.getPlaceDetails(
            placeId: stop.placeId!,
          );
          final apiPhotos = details['photos'] as List?;
          if (apiPhotos != null && apiPhotos.isNotEmpty) {
            final photoRef =
                (apiPhotos.first as Map<String, dynamic>)['photo_reference']
                    as String?;
            if (photoRef != null) {
              photos.add((
                url: placesService.getPlacePhotoUrl(
                  photoReference: photoRef,
                  maxWidth: 800,
                ),
                placeName: stop.name,
                tripId: trip.id,
                placeId: stop.placeId,
                lat: stop.lat,
                lng: stop.lng,
              ));
              if (photos.length >= 15) return photos;
            }
          }
        } catch (_) {
          // Skip this stop if API fails
        }
      }
    }
  }
  return photos;
});

/// Dynamically resolves a high-quality homepage hero image matching either the searched
/// destination, current city, active trip destination, or a beautiful general travel scenery.
final homeHeroImageUrlProvider =
    FutureProvider.family<String?, String?>((ref, destinationQuery) async {
  final unsplash = ref.watch(unsplashServiceProvider);

  // 1. If user is planning/searching a destination, show that city
  if (destinationQuery != null && destinationQuery.trim().isNotEmpty) {
    debugPrint('[homeHeroImageUrlProvider] Fetching image for selected destination: $destinationQuery');
    final url = await unsplash.getRandomPhotoUrl(query: destinationQuery);
    if (url != null) return url;
  }

  // 2. Next, check user's current resolved city
  final city = ref.watch(currentCityProvider).valueOrNull;
  if (city != null && city.name.isNotEmpty) {
    debugPrint('[homeHeroImageUrlProvider] Fetching image for current city: ${city.name}');
    final url = await unsplash.getRandomPhotoUrl(query: city.name);
    if (url != null) return url;
  }

  // 3. Next, check if there is an active/planned trip
  final recentTripsAsync = ref.watch(recentTripsProvider);
  final activeTrip = recentTripsAsync.whenOrNull(
    data: (trips) {
      for (final t in trips) {
        if (t.effectiveStatus == 'active') return t;
      }
      for (final t in trips) {
        if (t.effectiveStatus == 'planned') return t;
      }
      return null;
    },
  );
  if (activeTrip != null) {
    debugPrint('[homeHeroImageUrlProvider] Fetching image for active trip destination: ${activeTrip.endLocationName}');
    final url =
        await unsplash.getRandomPhotoUrl(query: activeTrip.endLocationName);
    if (url != null) return url;
  }

  // 4. Fallback to general travel scenery query
  debugPrint('[homeHeroImageUrlProvider] Fallback: Fetching general travel scenery image');
  return unsplash.getRandomPhotoUrl(query: 'nature travel scenery');
});
