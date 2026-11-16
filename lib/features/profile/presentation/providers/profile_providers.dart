import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/profile/data/profile_repository.dart';
import 'package:travelino/features/profile/data/vehicle_repository.dart';
import 'package:travelino/shared/models/vehicle.dart';

/// The signed-in user's vehicles. Rebuilds whenever the user changes, so one
/// account's vehicles are never served to the next account on the device.
final vehiclesProvider = FutureProvider<List<Vehicle>>((ref) async {
  final userId = ref.watch(currentUserProvider.select((u) => u?.id));
  if (userId == null) return const [];
  return ref.watch(vehicleRepositoryProvider).getVehicles();
});

final profileNotifierProvider =
    StateNotifierProvider<ProfileNotifier, AsyncValue<void>>((ref) {
  return ProfileNotifier(ref);
});

/// Profile mutations. Each one also records its outcome in [state] and
/// rethrows on failure, so callers that await it can tell the user.
class ProfileNotifier extends StateNotifier<AsyncValue<void>> {
  ProfileNotifier(this._ref) : super(const AsyncData(null));

  final Ref _ref;

  Future<void> _run(Future<void> Function() action) async {
    state = const AsyncLoading();
    try {
      await action();
      state = const AsyncData(null);
    } catch (e, st) {
      state = AsyncError(e, st);
      rethrow;
    }
  }

  String _requireUserId() {
    final user = _ref.read(currentUserProvider);
    if (user == null) throw StateError('Not signed in');
    return user.id;
  }

  Future<void> updateDisplayName(String name) {
    return _run(() async {
      final userId = _requireUserId();
      final repo = _ref.read(profileRepositoryProvider);
      final profile = await repo.getProfile(userId);
      if (profile == null) throw StateError('Profile not found');
      await repo.updateProfile(
        profile.copyWith(
          displayName: name,
          updatedAt: DateTime.now(),
        ),
      );
      _ref.invalidate(currentProfileProvider);
    });
  }

  Future<void> uploadAvatar(Uint8List bytes) {
    return _run(() async {
      final userId = _requireUserId();
      final repo = _ref.read(profileRepositoryProvider);
      final profile = await repo.getProfile(userId);
      if (profile == null) throw StateError('Profile not found');

      final upload = await repo.uploadAvatar(userId, bytes);
      try {
        await repo.updateProfile(profile.copyWith(
          avatarUrl: upload.publicUrl,
          updatedAt: DateTime.now(),
        ));
      } catch (_) {
        // Don't leave an unreferenced copy in the public bucket.
        try {
          await repo.removeAvatar(upload.path);
        } catch (e) {
          debugPrint('Could not remove unused avatar ${upload.path}: $e');
        }
        rethrow;
      }
      _ref.invalidate(currentProfileProvider);

      // The profile now points at the new file, so older ones are no longer
      // referenced. The new photo is already saved; a failed cleanup is
      // retried on the next upload.
      try {
        await repo.removeOtherAvatars(userId, keepPath: upload.path);
      } catch (e) {
        debugPrint('Could not remove old avatars: $e');
      }
    });
  }

  Future<void> setPreferredVehicle(String vehicleId) {
    return _run(() async {
      await _ref
          .read(profileRepositoryProvider)
          .updatePreferredVehicle(vehicleId);
      _ref.invalidate(currentProfileProvider);
    });
  }
}

final vehicleNotifierProvider =
    StateNotifierProvider<VehicleNotifier, AsyncValue<void>>((ref) {
  return VehicleNotifier(ref);
});

/// Vehicle mutations. Like [ProfileNotifier], each rethrows on failure.
class VehicleNotifier extends StateNotifier<AsyncValue<void>> {
  VehicleNotifier(this._ref) : super(const AsyncData(null));

  final Ref _ref;

  Future<void> _run(Future<void> Function() action) async {
    state = const AsyncLoading();
    try {
      await action();
      state = const AsyncData(null);
    } catch (e, st) {
      state = AsyncError(e, st);
      rethrow;
    }
  }

  Future<void> addVehicle(Vehicle vehicle) {
    return _run(() async {
      await _ref.read(vehicleRepositoryProvider).createVehicle(vehicle);
      _ref.invalidate(vehiclesProvider);
    });
  }

  Future<void> updateVehicle(Vehicle vehicle) {
    return _run(() async {
      await _ref.read(vehicleRepositoryProvider).updateVehicle(vehicle);
      _ref.invalidate(vehiclesProvider);
    });
  }

  Future<void> deleteVehicle(String id) {
    return _run(() async {
      await _ref.read(vehicleRepositoryProvider).deleteVehicle(id);
      _ref.invalidate(vehiclesProvider);
      // A deleted preferred vehicle is cleared on the profile (FK SET NULL).
      _ref.invalidate(currentProfileProvider);
    });
  }
}
