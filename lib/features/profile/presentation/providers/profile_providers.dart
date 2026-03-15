import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/profile/data/profile_repository.dart';
import 'package:travelino/features/profile/data/vehicle_repository.dart';
import 'package:travelino/shared/models/vehicle.dart';

final vehiclesProvider = FutureProvider<List<Vehicle>>((ref) {
  return ref.watch(vehicleRepositoryProvider).getVehicles();
});

final selectedVehicleProvider = FutureProvider<Vehicle?>((ref) {
  final profile = ref.watch(currentProfileProvider).valueOrNull;
  if (profile?.preferredVehicleId == null) return Future.value(null);
  return ref
      .watch(vehicleRepositoryProvider)
      .getVehicle(profile!.preferredVehicleId!);
});

final profileNotifierProvider =
    StateNotifierProvider<ProfileNotifier, AsyncValue<void>>((ref) {
  return ProfileNotifier(ref);
});

class ProfileNotifier extends StateNotifier<AsyncValue<void>> {
  ProfileNotifier(this._ref) : super(const AsyncData(null));

  final Ref _ref;

  Future<void> updateDisplayName(String name) async {
    final user = _ref.read(currentUserProvider);
    if (user == null) return;

    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final profile =
          await _ref.read(profileRepositoryProvider).getProfile(user.id);
      if (profile == null) return;
      await _ref.read(profileRepositoryProvider).updateProfile(
            profile.copyWith(
              displayName: name,
              updatedAt: DateTime.now(),
            ),
          );
      _ref.invalidate(currentProfileProvider);
    });
  }

  Future<void> setPreferredVehicle(String vehicleId) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      await _ref
          .read(profileRepositoryProvider)
          .updatePreferredVehicle(vehicleId);
      _ref.invalidate(currentProfileProvider);
      _ref.invalidate(selectedVehicleProvider);
    });
  }
}

final vehicleNotifierProvider =
    StateNotifierProvider<VehicleNotifier, AsyncValue<void>>((ref) {
  return VehicleNotifier(ref);
});

class VehicleNotifier extends StateNotifier<AsyncValue<void>> {
  VehicleNotifier(this._ref) : super(const AsyncData(null));

  final Ref _ref;

  Future<void> addVehicle(Vehicle vehicle) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      await _ref.read(vehicleRepositoryProvider).createVehicle(vehicle);
      _ref.invalidate(vehiclesProvider);
    });
  }

  Future<void> updateVehicle(Vehicle vehicle) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      await _ref.read(vehicleRepositoryProvider).updateVehicle(vehicle);
      _ref.invalidate(vehiclesProvider);
      _ref.invalidate(selectedVehicleProvider);
    });
  }

  Future<void> deleteVehicle(String id) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      await _ref.read(vehicleRepositoryProvider).deleteVehicle(id);
      _ref.invalidate(vehiclesProvider);
      _ref.invalidate(selectedVehicleProvider);
    });
  }
}
