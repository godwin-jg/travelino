import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/trip.dart';

class TripRepository {
  TripRepository(this._client);

  final SupabaseClient _client;

  String get _userId => _client.auth.currentUser!.id;

  Future<List<Trip>> getTrips({String? status}) async {
    var query = _client.from('trips').select().eq('user_id', _userId);

    if (status != null) {
      query = query.eq('status', status);
    }

    final data = await query.order('updated_at', ascending: false);
    return data.map((json) => Trip.fromJson(json)).toList();
  }

  Future<List<Trip>> getRecentTrips({int limit = 5}) async {
    final data = await _client
        .from('trips')
        .select()
        .eq('user_id', _userId)
        .order('updated_at', ascending: false)
        .limit(limit);

    return data.map((json) => Trip.fromJson(json)).toList();
  }

  Future<Trip> createTrip(Trip trip) async {
    final payload = trip.toJson()
      ..remove('id')
      ..remove('created_at')
      ..remove('updated_at');
    final data = await _client
        .from('trips')
        .insert(payload)
        .select()
        .single();

    return Trip.fromJson(data);
  }

  Future<void> deleteTrip(String id) async {
    await _client.from('trips').delete().eq('id', id).eq('user_id', _userId);
  }
}

final tripRepositoryProvider = Provider<TripRepository>((ref) {
  final client = ref.watch(supabaseClientProvider);
  return TripRepository(client);
});
