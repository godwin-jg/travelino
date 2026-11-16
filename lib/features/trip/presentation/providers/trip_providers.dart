import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/services/geocoding_service.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/core/services/notification_service.dart';
import 'package:travelino/core/services/trip_cache_service.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

export 'package:travelino/features/map/presentation/providers/map_providers.dart'
    show tripStopsProvider;

final tripDetailProvider =
    FutureProvider.family<Trip?, String>((ref, tripId) async {
  final cache = ref.watch(tripCacheServiceProvider);
  try {
    var trip = await ref.watch(tripDetailRepositoryProvider).getTrip(tripId);
    if (trip != null && trip.currency == null) {
      // One-shot backfill for older trips that predate the currency column.
      // Best-effort: failure leaves currency null, and the UI falls back to
      // the user's profile currency.
      final country = await ref
          .read(geocodingServiceProvider)
          .countryCodeForCoordinates(trip.startLat, trip.startLng);
      final detected = currencyForCountry(country);
      if (detected != null) {
        await ref
            .read(tripDetailRepositoryProvider)
            .updateCurrency(tripId, detected);
        trip = trip.copyWith(currency: detected);
      }
    }
    if (trip != null) cache.cacheTrip(trip);
    return trip;
  } catch (e) {
    final cached = cache.getCachedTrip(tripId);
    if (cached != null) return cached;
    rethrow;
  }
});

/// Sum of the selected stops' entry fees — what the budget UI shows as
/// "Spent". Derived from the stops on every read rather than stored, so it is
/// right no matter which screen added, removed or (de)selected a stop.
double selectedEntryFees(Iterable<Stop> stops) => stops
    .where((s) => s.isSelected)
    .fold<double>(0, (sum, s) => sum + s.entryFee);

/// Local clock hour after which a multi-day trip stops for the night.
const _dayEndHour = 20;

// The derived providers below are autoDispose: callers key them by freshly
// built lists (and sometimes DateTime.now()), so every rebuild makes a new
// family member. Kept alive, each one would leak for the rest of the session.

final estimatedArrivalTimesProvider = Provider.autoDispose.family<
    List<DateTime>,
    ({Trip trip, List<Stop> stops, DateTime departureTime})>((ref, args) {
  const avgSpeedKmh = 60.0;
  final locationService = ref.watch(locationServiceProvider);
  final selected = args.stops.where((s) => s.isSelected).toList()
    ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

  if (selected.isEmpty) return [];

  final arrivals = <DateTime>[];
  final days = args.trip.durationDays ?? 1;
  var day = 0;
  var dayStart = args.departureTime.toLocal();
  var currentTime = dayStart;
  var prevLat = args.trip.startLat;
  var prevLng = args.trip.startLng;

  for (final stop in selected) {
    final distKm =
        locationService.calculateDistance(prevLat, prevLng, stop.lat, stop.lng);
    final travel = Duration(minutes: (distKm / avgSpeedKmh * 60).round());
    var arrival = currentTime.add(travel);
    // Multi-day trips break overnight: a stop that would be reached after the
    // day ends is reached the next day instead, leaving at the same daily
    // start time as day 1.
    if (day < days - 1 && arrival.isAfter(_dayEnd(dayStart))) {
      day++;
      dayStart = DateTime(dayStart.year, dayStart.month, dayStart.day + 1,
          dayStart.hour, dayStart.minute);
      arrival = dayStart.add(travel);
    }
    arrivals.add(arrival);
    currentTime = arrival;
    if (stop.estimatedDurationMinutes != null) {
      currentTime =
          currentTime.add(Duration(minutes: stop.estimatedDurationMinutes!));
    }
    prevLat = stop.lat;
    prevLng = stop.lng;
  }

  return arrivals;
});

DateTime _dayEnd(DateTime dayStart) {
  final end =
      DateTime(dayStart.year, dayStart.month, dayStart.day, _dayEndHour);
  // A late departure still gets a full driving day.
  return end.isAfter(dayStart) ? end : dayStart.add(const Duration(hours: 12));
}

final fuelStopsNeededProvider = Provider.autoDispose.family<List<int>,
    ({Vehicle vehicle, Trip trip, List<Stop> stops})>((ref, args) {
  final locationService = ref.watch(locationServiceProvider);
  final tankCapacity = args.vehicle.fuelTankCapacityLiters;
  if (tankCapacity == null || tankCapacity <= 0) return [];

  final rangeKm = tankCapacity * args.vehicle.mileageKmPerLiter;
  final selected = args.stops.where((s) => s.isSelected).toList()
    ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

  if (selected.isEmpty) return [];

  final fuelStopIndices = <int>[];
  var distSinceRefuel = 0.0;
  var prevLat = args.trip.startLat;
  var prevLng = args.trip.startLng;

  for (var i = 0; i < selected.length; i++) {
    final stop = selected[i];
    final distKm =
        locationService.calculateDistance(prevLat, prevLng, stop.lat, stop.lng);
    distSinceRefuel += distKm;
    if (distSinceRefuel >= rangeKm * 0.8) {
      fuelStopIndices.add(i);
      distSinceRefuel = 0;
    }
    prevLat = stop.lat;
    prevLng = stop.lng;
  }

  return fuelStopIndices;
});

/// Lightweight snapshot of how far along a trip the user is. Derived live
/// from GPS + the ordered list of selected stops — no extra DB columns,
/// so it's effectively free to compute and survives app restarts naturally
/// because it's recomputed from whatever the user's current position is.
///
/// Intended for display in the active-trip hero, map progress header, and
/// any other "where am I on this trip?" UI. Heuristic, not exact:
/// it's monotonic enough for UX and robust to the user wandering off-route.
class TripProgress {
  const TripProgress({
    required this.totalStops,
    required this.visitedStops,
    required this.nextStopIndex,
    required this.nextStop,
    required this.distanceToNextKm,
    required this.progressFraction,
    required this.isStarted,
  });

  /// Number of selected stops on this trip (denominator for the bar).
  final int totalStops;

  /// Stops the user is deemed to have already passed.
  final int visitedStops;

  /// Index into the selected-stops list that the user is currently heading
  /// toward. null when the trip is complete or there are no stops.
  final int? nextStopIndex;

  /// The [Stop] the user is heading to next. null at trip end / empty trip.
  final Stop? nextStop;

  /// Crow-flies distance in km from the user to [nextStop]. null when no
  /// next stop or no GPS lock yet.
  final double? distanceToNextKm;

  /// Completion ratio between 0.0 and 1.0, used to drive the progress bar.
  /// Computed as `visitedStops / totalStops`.
  final double progressFraction;

  /// True once the user has actually moved toward the first stop — used by
  /// the UI to flip CTA copy between "Start trip" and "On the road".
  final bool isStarted;

  static const empty = TripProgress(
    totalStops: 0,
    visitedStops: 0,
    nextStopIndex: null,
    nextStop: null,
    distanceToNextKm: null,
    progressFraction: 0,
    isStarted: false,
  );
}

/// Compute live progress for a trip given the current user position.
///
/// The algorithm is a simple nearest-stop heuristic:
///
/// 1. Find the stop in the ordered `selected` list that is currently
///    closest to the user (Haversine crow-flies distance).
/// 2. If that stop is within [_arrivedRadiusKm] of the user → the user has
///    "arrived" at it. visited = nearestIdx + 1, next = next-in-list.
/// 3. Otherwise the user is en-route. visited = nearestIdx, next = that
///    same stop (because they're still approaching it).
///
/// This is intentionally stateless: restart the app, keep moving, the
/// progress catches up on the next GPS fix. It's not exact (a user who
/// truly skipped a stop would still see it marked as "visited" once they
/// pass the next one) but it's monotonic for normal linear trips, which
/// is all the UI needs.
final tripProgressProvider = Provider.autoDispose
    .family<TripProgress, ({Trip trip, List<Stop> stops})>((ref, args) {
  final selected = args.stops.where((s) => s.isSelected).toList()
    ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
  if (selected.isEmpty) return TripProgress.empty;

  final userPos = ref.watch(userLocationProvider);
  if (userPos == null) {
    // No GPS fix yet — show "nothing visited, next = first stop". This
    // lets the UI render the progress bar in a sensible default state
    // instead of flashing empty on every cold start.
    return TripProgress(
      totalStops: selected.length,
      visitedStops: 0,
      nextStopIndex: 0,
      nextStop: selected.first,
      distanceToNextKm: null,
      progressFraction: 0,
      isStarted: args.trip.startedAt != null,
    );
  }

  final locationService = ref.watch(locationServiceProvider);
  double minDist = double.infinity;
  int nearestIdx = 0;
  for (var i = 0; i < selected.length; i++) {
    final s = selected[i];
    final d = locationService.calculateDistance(
      userPos.latitude,
      userPos.longitude,
      s.lat,
      s.lng,
    );
    if (d < minDist) {
      minDist = d;
      nearestIdx = i;
    }
  }

  // "Arrived" threshold — tuned for GPS jitter (~30m urban, ~100m rural)
  // plus a margin for parking lots and the actual POI footprint. 300m
  // means a user pulling into a temple gate is counted as arrived.
  const arrivedRadiusKm = 0.3;
  final arrived = minDist <= arrivedRadiusKm;

  // If the user is more than 100 km from the nearest stop, they're not on
  // this route yet (e.g. browsing a trip from a different country). Don't
  // count any stops as visited in that case.
  const onRouteRadiusKm = 100.0;
  final nearRoute = minDist <= onRouteRadiusKm;

  final visited = nearRoute ? (arrived ? nearestIdx + 1 : nearestIdx) : 0;
  final nextIdx = nearRoute ? (arrived ? nearestIdx + 1 : nearestIdx) : 0;
  final Stop? nextStop = nextIdx < selected.length ? selected[nextIdx] : null;
  final distToNext = nextStop == null
      ? null
      : locationService.calculateDistance(
          userPos.latitude,
          userPos.longitude,
          nextStop.lat,
          nextStop.lng,
        );

  // Started heuristic: either the trip has an explicit start timestamp,
  // or the user has moved far enough from the trip origin that we're
  // confident they're on the road. The 1km sanity check keeps us from
  // claiming "on the road" when the user just opened the app at home.
  final distFromOrigin = locationService.calculateDistance(
    userPos.latitude,
    userPos.longitude,
    args.trip.startLat,
    args.trip.startLng,
  );
  final isStarted = args.trip.startedAt != null || distFromOrigin > 1.0;

  return TripProgress(
    totalStops: selected.length,
    visitedStops: visited.clamp(0, selected.length),
    nextStopIndex: nextIdx < selected.length ? nextIdx : null,
    nextStop: nextStop,
    distanceToNextKm: distToNext,
    progressFraction: selected.isEmpty
        ? 0
        : (visited / selected.length).clamp(0.0, 1.0).toDouble(),
    isStarted: isStarted,
  );
});

class TripPlanningState {
  const TripPlanningState({
    this.stops = const [],
    this.isLoading = false,
    this.hasLoaded = false,
    this.error,
  });

  final List<Stop> stops;
  final bool isLoading;
  final bool hasLoaded;
  final String? error;

  TripPlanningState copyWith({
    List<Stop>? stops,
    bool? isLoading,
    bool? hasLoaded,
    String? error,
  }) {
    return TripPlanningState(
      stops: stops ?? this.stops,
      isLoading: isLoading ?? this.isLoading,
      hasLoaded: hasLoaded ?? this.hasLoaded,
      error: error,
    );
  }
}

/// The stops editor (/trip/:id/edit). It mirrors [tripStopsProvider], the
/// list the plan view, map, drive mode, home and summary read: changes made
/// on any of those screens show up here, and every edit made here re-fetches
/// that list so the others pick it up too.
class TripPlanningNotifier extends StateNotifier<TripPlanningState> {
  TripPlanningNotifier(this._ref, this._tripId)
      : super(const TripPlanningState(isLoading: true));

  final Ref _ref;
  final String _tripId;

  /// Optimistic edits whose write hasn't settled. Server snapshots that
  /// arrive meanwhile may predate an edit, so they aren't applied; every
  /// edit re-fetches [tripStopsProvider] when it settles, so the latest list
  /// still lands once nothing is in flight.
  int _inFlight = 0;

  /// Reorders are written one at a time, in order, and a drag that has been
  /// superseded by a later one is skipped. Each write carries the full
  /// order, so two quick drags can't interleave their row updates.
  Future<void> _reorderQueue = Future.value();
  int _reorderSeq = 0;

  static List<Stop> _ordered(Iterable<Stop> stops) =>
      [...stops]..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

  void _onStops(AsyncValue<List<Stop>> next) {
    if (!mounted) return;
    if (next.isLoading) {
      // A refresh is in progress and the fresh list follows. A brand-new
      // editor shows the previous list meanwhile instead of a blank one.
      if (!state.hasLoaded && next.hasValue && _inFlight == 0) {
        state = state.copyWith(
          stops: _ordered(next.requireValue.where((s) => s.tripId == _tripId)),
          isLoading: true,
        );
      }
      return;
    }
    final cache = _ref.read(tripCacheServiceProvider);
    if (next.hasError) {
      // Keep showing the last good list rather than replacing it.
      if (state.hasLoaded && state.error == null) return;
      // Offline fallback, but never with another trip's stops: edits here
      // would hit that trip's rows. First the list the failed refresh kept,
      // then the per-trip cache.
      final previous = next.valueOrNull;
      final cached = cache.getCachedStops(_tripId);
      final fallback = previous != null
          ? previous.where((s) => s.tripId == _tripId)
          : (cached != null && cached.every((s) => s.tripId == _tripId)
              ? cached
              : null);
      if (fallback != null) {
        state = TripPlanningState(stops: _ordered(fallback), hasLoaded: true);
      } else {
        state = TripPlanningState(hasLoaded: true, error: next.error.toString());
      }
      return;
    }
    // Keep stops in route order. reorderStop reindexes by list position and
    // estimatedArrivalTimesProvider accumulates along orderIndex, so the
    // rendered list must match orderIndex for arrival times to read in
    // ascending order rather than appearing scrambled.
    final ordered =
        _ordered(next.requireValue.where((s) => s.tripId == _tripId));
    if (_inFlight == 0) {
      state = TripPlanningState(stops: ordered, hasLoaded: true);
    }
    // Best-effort: a cache failure must never surface from this listener.
    try {
      cache.cacheStops(_tripId, ordered);
    } catch (e) {
      debugPrint('Stop cache write failed for trip $_tripId: $e');
    }
  }

  /// Ends an optimistic edit and re-syncs every reader of [tripStopsProvider]
  /// with what the server now holds (also after a failure, which may have
  /// been partial).
  void _settle() {
    _inFlight--;
    _ref.invalidate(tripStopsProvider(_tripId));
  }

  /// Applies [change] to the current list. A no-op once the provider was
  /// disposed (e.g. invalidated) while a write was in flight.
  void _updateStops(List<Stop> Function(List<Stop> current) change) {
    if (mounted) state = state.copyWith(stops: change(state.stops));
  }

  // The edit methods below return false when the write failed. The local
  // change is then rolled back, and the caller tells the user.

  Future<bool> toggleSelection(String stopId) async {
    final stop = state.stops.where((s) => s.id == stopId).firstOrNull;
    if (stop == null) return true;
    final newValue = !stop.isSelected;
    _updateStops((current) => [
          for (final s in current)
            s.id == stopId ? s.copyWith(isSelected: newValue) : s,
        ]);

    _inFlight++;
    try {
      await _ref
          .read(stopRepositoryProvider)
          .toggleStopSelection(stopId, newValue);
      return true;
    } catch (_) {
      // Roll back only this stop, against the current list, so edits made
      // while the request was in flight survive.
      _updateStops((current) => [
            for (final s in current)
              s.id == stopId ? s.copyWith(isSelected: stop.isSelected) : s,
          ]);
      return false;
    } finally {
      _settle();
    }
  }

  Future<bool> reorderStop(int oldIndex, int newIndex) {
    final stops = [...state.stops];
    if (oldIndex == newIndex || oldIndex < 0 || oldIndex >= stops.length) {
      return Future.value(true);
    }
    final item = stops.removeAt(oldIndex);
    stops.insert(newIndex.clamp(0, stops.length), item);

    final reindexed = [
      for (var i = 0; i < stops.length; i++) stops[i].copyWith(orderIndex: i),
    ];
    _updateStops((_) => reindexed);

    _inFlight++;
    final ticket = ++_reorderSeq;
    final write = _reorderQueue.then((_) async {
      try {
        if (ticket == _reorderSeq) {
          await _ref
              .read(stopRepositoryProvider)
              .reorderStops(_tripId, reindexed);
        }
        return true;
      } catch (_) {
        return false;
      } finally {
        _settle();
      }
    });
    _reorderQueue = write;
    return write;
  }

  /// Bulk-toggle all stops of [category].
  /// Pass `null` to target every stop ("All").
  /// If every affected stop is already selected → deselects all; otherwise
  /// selects all. Single DB round-trip via [StopRepository.bulkSetSelection].
  Future<bool> bulkToggleCategory(String? category) async {
    final affected = state.stops
        .where((s) => category == null || s.category == category)
        .toList();
    if (affected.isEmpty) return true;

    final newValue = !affected.every((s) => s.isSelected);
    final previous = {for (final s in affected) s.id: s.isSelected};
    _updateStops((current) => [
          for (final s in current)
            previous.containsKey(s.id) ? s.copyWith(isSelected: newValue) : s,
        ]);

    _inFlight++;
    try {
      await _ref
          .read(stopRepositoryProvider)
          .bulkSetSelection(previous.keys.toList(), isSelected: newValue);
      return true;
    } catch (_) {
      _updateStops((current) => [
            for (final s in current)
              previous.containsKey(s.id)
                  ? s.copyWith(isSelected: previous[s.id])
                  : s,
          ]);
      return false;
    } finally {
      _settle();
    }
  }

  Future<bool> deleteStop(String stopId) async {
    final idx = state.stops.indexWhere((s) => s.id == stopId);
    if (idx == -1) return true;
    final removed = state.stops[idx];
    _updateStops((current) => [...current]..removeAt(idx));

    _inFlight++;
    try {
      await _ref.read(stopRepositoryProvider).deleteStop(stopId);
      return true;
    } catch (_) {
      // Put back just the deleted stop where it was.
      _updateStops((current) => current.any((s) => s.id == stopId)
          ? current
          : ([...current]..insert(idx.clamp(0, current.length), removed)));
      return false;
    } finally {
      _settle();
    }
  }

  /// Persists a status change. Returns false when the write failed, so the
  /// caller can tell the user and stay put instead of moving on as if it
  /// worked. Transitions the trip has already made are a successful no-op
  /// (see [TripDetailRepository.updateTripStatus]).
  Future<bool> updateTripStatus(String status) async {
    try {
      await _ref
          .read(tripDetailRepositoryProvider)
          .updateTripStatus(_tripId, status);
    } catch (e) {
      debugPrint('updateTripStatus($status) failed for trip $_tripId: $e');
      return false;
    }
    _ref.invalidate(tripDetailProvider(_tripId));
    _ref.invalidate(recentTripsProvider);
    if (status == 'completed') {
      // Meal and departure reminders only make sense while the trip runs.
      try {
        await NotificationService.instance.cancelTripReminders(_tripId);
      } catch (e) {
        debugPrint('cancelTripReminders failed for trip $_tripId: $e');
      }
    }
    return true;
  }
}

final tripPlanningProvider = StateNotifierProvider.family<TripPlanningNotifier,
    TripPlanningState, String>((ref, tripId) {
  final notifier = TripPlanningNotifier(ref, tripId);
  ref.listen<AsyncValue<List<Stop>>>(
    tripStopsProvider(tripId),
    (_, next) => notifier._onStops(next),
    fireImmediately: true,
  );
  return notifier;
});
