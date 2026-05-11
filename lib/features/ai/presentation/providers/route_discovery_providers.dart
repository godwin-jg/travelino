import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/data/route_discovery_service.dart';

class RouteDiscoveryNotifier
    extends StateNotifier<AsyncValue<RouteDiscoveryResult?>> {
  RouteDiscoveryNotifier(this._service) : super(const AsyncData(null));

  final RouteDiscoveryService _service;

  Future<void> discover({
    required LatLng origin,
    required LatLng destination,
    List<LatLng>? waypoints,
    List<String> vibeTags = const [],
  }) async {
    state = const AsyncLoading();
    try {
      final result = await _service.discoverAlongRoute(
        origin: origin,
        destination: destination,
        existingWaypoints: waypoints,
        vibeTags: vibeTags,
      );
      state = AsyncData(result);
    } catch (e, st) {
      state = AsyncError(e, st);
    }
  }

  void clear() {
    state = const AsyncData(null);
  }
}

final routeDiscoveryProvider =
    StateNotifierProvider.family<
      RouteDiscoveryNotifier,
      AsyncValue<RouteDiscoveryResult?>,
      String
    >((ref, tripId) {
      return RouteDiscoveryNotifier(ref.watch(routeDiscoveryServiceProvider));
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
