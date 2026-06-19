import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/features/collaboration/data/collaboration_repository.dart';
import 'package:travelino/shared/models/profile.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/trip_collaborator.dart';

final collaboratorsProvider =
    FutureProvider.family<List<TripCollaborator>, String>((ref, tripId) {
      return ref
          .watch(collaborationRepositoryProvider)
          .getCollaborators(tripId);
    });

final collaboratorProfilesProvider =
    FutureProvider.family<Map<String, Profile>, String>((ref, tripId) async {
      final collaborators = await ref.watch(
        collaboratorsProvider(tripId).future,
      );
      return ref
          .watch(collaborationRepositoryProvider)
          .getCollaboratorProfiles(collaborators);
    });

final tripByShareCodeProvider = FutureProvider.family<Trip?, String>((
  ref,
  code,
) {
  return ref.watch(collaborationRepositoryProvider).findTripByShareCode(code);
});

class CollaborationNotifier extends StateNotifier<AsyncValue<void>> {
  CollaborationNotifier(this._repository, this._ref)
    : super(const AsyncData(null));

  final CollaborationRepository _repository;
  final Ref _ref;

  Future<void> addCollaborator(
    String tripId,
    String userId,
    String role,
  ) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(
      () => _repository.addCollaborator(tripId, userId, role),
    );
    _ref.invalidate(collaboratorsProvider(tripId));
  }

  Future<void> updateRole(String id, String role, String tripId) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(
      () => _repository.updateCollaboratorRole(id, role),
    );
    _ref.invalidate(collaboratorsProvider(tripId));
  }

  Future<void> removeCollaborator(String id, String tripId) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() => _repository.removeCollaborator(id));
    _ref.invalidate(collaboratorsProvider(tripId));
  }

  Future<String?> generateShareCode(String tripId) async {
    state = const AsyncLoading();
    String? code;
    state = await AsyncValue.guard(() async {
      code = await _repository.generateShareCode(tripId);
    });
    return code;
  }

  Future<TripCollaborator?> joinTrip(String tripId) async {
    state = const AsyncLoading();
    try {
      final collaborator = await _repository.joinTrip(tripId);
      state = const AsyncData(null);
      _ref.invalidate(collaboratorsProvider(tripId));
      return collaborator;
    } catch (e, st) {
      state = AsyncError(e, st);
      rethrow;
    }
  }

  Future<TripCollaborator?> joinTripByShareCode(String code) async {
    state = const AsyncLoading();
    try {
      final collaborator = await _repository.joinTripByShareCode(code);
      state = const AsyncData(null);
      _ref.invalidate(collaboratorsProvider(collaborator.tripId));
      _ref.invalidate(tripByShareCodeProvider(code));
      return collaborator;
    } catch (e, st) {
      state = AsyncError(e, st);
      rethrow;
    }
  }
}

final collaborationNotifierProvider =
    StateNotifierProvider<CollaborationNotifier, AsyncValue<void>>((ref) {
      return CollaborationNotifier(
        ref.watch(collaborationRepositoryProvider),
        ref,
      );
    });
