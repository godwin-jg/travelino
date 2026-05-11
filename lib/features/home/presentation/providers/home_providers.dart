import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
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
