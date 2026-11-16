import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/services/notification_service.dart';
import 'package:travelino/features/collaboration/data/collaboration_repository.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/profile.dart';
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

/// The invite preview for a share code. Signed-in users only (the RPC isn't
/// callable anonymously). Auto-disposed so a reset or reused code is looked
/// up afresh each time the join screen opens.
final tripByShareCodeProvider =
    FutureProvider.autoDispose.family<TripInvitePreview?, String>((ref, code) {
      return ref
          .watch(collaborationRepositoryProvider)
          .findTripByShareCode(code);
    });

/// A failed collaboration action, with a message fit to show the user.
class CollaborationException implements Exception {
  const CollaborationException(this.message);

  final String message;

  @override
  String toString() => message;
}

class CollaborationNotifier extends StateNotifier<AsyncValue<void>> {
  CollaborationNotifier(this._repository, this._ref)
    : super(const AsyncData(null));

  final CollaborationRepository _repository;
  final Ref _ref;

  Future<void> updateRole(String id, String role, String tripId) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      try {
        await _repository.updateCollaboratorRole(id, role);
      } catch (e) {
        debugPrint('Failed to update collaborator $id role: $e');
        throw const CollaborationException(
          'Could not change their role. Please try again.',
        );
      }
    });
    _ref.invalidate(collaboratorsProvider(tripId));
  }

  /// Removes a collaborator, then resets the trip's invite code so the
  /// removed person can't simply rejoin with the code they already have.
  Future<void> removeCollaborator(String id, String tripId) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      try {
        await _repository.removeCollaborator(id);
      } catch (e) {
        debugPrint('Failed to remove collaborator $id: $e');
        throw const CollaborationException(
          'Could not remove this collaborator. Please try again.',
        );
      } finally {
        _ref.invalidate(collaboratorsProvider(tripId));
      }

      try {
        await _repository.rotateShareCode(tripId);
      } catch (e) {
        debugPrint('Failed to reset invite code for trip $tripId: $e');
        throw const CollaborationException(
          'Collaborator removed, but the invite code could not be reset. '
          'Tap "Reset code" so they can\'t rejoin with the old one.',
        );
      } finally {
        _ref.invalidate(tripDetailProvider(tripId));
      }
    });
  }

  /// Creates the trip's invite code, or replaces it with a new one (the old
  /// code stops working). Returns the new code, or null on failure (the
  /// error is in [state]).
  Future<String?> rotateShareCode(String tripId) async {
    state = const AsyncLoading();
    String? code;
    state = await AsyncValue.guard(() async {
      try {
        code = await _repository.rotateShareCode(tripId);
      } catch (e) {
        debugPrint('Failed to create invite code for trip $tripId: $e');
        throw const CollaborationException(
          'Could not create an invite code. Please try again.',
        );
      }
    });
    if (code != null) _ref.invalidate(tripDetailProvider(tripId));
    return code;
  }

  Future<TripCollaborator?> joinTripByShareCode(String code) async {
    state = const AsyncLoading();
    try {
      final collaborator = await _repository.joinTripByShareCode(code);
      state = const AsyncData(null);
      _ref.invalidate(collaboratorsProvider(collaborator.tripId));
      _ref.invalidate(tripByShareCodeProvider(code));
      // The joined trip now belongs in the trip lists and profile stats.
      _ref.invalidate(recentTripsProvider);
      _ref.invalidate(tripStatsProvider);
      return collaborator;
    } catch (e, st) {
      state = AsyncError(e, st);
      rethrow;
    }
  }

  /// Removes the signed-in user from a trip they joined. Throws a
  /// [CollaborationException] on failure.
  Future<void> leaveTrip(String tripId) async {
    state = const AsyncLoading();
    try {
      await _repository.leaveTrip(tripId);
    } catch (e, st) {
      debugPrint('Failed to leave trip $tripId: $e');
      const error = CollaborationException(
        'Could not leave this trip. Please try again.',
      );
      state = AsyncError(error, st);
      throw error;
    }
    state = const AsyncData(null);
    _ref.invalidate(collaboratorsProvider(tripId));
    _ref.invalidate(recentTripsProvider);
    _ref.invalidate(tripStatsProvider);
    // Its reminders (if any were scheduled here) no longer apply.
    NotificationService.instance.cancelTripReminders(tripId).catchError(
      (Object e) => debugPrint('Could not cancel reminders for $tripId: $e'),
    );
  }
}

final collaborationNotifierProvider =
    StateNotifierProvider<CollaborationNotifier, AsyncValue<void>>((ref) {
      return CollaborationNotifier(
        ref.watch(collaborationRepositoryProvider),
        ref,
      );
    });
