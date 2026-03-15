import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/vehicle.dart';

class VehicleRepository {
  VehicleRepository(this._client);

  final SupabaseClient _client;

  Future<List<Vehicle>> getVehicles() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) throw StateError('Not authenticated');
    final data = await _client
        .from('vehicles')
        .select()
        .eq('user_id', userId)
        .order('created_at');
    return data.map((json) => Vehicle.fromJson(json)).toList();
  }

  Future<Vehicle?> getVehicle(String id) async {
    final data =
        await _client.from('vehicles').select().eq('id', id).maybeSingle();
    if (data == null) return null;
    return Vehicle.fromJson(data);
  }

  Future<Vehicle> createVehicle(Vehicle vehicle) async {
    final payload = vehicle.toJson()
      ..remove('id')
      ..remove('created_at')
      ..remove('updated_at');
    final data = await _client
        .from('vehicles')
        .insert(payload)
        .select()
        .single();
    return Vehicle.fromJson(data);
  }

  Future<Vehicle> updateVehicle(Vehicle vehicle) async {
    final payload = vehicle.toJson()
      ..remove('id')
      ..remove('created_at');
    payload['updated_at'] = DateTime.now().toIso8601String();
    final data = await _client
        .from('vehicles')
        .update(payload)
        .eq('id', vehicle.id)
        .select()
        .single();
    return Vehicle.fromJson(data);
  }

  Future<void> deleteVehicle(String id) async {
    await _client.from('vehicles').delete().eq('id', id);
  }
}

final vehicleRepositoryProvider = Provider<VehicleRepository>((ref) {
  return VehicleRepository(ref.watch(supabaseClientProvider));
});
