import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/data/route_discovery_service.dart';

/// Snapshot of in-flight discovery work. Emitted incrementally while a
/// `discoverAlongRoute` call is running so the loading screen can show
/// real progress (places streaming in, probe counter) instead of a generic
/// spinner. Reset to the empty value when discovery starts or completes.
class DiscoveryProgress {
  const DiscoveryProgress({
    this.places = const [],
    this.probesDone = 0,
    this.probesTotal = 0,
  });

  final List<DiscoveredPlace> places;
  final int probesDone;
  final int probesTotal;

  static const empty = DiscoveryProgress();
}

class DiscoveryProgressNotifier extends StateNotifier<DiscoveryProgress> {
  DiscoveryProgressNotifier() : super(DiscoveryProgress.empty);

  void reset() => state = DiscoveryProgress.empty;

  void addPlace(DiscoveredPlace place) {
    state = DiscoveryProgress(
      places: [...state.places, place],
      probesDone: state.probesDone,
      probesTotal: state.probesTotal,
    );
  }

  void setProgress(int done, int total) {
    state = DiscoveryProgress(
      places: state.places,
      probesDone: done,
      probesTotal: total,
    );
  }
}

final discoveryProgressProvider = StateNotifierProvider.family<
    DiscoveryProgressNotifier, DiscoveryProgress, String>(
  (ref, tripId) => DiscoveryProgressNotifier(),
);

class RouteDiscoveryNotifier
    extends StateNotifier<AsyncValue<RouteDiscoveryResult?>> {
  RouteDiscoveryNotifier(this._service, this._progress)
      : super(const AsyncData(null));

  final RouteDiscoveryService _service;
  final DiscoveryProgressNotifier _progress;

  Future<void> discover({
    required LatLng origin,
    required LatLng destination,
    List<LatLng>? waypoints,
    List<String> vibeTags = const [],
    double radiusMeters = 25000.0,
  }) async {
    state = const AsyncLoading();
    _progress.reset();
    try {
      final result = await _service.discoverAlongRoute(
        origin: origin,
        destination: destination,
        existingWaypoints: waypoints,
        vibeTags: vibeTags,
        searchRadiusMeters: radiusMeters,
        onPlaceDiscovered: _progress.addPlace,
        onProbeProgress: _progress.setProgress,
      );
      state = AsyncData(result);
    } catch (e, st) {
      state = AsyncError(e, st);
    }
  }

  void clear() {
    state = const AsyncData(null);
    _progress.reset();
  }
}

final routeDiscoveryProvider =
    StateNotifierProvider.family<
      RouteDiscoveryNotifier,
      AsyncValue<RouteDiscoveryResult?>,
      String
    >((ref, tripId) {
      return RouteDiscoveryNotifier(
        ref.watch(routeDiscoveryServiceProvider),
        ref.watch(discoveryProgressProvider(tripId).notifier),
      );
    });

final selectedRouteIndexProvider =
    StateProvider.family<int, String>((ref, tripId) => 0);

class SelectedPlacesNotifier extends StateNotifier<List<DiscoveredPlace>> {
  SelectedPlacesNotifier() : super([]);

  void setPlaces(List<DiscoveredPlace> places) {
    state = places;
  }

  void togglePlace(String placeId) {
    state = [
      for (final p in state)
        if (p.placeId == placeId) p.copyWith(isSelected: !p.isSelected) else p,
    ];
  }

  void selectAll() {
    state = [for (final p in state) p.copyWith(isSelected: true)];
  }

  void deselectAll() {
    state = [for (final p in state) p.copyWith(isSelected: false)];
  }

  void setSelectionWhere(
    bool Function(DiscoveredPlace place) predicate,
    bool isSelected,
  ) {
    state = [
      for (final p in state)
        if (predicate(p)) p.copyWith(isSelected: isSelected) else p,
    ];
  }

  List<DiscoveredPlace> get selectedPlaces =>
      state.where((p) => p.isSelected).toList();
}

final selectedPlacesProvider =
    StateNotifierProvider.family<SelectedPlacesNotifier, List<DiscoveredPlace>, String>((ref, tripId) {
      return SelectedPlacesNotifier();
    });
