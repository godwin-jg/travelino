import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/features/map/data/directions_service.dart';
import 'package:travelino/features/navigation/data/navigation_repository.dart';
import 'package:travelino/shared/models/stop.dart';

final activeTripIdProvider = StateProvider<String?>((ref) => null);

final currentPositionProvider = StreamProvider<Position>((ref) {
  final locationService = ref.watch(locationServiceProvider);
  return locationService.getLocationStream(distanceFilter: 5);
});

final nextStopProvider = FutureProvider<Stop?>((ref) async {
  final tripId = ref.watch(activeTripIdProvider);
  if (tripId == null) return null;

  final position = ref.watch(currentPositionProvider).valueOrNull;
  if (position == null) return null;

  final repo = ref.watch(navigationRepositoryProvider);
  return repo.getNextStop(tripId, position.latitude, position.longitude);
});

final remainingStopsProvider = FutureProvider<List<Stop>>((ref) async {
  final tripId = ref.watch(activeTripIdProvider);
  if (tripId == null) return [];

  final nextStop = ref.watch(nextStopProvider).valueOrNull;
  if (nextStop == null) return [];

  final repo = ref.watch(navigationRepositoryProvider);
  return repo.getRemainingStops(tripId, nextStop.orderIndex);
});

final etaProvider = FutureProvider<RouteInfo?>((ref) async {
  final position = ref.watch(currentPositionProvider).valueOrNull;
  final nextStop = ref.watch(nextStopProvider).valueOrNull;
  if (position == null || nextStop == null) return null;

  final directions = ref.watch(directionsServiceProvider);
  final result = await directions.getDirections(
    origin: LatLng(position.latitude, position.longitude),
    destination: LatLng(nextStop.lat, nextStop.lng),
    alternatives: false,
  );

  if (!result.hasRoutes) return null;
  return result.routes.first;
});

final distanceToNextStopProvider = Provider<double?>((ref) {
  final position = ref.watch(currentPositionProvider).valueOrNull;
  final nextStop = ref.watch(nextStopProvider).valueOrNull;
  if (position == null || nextStop == null) return null;

  final locationService = ref.watch(locationServiceProvider);
  return locationService.calculateDistance(
    position.latitude,
    position.longitude,
    nextStop.lat,
    nextStop.lng,
  );
});

final speedProvider = Provider<double>((ref) {
  final position = ref.watch(currentPositionProvider).valueOrNull;
  if (position == null || position.speed < 0) return 0;
  return position.speed * 3.6;
});

class RerouteState {
  const RerouteState({
    this.isLoading = false,
    this.suggestion,
    this.reason,
    this.dismissed = false,
  });

  final bool isLoading;
  final String? suggestion;
  final String? reason;
  final bool dismissed;

  RerouteState copyWith({
    bool? isLoading,
    String? suggestion,
    String? reason,
    bool? dismissed,
  }) {
    return RerouteState(
      isLoading: isLoading ?? this.isLoading,
      suggestion: suggestion ?? this.suggestion,
      reason: reason ?? this.reason,
      dismissed: dismissed ?? this.dismissed,
    );
  }
}

class NavigationNotifier extends StateNotifier<NavigationState> {
  NavigationNotifier(this._ref) : super(const NavigationState());

  final Ref _ref;

  Future<void> markCurrentStopArrived() async {
    final nextStop = _ref.read(nextStopProvider).valueOrNull;
    if (nextStop == null) return;

    state = state.copyWith(isProcessing: true);
    try {
      final repo = _ref.read(navigationRepositoryProvider);
      await repo.markStopVisited(nextStop.id);
      state = state.copyWith(
        isProcessing: false,
        visitedStopIds: {...state.visitedStopIds, nextStop.id},
      );
      _ref.invalidate(nextStopProvider);
      _ref.invalidate(remainingStopsProvider);
    } catch (e) {
      state = state.copyWith(isProcessing: false, error: e.toString());
    }
  }

  Future<void> skipCurrentStop() async {
    final nextStop = _ref.read(nextStopProvider).valueOrNull;
    if (nextStop == null) return;

    state = state.copyWith(
      isProcessing: true,
      skippedStopIds: {...state.skippedStopIds, nextStop.id},
    );

    try {
      final repo = _ref.read(navigationRepositoryProvider);
      await repo.markStopVisited(nextStop.id);
      state = state.copyWith(isProcessing: false);
      _ref.invalidate(nextStopProvider);
      _ref.invalidate(remainingStopsProvider);
    } catch (e) {
      state = state.copyWith(isProcessing: false, error: e.toString());
    }
  }

  Future<Stop?> addQuickStop(String category) async {
    final tripId = _ref.read(activeTripIdProvider);
    final position = _ref.read(currentPositionProvider).valueOrNull;
    if (tripId == null || position == null) return null;

    state = state.copyWith(isProcessing: true);
    try {
      final repo = _ref.read(navigationRepositoryProvider);
      final stop = await repo.addQuickStop(
        tripId,
        category,
        position.latitude,
        position.longitude,
      );
      state = state.copyWith(isProcessing: false);
      _ref.invalidate(nextStopProvider);
      _ref.invalidate(remainingStopsProvider);
      return stop;
    } catch (e) {
      state = state.copyWith(isProcessing: false, error: e.toString());
      return null;
    }
  }

  Future<Stop?> addQuickStopFromPlace(Map<String, dynamic> place) async {
    final tripId = _ref.read(activeTripIdProvider);
    if (tripId == null) return null;

    state = state.copyWith(isProcessing: true);
    try {
      final repo = _ref.read(navigationRepositoryProvider);
      final stop = await repo.addQuickStopFromPlace(tripId, place);
      state = state.copyWith(isProcessing: false);
      _ref.invalidate(nextStopProvider);
      _ref.invalidate(remainingStopsProvider);
      return stop;
    } catch (e) {
      state = state.copyWith(isProcessing: false, error: e.toString());
      return null;
    }
  }

  Future<void> requestReroute(String reason) async {
    final position = _ref.read(currentPositionProvider).valueOrNull;
    final remaining = _ref.read(remainingStopsProvider).valueOrNull;
    if (position == null || remaining == null || remaining.isEmpty) return;

    state = state.copyWith(
      reroute: const RerouteState(isLoading: true),
    );

    try {
      final gemini = _ref.read(geminiServiceProvider);
      final suggestion = await gemini.suggestReroute(
        currentLocation: {
          'lat': position.latitude,
          'lng': position.longitude,
        },
        remainingStops: remaining
            .map((s) => {
                  'name': s.name,
                  'lat': s.lat,
                  'lng': s.lng,
                  'category': s.category,
                })
            .toList(),
        reason: reason,
      );
      state = state.copyWith(
        reroute: RerouteState(
          suggestion: suggestion,
          reason: reason,
        ),
      );
    } catch (e) {
      state = state.copyWith(reroute: const RerouteState());
    }
  }

  void dismissReroute() {
    state = state.copyWith(
      reroute: state.reroute.copyWith(dismissed: true),
    );
    Future.delayed(const Duration(milliseconds: 300), () {
      if (mounted) {
        state = state.copyWith(reroute: const RerouteState());
      }
    });
  }

  void acceptReroute() {
    state = state.copyWith(reroute: const RerouteState());
    _ref.invalidate(nextStopProvider);
    _ref.invalidate(remainingStopsProvider);
    _ref.invalidate(etaProvider);
  }

  void clearError() {
    state = state.copyWith(error: null);
  }
}

class NavigationState {
  const NavigationState({
    this.isProcessing = false,
    this.visitedStopIds = const {},
    this.skippedStopIds = const {},
    this.reroute = const RerouteState(),
    this.error,
  });

  final bool isProcessing;
  final Set<String> visitedStopIds;
  final Set<String> skippedStopIds;
  final RerouteState reroute;
  final String? error;

  NavigationState copyWith({
    bool? isProcessing,
    Set<String>? visitedStopIds,
    Set<String>? skippedStopIds,
    RerouteState? reroute,
    String? error,
  }) {
    return NavigationState(
      isProcessing: isProcessing ?? this.isProcessing,
      visitedStopIds: visitedStopIds ?? this.visitedStopIds,
      skippedStopIds: skippedStopIds ?? this.skippedStopIds,
      reroute: reroute ?? this.reroute,
      error: error,
    );
  }
}

final navigationNotifierProvider =
    StateNotifierProvider<NavigationNotifier, NavigationState>((ref) {
  return NavigationNotifier(ref);
});

final rerouteProvider = Provider<RerouteState>((ref) {
  return ref.watch(navigationNotifierProvider).reroute;
});
