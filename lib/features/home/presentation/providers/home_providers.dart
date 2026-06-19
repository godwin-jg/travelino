import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/unsplash_service.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/features/journal/data/journal_repository.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/plans/presentation/providers/plan_teaser_providers.dart';
import 'package:travelino/shared/models/journal_entry.dart';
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

// ---------------------------------------------------------------------------
// Journal memories — powers the home carousel and the /memories screen
// ---------------------------------------------------------------------------

typedef JournalMemory = ({
  JournalEntry entry,
  String tripId,
  String tripTitle,
});

typedef TripMemories = ({
  Trip trip,
  List<JournalEntry> entries,
});

/// Fetches up to 15 recent journal entries (with photos or text) across all
/// trips, newest first. Used by the home "Your memories" carousel.
final recentJournalMemoriesProvider = FutureProvider<List<JournalMemory>>((ref) async {
  final trips = await ref.watch(recentTripsProvider.future);
  final repo = ref.watch(journalRepositoryProvider);
  final List<JournalMemory> memories = [];
  for (final trip in trips) {
    if (memories.length >= 20) break;
    final entries = await repo.getEntriesForTrip(trip.id);
    final title = trip.title ??
        '${trip.startLocationName} → ${trip.endLocationName}';
    for (final e in entries) {
      final hasPhoto = e.entryType == 'photo' && e.photoUrl != null;
      final hasText = e.content != null && e.content!.isNotEmpty;
      if (hasPhoto || hasText) {
        memories.add((entry: e, tripId: trip.id, tripTitle: title));
      }
    }
  }
  memories.sort((a, b) => b.entry.recordedAt.compareTo(a.entry.recordedAt));
  return memories.take(15).toList();
});

/// All trips that have at least one journal entry, grouped and sorted newest
/// trip first. Used by MemoriesScreen.
final memoriesByTripProvider = FutureProvider<List<TripMemories>>((ref) async {
  final trips = await ref.watch(recentTripsProvider.future);
  final repo = ref.watch(journalRepositoryProvider);
  final List<TripMemories> result = [];
  for (final trip in trips) {
    final entries = await repo.getEntriesForTrip(trip.id);
    final rich = entries.where((e) {
      if (e.entryType == 'photo') return e.photoUrl != null;
      return e.content != null && e.content!.isNotEmpty;
    }).toList();
    if (rich.isNotEmpty) result.add((trip: trip, entries: rich));
  }
  return result;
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
