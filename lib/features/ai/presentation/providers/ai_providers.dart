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

/// Whether the plan is still streaming from Gemini. Only false once the
/// current run has finished (or was cancelled), so "Start Trip" can never
/// apply a half-streamed timeline. Kept alive by [planGeneratorProvider].
final isPlanStreamingProvider =
    StateProvider.autoDispose.family<bool, String>((ref, tripId) => false);

class PlanGeneratorNotifier extends StateNotifier<AsyncValue<Map<String, dynamic>?>> {
  PlanGeneratorNotifier(this._repository, this._ref, this._tripId)
      : super(const AsyncData(null));

  final AIRepository _repository;
  final Ref _ref;
  final String _tripId;
  StreamSubscription<Map<String, dynamic>>? _streamSub;
  Completer<void>? _pending;

  /// Bumped by every new run, [clearPlan] and [dispose]. Callbacks from a run
  /// whose generation is no longer current are ignored.
  int _generation = 0;

  void _setStreaming(bool value) {
    if (!mounted) return;
    _ref.read(isPlanStreamingProvider(_tripId).notifier).state = value;
  }

  /// Stops the in-flight run (if any): cancelling the subscription cancels
  /// the repository stream (and the Gemini request behind it), and the
  /// pending [generatePlan] future is released.
  void _cancelActiveRun() {
    _generation++;
    _streamSub?.cancel();
    _streamSub = null;
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  /// Streams a plan into [state]. Returns the final plan when this run
  /// completed, or null when it failed or was cancelled / superseded.
  Future<Map<String, dynamic>?> generatePlan({
    required Trip trip,
    required List<Stop> stops,
    Vehicle? vehicle,
    required RouteOption route,
    required List<DiscoveredPlace> selectedPlaces,
    List<String> vibeTags = const [],
  }) async {
    _cancelActiveRun();
    final generation = _generation;
    bool isStale() => !mounted || generation != _generation;

    state = const AsyncLoading();
    _setStreaming(true);

    final completer = Completer<void>();
    _pending = completer;
    Map<String, dynamic>? latest;
    var completed = false;

    try {
      // Opening hours are not fetched here: a Place Details call per
      // selected place was billed on every generation. Places carry
      // whatever hours are already in hand (e.g. existing stops).
      final stream = _repository.generatePlanStream(
        trip: trip,
        stops: stops,
        vehicle: vehicle,
        route: route,
        selectedPlaces: selectedPlaces,
        vibeTags: vibeTags,
      );

      _streamSub = stream.listen(
        (partialPlan) {
          if (isStale()) return;
          latest = partialPlan;
          state = AsyncData(partialPlan);
        },
        onError: (Object e, StackTrace st) {
          if (!isStale()) {
            _setStreaming(false);
            state = AsyncError(e, st);
          }
          if (!completer.isCompleted) completer.complete();
        },
        onDone: () {
          if (!isStale()) {
            completed = latest != null;
            _setStreaming(false);
          }
          if (!completer.isCompleted) completer.complete();
        },
        cancelOnError: true,
      );

      await completer.future;
    } catch (e, st) {
      if (!isStale()) {
        _setStreaming(false);
        state = AsyncError(e, st);
      }
    } finally {
      if (identical(_pending, completer)) _pending = null;
    }
    return completed && !isStale() ? latest : null;
  }

  void clearPlan() {
    _cancelActiveRun();
    _setStreaming(false);
    state = const AsyncData(null);
  }

  @override
  void dispose() {
    // No `_ref` here: providers must not be read while disposing.
    _cancelActiveRun();
    super.dispose();
  }
}

/// autoDispose: leaving the generator screen disposes the notifier, which
/// cancels the Gemini stream instead of letting it run (and bill) unseen.
final planGeneratorProvider = StateNotifierProvider.autoDispose.family<
    PlanGeneratorNotifier,
    AsyncValue<Map<String, dynamic>?>,
    String>((ref, tripId) {
  // Keep the streaming flag alive (and reset) together with the notifier.
  ref.listen(isPlanStreamingProvider(tripId), (_, _) {});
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

  /// Bumped by [clearChat]; an answer that arrives for an older chat is
  /// dropped instead of landing as an orphan bubble in the cleared one.
  int _chatGeneration = 0;

  Future<void> askQuestion(String question, Stop stop) async {
    final generation = _chatGeneration;
    final updated = [...state.messages, QAMessage(text: question, isUser: true)];
    state = state.copyWith(messages: updated, isLoading: true, error: null);

    try {
      final answer = await _repository.askAboutLandmark(question, stop);
      if (!mounted || generation != _chatGeneration) return;
      final withAnswer = [...state.messages, QAMessage(text: answer, isUser: false)];
      state = state.copyWith(messages: withAnswer, isLoading: false);
    } catch (e) {
      if (!mounted || generation != _chatGeneration) return;
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  void clearChat() {
    _chatGeneration++;
    state = LandmarkQAState();
  }
}

/// One chat per stop (keyed by `Stop.id`), dropped when its screen closes,
/// so a pending answer for one stop can never show up in another's chat.
final landmarkQAProvider = StateNotifierProvider.autoDispose
    .family<LandmarkQANotifier, LandmarkQAState, String>((ref, stopId) {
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
      // The repository persists the final plan before the stream completes,
      // so once this loop ends the new itinerary is already in the DB.
      await for (final partial in _repository.replanFromPositionStream(
        trip: trip,
        remainingStops: remainingStops,
        currentLat: currentPos.latitude,
        currentLng: currentPos.longitude,
        vehicle: vehicle,
      )) {
        finalPlan = partial;
      }
      if (!mounted) return;
      if (finalPlan != null) {
        // Bust the detail + home-list caches (after the save) so the new
        // plan surfaces without the user needing to pull-to-refresh.
        _ref.invalidate(tripDetailProvider(_tripId));
        _ref.invalidate(recentTripsProvider);
      }
      final timeline = finalPlan?['timeline'];
      if (timeline is! List || timeline.isEmpty) {
        // Nothing usable came back — don't claim success.
        state = const ReplanState(
          error: 'Couldn\'t build a new plan from here. Please try again.',
        );
        return;
      }
      state = const ReplanState(completed: true);
    } catch (e) {
      if (!mounted) return;
      state = ReplanState(error: e.toString());
    }
  }

  void reset() => state = const ReplanState();
}

final replanProvider = StateNotifierProvider.family<ReplanNotifier, ReplanState,
    String>((ref, tripId) {
  return ReplanNotifier(ref.watch(aiRepositoryProvider), ref, tripId);
});
