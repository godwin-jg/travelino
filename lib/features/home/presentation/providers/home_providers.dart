import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/unsplash_service.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/home/data/memories_repository.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/shared/models/trip.dart';

export 'package:travelino/features/home/data/memories_repository.dart'
    show JournalMemory, TripMemories;

/// The 20 most recently updated trips the user owns or has joined.
final recentTripsProvider = FutureProvider<List<Trip>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return const <Trip>[];

  final repo = ref.watch(tripRepositoryProvider);
  return repo.getRecentTrips(limit: 20);
});

/// Trip totals (owned + joined) for profile stats. Unlike
/// [recentTripsProvider] it isn't capped at 20; re-runs whenever the trip
/// list is invalidated.
final tripStatsProvider =
    FutureProvider<({int total, int completed})>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return (total: 0, completed: 0);
  try {
    // Dependency only: re-run when the trip list changes.
    await ref.watch(recentTripsProvider.future);
  } catch (_) {}
  return ref.watch(tripRepositoryProvider).getTripCounts();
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

  // Trips swiped away but not yet deleted on the server, with the position
  // they had, so Undo (or a failed delete) can put them back. Keyed per trip
  // so quick successive swipes don't overwrite each other. Any refresh or
  // loadMore filters these out so they don't flash back into view.
  final Map<String, ({Trip trip, int index})> _pendingRemovals = {};

  // Deleted on the server this session; filtered out of any page that was
  // fetched before the delete landed.
  final Set<String> _deletedIds = {};

  Future<void> loadInitial() async {
    state = const PaginatedTripsState(status: PaginatedTripsStatus.loading);
    try {
      final page = await _repo.getTripsPage(offset: 0, limit: _pageSize);
      if (!mounted) return;
      state = PaginatedTripsState(
        trips: _filterPending(page),
        status: PaginatedTripsStatus.ready,
        hasMore: page.length == _pageSize,
      );
    } catch (_) {
      if (!mounted) return;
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
      // Swiped-but-not-yet-deleted trips still occupy rows on the server
      // inside the range already loaded, so skip past them too.
      final page = await _repo.getTripsPage(
        offset: state.trips.length + _pendingRemovals.length,
        limit: _pageSize,
      );
      if (!mounted) return;
      final loaded = {for (final t in state.trips) t.id};
      state = state.copyWith(
        trips: [
          ...state.trips,
          // De-dupe in case the list shifted on the server meanwhile.
          ..._filterPending(page).where((t) => !loaded.contains(t.id)),
        ],
        isLoadingMore: false,
        hasMore: page.length == _pageSize,
      );
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(isLoadingMore: false);
    }
  }

  /// Reloads from the top. [silent] keeps the current list visible (no
  /// loading flash) and re-fetches as deep as the user has already scrolled,
  /// so an external mutation doesn't cut the list back to its first page.
  Future<void> refresh({bool silent = false}) async {
    if (!silent) {
      state = const PaginatedTripsState(status: PaginatedTripsStatus.loading);
    }
    final limit = silent
        ? math.max(_pageSize, state.trips.length + _pendingRemovals.length)
        : _pageSize;
    try {
      final page = await _repo.getTripsPage(offset: 0, limit: limit);
      if (!mounted) return;
      state = PaginatedTripsState(
        trips: _filterPending(page),
        status: PaginatedTripsStatus.ready,
        hasMore: page.length == limit,
      );
    } catch (_) {
      if (!mounted) return;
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
  /// Each trip is tracked separately: finish it with [commitRemove] once the
  /// server delete succeeded, or [undoRemove] on Undo / a failed delete.
  void removeTripOptimistic(String tripId) {
    final idx = state.trips.indexWhere((t) => t.id == tripId);
    if (idx < 0) return;
    _pendingRemovals[tripId] = (trip: state.trips[idx], index: idx);
    state = state.copyWith(trips: [...state.trips]..removeAt(idx));
  }

  /// Puts back a trip removed with [removeTripOptimistic] — on Undo, or when
  /// its server delete failed. Without [tripId], restores the most recent
  /// removal.
  void undoRemove([String? tripId]) {
    final id = tripId ??
        (_pendingRemovals.isEmpty ? null : _pendingRemovals.keys.last);
    if (id == null) return;
    final removed = _pendingRemovals.remove(id);
    if (removed == null || state.trips.any((t) => t.id == id)) return;
    final list = [...state.trips];
    list.insert(removed.index.clamp(0, list.length), removed.trip);
    state = state.copyWith(trips: list);
  }

  /// Marks [tripId]'s server delete as done.
  void commitRemove(String tripId) {
    if (_pendingRemovals.remove(tripId) != null) _deletedIds.add(tripId);
  }

  /// Filters out trips that are pending deletion or already deleted.
  List<Trip> _filterPending(List<Trip> trips) {
    if (_pendingRemovals.isEmpty && _deletedIds.isEmpty) return trips;
    return trips
        .where(
          (t) =>
              !_pendingRemovals.containsKey(t.id) && !_deletedIds.contains(t.id),
        )
        .toList();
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

// ---------------------------------------------------------------------------
// Journal memories — powers the home carousel and the /memories screen
// ---------------------------------------------------------------------------

/// Up to 15 recent journal entries (with photos or text) across every trip
/// the user owns or has joined, newest first. Used by the home "Your
/// memories" carousel. Scoped to the user's trip ids (see
/// MemoriesRepository), not one request per trip; re-runs whenever the trip
/// list changes
/// (e.g. a trip and its entries were deleted). Journal mutations should
/// invalidate it.
final recentJournalMemoriesProvider =
    FutureProvider<List<JournalMemory>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return const <JournalMemory>[];
  try {
    // Dependency only: re-run when the trip list changes.
    await ref.watch(recentTripsProvider.future);
  } catch (_) {}
  return ref.watch(memoriesRepositoryProvider).getRecentMemories(limit: 15);
});

/// All trips that have at least one journal entry, grouped and sorted newest
/// trip first. Used by MemoriesScreen. Auto-disposed, so it is re-fetched
/// each time the screen opens and journal edits are never stale there.
final memoriesByTripProvider =
    FutureProvider.autoDispose<List<TripMemories>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return const <TripMemories>[];
  return ref.watch(memoriesRepositoryProvider).getMemoriesByTrip();
});

// ---------------------------------------------------------------------------
// Home hero photo
// ---------------------------------------------------------------------------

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

/// Today's inspiration query. Rotating by day (not per launch) matters: the
/// Unsplash key is shared by every install (demo tier: 50 requests/hour for
/// the whole app) and [UnsplashService] caches each query on device for
/// 24 h, so repeat cold starts on the same day make no request at all while
/// the hero still changes daily.
String _todaysHeroQuery() {
  final now = DateTime.now();
  final day = DateTime.utc(now.year, now.month, now.day)
          .millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;
  return _inspirationalHeroQueries[day % _inspirationalHeroQueries.length];
}

/// Home hero photo (with the attribution Unsplash requires wherever it is
/// shown). The user's selected destination takes priority; otherwise — or if
/// that lookup fails — today's inspiration photo. At most two lookups, both
/// usually served from the on-device cache; null means "use the bundled
/// asset".
final homeHeroPhotoProvider =
    FutureProvider.family<UnsplashPhoto?, String?>((ref, destinationQuery) async {
  final unsplash = ref.watch(unsplashServiceProvider);

  if (destinationQuery != null && destinationQuery.trim().isNotEmpty) {
    final photo = await unsplash.getRandomPhoto(query: destinationQuery);
    if (photo != null) return photo;
  }
  return unsplash.getRandomPhoto(query: _todaysHeroQuery());
});
