import 'dart:math' as math;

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

// ---------------------------------------------------------------------------
// Paginated trips (for the full "Your Trips" list)
// ---------------------------------------------------------------------------

enum PaginatedTripsStatus { loading, ready, error }

/// State for the infinite-scroll trips list. Pages of 20 are appended as the
/// user scrolls, so the list stays fast no matter how many trips exist.
class PaginatedTripsState {
  const PaginatedTripsState({
    this.trips = const [],
    this.status = PaginatedTripsStatus.loading,
    this.isLoadingMore = false,
    this.hasMore = true,
  });

  final List<Trip> trips;
  final PaginatedTripsStatus status;
  final bool isLoadingMore;
  final bool hasMore;

  PaginatedTripsState copyWith({
    List<Trip>? trips,
    PaginatedTripsStatus? status,
    bool? isLoadingMore,
    bool? hasMore,
  }) {
    return PaginatedTripsState(
      trips: trips ?? this.trips,
      status: status ?? this.status,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      hasMore: hasMore ?? this.hasMore,
    );
  }
}

class PaginatedTripsNotifier extends StateNotifier<PaginatedTripsState> {
  PaginatedTripsNotifier(this._repo) : super(const PaginatedTripsState()) {
    loadInitial();
  }

  final TripRepository _repo;
  static const int _pageSize = 20;

  // Holds the most recent optimistic removal so a swipe-to-delete can be undone
  // without a server round-trip.
  ({Trip trip, int index})? _lastRemoved;

  // IDs of trips that have been swiped-to-delete but not yet confirmed on the
  // server. Any refresh/loadMore that re-fetches from the DB filters these out
  // so the deleted trip doesn't flash back into view.
  final Set<String> _pendingDeleteIds = {};

  Future<void> loadInitial() async {
    state = const PaginatedTripsState(status: PaginatedTripsStatus.loading);
    try {
      final page = await _repo.getTripsPage(offset: 0, limit: _pageSize);
      state = PaginatedTripsState(
        trips: _filterPending(page),
        status: PaginatedTripsStatus.ready,
        hasMore: page.length == _pageSize,
      );
    } catch (_) {
      state = const PaginatedTripsState(
        status: PaginatedTripsStatus.error,
        hasMore: false,
      );
    }
  }

  Future<void> loadMore() async {
    if (state.isLoadingMore ||
        !state.hasMore ||
        state.status != PaginatedTripsStatus.ready) {
      return;
    }
    state = state.copyWith(isLoadingMore: true);
    try {
      final page = await _repo.getTripsPage(
        offset: state.trips.length,
        limit: _pageSize,
      );
      state = state.copyWith(
        trips: [...state.trips, ..._filterPending(page)],
        isLoadingMore: false,
        hasMore: page.length == _pageSize,
      );
    } catch (_) {
      state = state.copyWith(isLoadingMore: false);
    }
  }

  /// Reloads the first page. [silent] keeps the current list visible (no
  /// loading flash) — used when an external mutation triggers a refresh.
  Future<void> refresh({bool silent = false}) async {
    if (!silent) {
      state = const PaginatedTripsState(status: PaginatedTripsStatus.loading);
    }
    try {
      final page = await _repo.getTripsPage(offset: 0, limit: _pageSize);
      state = PaginatedTripsState(
        trips: _filterPending(page),
        status: PaginatedTripsStatus.ready,
        hasMore: page.length == _pageSize,
      );
    } catch (_) {
      if (!silent) {
        state = const PaginatedTripsState(
          status: PaginatedTripsStatus.error,
          hasMore: false,
        );
      }
    }
  }

  /// Removes a trip from the list immediately (so the dismissed widget leaves
  /// the tree) while the actual server delete is debounced behind an undo.
  void removeTripOptimistic(String tripId) {
    final idx = state.trips.indexWhere((t) => t.id == tripId);
    if (idx < 0) return;
    _lastRemoved = (trip: state.trips[idx], index: idx);
    _pendingDeleteIds.add(tripId);
    state = state.copyWith(trips: [...state.trips]..removeAt(idx));
  }

  void undoRemove() {
    final removed = _lastRemoved;
    if (removed == null) return;
    _pendingDeleteIds.remove(removed.trip.id);
    final list = [...state.trips];
    list.insert(removed.index.clamp(0, list.length), removed.trip);
    state = state.copyWith(trips: list);
    _lastRemoved = null;
  }

  void commitRemove(String tripId) {
    _lastRemoved = null;
    _pendingDeleteIds.remove(tripId);
  }

  /// Filters out any trips whose IDs are in the pending-delete set.
  List<Trip> _filterPending(List<Trip> trips) {
    if (_pendingDeleteIds.isEmpty) return trips;
    return trips.where((t) => !_pendingDeleteIds.contains(t.id)).toList();
  }
}

final paginatedTripsProvider =
    StateNotifierProvider<PaginatedTripsNotifier, PaginatedTripsState>((ref) {
  final notifier = PaginatedTripsNotifier(ref.watch(tripRepositoryProvider));
  // Reuse the app-wide invalidation network: every create / delete / adopt
  // already invalidates recentTripsProvider, so silently refresh the paged
  // list whenever it changes. Silent = no loading flash, keeps scroll sane.
  ref.listen(recentTripsProvider, (_, next) {
    if (next is AsyncData) notifier.refresh(silent: true);
  });
  return notifier;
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

/// Evocative, surreal, and "weird but true" visual queries.
/// Since Unsplash relies heavily on visual tags, these are optimized to pull
/// mind-blowing, alien-looking nature photography.
const _inspirationalHeroQueries = <String>[
  'bioluminescent beach night',
  'pink salt lake aerial',
  'crystal ice cave',
  'surreal desert landscape',
  'volcano eruption night',
  'glowing mushroom forest',
  'aurora borealis reflection',
  'alien looking landscape',
  'massive waterfall rainbow',
  'deep sea glowing',
  'colorful hot spring',
  'milky way desert',
  'surreal canyon formations',
  'frozen bubble lake',
  'giant redwood forest fog',
];

/// Dynamically resolves a high-quality homepage hero image. Inspiring travel
/// scenery is the default; the user's searched destination still takes
/// priority, and their active/planned trip is used only as a fallback.
final homeHeroImageUrlProvider =
    FutureProvider.family<String?, String?>((ref, destinationQuery) async {
  final unsplash = ref.watch(unsplashServiceProvider);

  // 1. Explicit intent — if the user is planning/searching a destination, show that.
  if (destinationQuery != null && destinationQuery.trim().isNotEmpty) {
    debugPrint('[homeHeroImageUrlProvider] Fetching image for selected destination: $destinationQuery');
    final url = await unsplash.getRandomPhotoUrl(query: destinationQuery);
    if (url != null) return url;
  }

  // 2. Default — an inspiring travel scene, picked completely at random.
  // Unsplash's /random endpoint guarantees a different photo every single time,
  // even if the same query is used. By randomizing the query too, we get 
  // infinite, N-limitless variations.
  final random = math.Random();
  final query = _inspirationalHeroQueries[
      random.nextInt(_inspirationalHeroQueries.length)];
  debugPrint('[homeHeroImageUrlProvider] Fetching inspirational scenery: $query');
  final inspoUrl = await unsplash.getRandomPhotoUrl(query: query);
  if (inspoUrl != null) return inspoUrl;

  // 3. Fallback — the user's active/planned trip destination.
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
    debugPrint('[homeHeroImageUrlProvider] Fallback to active trip destination: ${activeTrip.endLocationName}');
    final url =
        await unsplash.getRandomPhotoUrl(query: activeTrip.endLocationName);
    if (url != null) return url;
  }

  // 4. Last resort — generic travel scenery.
  debugPrint('[homeHeroImageUrlProvider] Fallback: Fetching general travel scenery image');
  return unsplash.getRandomPhotoUrl(query: 'nature travel scenery');
});
