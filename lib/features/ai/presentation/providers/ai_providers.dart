import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/features/ai/data/ai_repository.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

class PlanGeneratorNotifier extends StateNotifier<AsyncValue<Map<String, dynamic>?>> {
  PlanGeneratorNotifier(this._repository) : super(const AsyncData(null));

  final AIRepository _repository;

  Future<void> generatePlan({
    required Trip trip,
    required List<Stop> stops,
    Vehicle? vehicle,
    required RouteOption route,
    required List<DiscoveredPlace> selectedPlaces,
    List<String> vibeTags = const [],
  }) async {
    state = const AsyncLoading();
    try {
      final plan = await _repository.generatePlan(
        trip: trip,
        stops: stops,
        vehicle: vehicle,
        route: route,
        selectedPlaces: selectedPlaces,
        vibeTags: vibeTags,
      );
      state = AsyncData(plan);
    } catch (e, st) {
      state = AsyncError(e, st);
    }
  }

  void clearPlan() {
    state = const AsyncData(null);
  }
}

final planGeneratorProvider = StateNotifierProvider<PlanGeneratorNotifier,
    AsyncValue<Map<String, dynamic>?>>((ref) {
  return PlanGeneratorNotifier(ref.watch(aiRepositoryProvider));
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
