import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/trip.dart';

class TripRepository {
  TripRepository(this._client);

  final SupabaseClient _client;

  String get _userId {
    final user = _client.auth.currentUser;
    if (user == null) throw StateError('Not authenticated');
    return user.id;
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

  /// Fetches one page of trips (newest first) for the paginated trips list.
  /// [offset] is the number of rows to skip; [limit] is the page size.
  Future<List<Trip>> getTripsPage({
    required int offset,
    int limit = 20,
  }) async {
    final data = await _client
        .from('trips')
        .select()
        .eq('user_id', _userId)
        .order('updated_at', ascending: false)
        .range(offset, offset + limit - 1);

    return data.map((json) => Trip.fromJson(json)).toList();
  }

  Future<Trip> createTrip(Trip trip) async {
    final payload = trip.toJson()
      ..remove('id')
      ..remove('created_at')
      ..remove('updated_at')
      ..removeWhere((_, v) => v == null);
    final data = await _client
        .from('trips')
        .insert(payload)
        .select()
        .single();

    return Trip.fromJson(data);
  }

  Future<void> deleteTrip(String tripId) async {
    await _client.from('trips').delete().eq('id', tripId);
  }

}

final tripRepositoryProvider = Provider<TripRepository>((ref) {
  final client = ref.watch(supabaseClientProvider);
  return TripRepository(client);
});
