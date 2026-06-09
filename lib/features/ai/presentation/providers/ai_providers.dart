import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/features/ai/data/ai_repository.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';
import 'package:travelino/core/services/places_service.dart';

/// Whether the plan is still streaming from Gemini.
final isPlanStreamingProvider =
    StateProvider.family<bool, String>((ref, tripId) => false);

class PlanGeneratorNotifier extends StateNotifier<AsyncValue<Map<String, dynamic>?>> {
  PlanGeneratorNotifier(this._repository, this._ref, this._tripId)
      : super(const AsyncData(null));

  final AIRepository _repository;
  final Ref _ref;
  final String _tripId;
  StreamSubscription<Map<String, dynamic>>? _streamSub;

  Future<void> generatePlan({
    required Trip trip,
    required List<Stop> stops,
    Vehicle? vehicle,
    required RouteOption route,
    required List<DiscoveredPlace> selectedPlaces,
    List<String> vibeTags = const [],
  }) async {
    _streamSub?.cancel();
    state = const AsyncLoading();
    _ref.read(isPlanStreamingProvider(_tripId).notifier).state = true;

    try {
      final placesService = _ref.read(placesServiceProvider);
      
      // Fetch opening hours for selected places concurrently
      final enrichedPlacesFutures = selectedPlaces.map((dp) async {
        try {
          final details = await placesService.getPlaceDetails(placeId: dp.placeId);
          final openingHours = details['opening_hours'];
          if (openingHours != null && openingHours['weekday_text'] != null) {
            final weekdayText = (openingHours['weekday_text'] as List)
                .map((e) => e.toString())
                .toList();
            return dp.copyWith(openingHoursText: weekdayText);
          }
        } catch (e) {
          // Fallback gracefully without throwing
          return dp;
        }
        return dp;
      });
      final enrichedPlaces = await Future.wait(enrichedPlacesFutures);

      final stream = _repository.generatePlanStream(
        trip: trip,
        stops: stops,
        vehicle: vehicle,
        route: route,
        selectedPlaces: enrichedPlaces,
        vibeTags: vibeTags,
      );

      final completer = Completer<void>();

      _streamSub = stream.listen(
        (partialPlan) {
          state = AsyncData(partialPlan);
        },
        onError: (Object e, StackTrace st) {
          _ref.read(isPlanStreamingProvider(_tripId).notifier).state = false;
          state = AsyncError(e, st);
          if (!completer.isCompleted) completer.complete();
        },
        onDone: () {
          _ref.read(isPlanStreamingProvider(_tripId).notifier).state = false;
          if (!completer.isCompleted) completer.complete();
        },
      );

      await completer.future;
    } catch (e, st) {
      _ref.read(isPlanStreamingProvider(_tripId).notifier).state = false;
      state = AsyncError(e, st);
    }
  }

  void clearPlan() {
    _streamSub?.cancel();
    _ref.read(isPlanStreamingProvider(_tripId).notifier).state = false;
    state = const AsyncData(null);
  }

  @override
  void dispose() {
    _streamSub?.cancel();
    super.dispose();
  }
}

final planGeneratorProvider = StateNotifierProvider.family<PlanGeneratorNotifier,
    AsyncValue<Map<String, dynamic>?>, String>((ref, tripId) {
  return PlanGeneratorNotifier(ref.watch(aiRepositoryProvider), ref, tripId);
});

class VibeMatchNotifier extends StateNotifier<AsyncValue<List<Map<String, dynamic>>>> {
  VibeMatchNotifier(this._repository) : super(const AsyncData([]));

  final AIRepository _repository;

  Future<void> matchVibe(String query, List<Map<String, dynamic>> places) async {
    state = const AsyncLoading();
    try {
      final results = await _repository.matchVibeForPlaces(query, places);
      state = AsyncData(results);
    } catch (e, st) {
      state = AsyncError(e, st);
    }
  }

  void clearResults() {
    state = const AsyncData([]);
  }
}

final vibeMatchProvider =
    StateNotifierProvider<VibeMatchNotifier, AsyncValue<List<Map<String, dynamic>>>>((ref) {
  return VibeMatchNotifier(ref.watch(aiRepositoryProvider));
});

class QAMessage {
  QAMessage({required this.text, required this.isUser});

  final String text;
  final bool isUser;
}

class LandmarkQAState {
  LandmarkQAState({
    this.messages = const [],
    this.isLoading = false,
    this.error,
  });

  final List<QAMessage> messages;
  final bool isLoading;
  final String? error;

  LandmarkQAState copyWith({
    List<QAMessage>? messages,
    bool? isLoading,
    String? error,
  }) {
    return LandmarkQAState(
      messages: messages ?? this.messages,
      isLoading: isLoading ?? this.isLoading,
      error: error,
    );
  }
}

class LandmarkQANotifier extends StateNotifier<LandmarkQAState> {
  LandmarkQANotifier(this._repository) : super(LandmarkQAState());

  final AIRepository _repository;

  Future<void> askQuestion(String question, Stop stop) async {
    final updated = [...state.messages, QAMessage(text: question, isUser: true)];
    state = state.copyWith(messages: updated, isLoading: true, error: null);

    try {
      final answer = await _repository.askAboutLandmark(question, stop);
      final withAnswer = [...state.messages, QAMessage(text: answer, isUser: false)];
      state = state.copyWith(messages: withAnswer, isLoading: false);
    } catch (e) {
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  void clearChat() {
    state = LandmarkQAState();
  }
}

final landmarkQAProvider =
    StateNotifierProvider<LandmarkQANotifier, LandmarkQAState>((ref) {
  return LandmarkQANotifier(ref.watch(aiRepositoryProvider));
});

// ---------------------------------------------------------------------------
// Replan from current position
// ---------------------------------------------------------------------------

class ReplanState {
  const ReplanState({
    this.isLoading = false,
    this.error,
    this.completed = false,
  });

  final bool isLoading;
  final String? error;

  /// True for exactly one frame after a successful replan — lets listeners
  /// show a "Plan updated" snack without polling.
  final bool completed;

  bool get hasError => error != null;
}

class ReplanNotifier extends StateNotifier<ReplanState> {
  ReplanNotifier(this._repository, this._ref, this._tripId)
      : super(const ReplanState());

  final AIRepository _repository;
  final Ref _ref;
  final String _tripId;

  /// Regenerates the AI plan starting from [currentPos], visiting only
  /// [remainingStops] on the way to the trip's end.
  Future<void> replan({
    required Trip trip,
    required List<Stop> remainingStops,
    required LatLng currentPos,
    Vehicle? vehicle,
  }) async {
    if (remainingStops.isEmpty) return;
    state = const ReplanState(isLoading: true);
    try {
      Map<String, dynamic>? finalPlan;
      await for (final partial in _repository.replanFromPositionStream(
        trip: trip,
        remainingStops: remainingStops,
        currentLat: currentPos.latitude,
        currentLng: currentPos.longitude,
        vehicle: vehicle,
      )) {
        finalPlan = partial;
      }
      if (finalPlan != null) {
        // Bust the detail + home-list caches so the new plan surfaces
        // immediately without the user needing to pull-to-refresh.
        _ref.invalidate(tripDetailProvider(_tripId));
        _ref.invalidate(recentTripsProvider);
      }
      state = const ReplanState(completed: true);
    } catch (e) {
      state = ReplanState(error: e.toString());
    }
  }

  void reset() => state = const ReplanState();
}

final replanProvider = StateNotifierProvider.family<ReplanNotifier, ReplanState,
    String>((ref, tripId) {
  return ReplanNotifier(ref.watch(aiRepositoryProvider), ref, tripId);
});
