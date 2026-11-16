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

  /// IDs of trips the user has joined as a collaborator (via an invite).
  Future<List<String>> _sharedTripIds(String userId) async {
    final rows = await _client
        .from('trip_collaborators')
        .select('trip_id')
        .eq('user_id', userId);
    return [for (final row in rows) row['trip_id'] as String];
  }

  /// IDs of every trip the user owns or has joined. Both lookups use an
  /// index on user_id, so the cost grows only with the user's own trips.
  Future<List<String>> accessibleTripIds() async {
    final userId = _userId;
    final ids = await Future.wait([
      _client
          .from('trips')
          .select('id')
          .eq('user_id', userId)
          .then((rows) => [for (final row in rows) row['id'] as String]),
      _sharedTripIds(userId),
    ]);
    return {...ids[0], ...ids[1]}.toList();
  }

  /// Scopes a trips query to trips the user owns or collaborates on.
  /// Filtered explicitly rather than relying on RLS alone, so a future broader
  /// SELECT policy on trips (e.g. public previews) can't leak other people's
  /// trips into these lists.
  ///
  /// Not `async`: Postgrest builders are Futures, so returning one from an
  /// async function would run the query.
  PostgrestFilterBuilder<T> _accessibleTrips<T>(
    PostgrestFilterBuilder<T> query,
    String userId,
    List<String> sharedTripIds,
  ) {
    if (sharedTripIds.isEmpty) return query.eq('user_id', userId);
    return query.or('user_id.eq.$userId,id.in.(${sharedTripIds.join(',')})');
  }

  /// Most recently updated trips the user owns or has joined.
  Future<List<Trip>> getRecentTrips({int limit = 5}) async {
    final userId = _userId;
    final shared = await _sharedTripIds(userId);
    final data = await _accessibleTrips(
      _client.from('trips').select(),
      userId,
      shared,
    )
        .order('updated_at', ascending: false)
        .limit(limit);

    return data.map((json) => Trip.fromJson(json)).toList();
  }

  /// Fetches one page of trips (newest first) the user owns or has joined,
  /// for the paginated trips list. [offset] is the number of rows to skip;
  /// [limit] is the page size.
  Future<List<Trip>> getTripsPage({
    required int offset,
    int limit = 20,
  }) async {
    final userId = _userId;
    final shared = await _sharedTripIds(userId);
    final data = await _accessibleTrips(
      _client.from('trips').select(),
      userId,
      shared,
    )
        .order('updated_at', ascending: false)
        .range(offset, offset + limit - 1);

    return data.map((json) => Trip.fromJson(json)).toList();
  }

  /// Totals for the profile stats — not capped like [getRecentTrips].
  Future<({int total, int completed})> getTripCounts() async {
    final userId = _userId;
    final shared = await _sharedTripIds(userId);
    final counts = await Future.wait([
      _accessibleTrips(_client.from('trips').count(), userId, shared),
      _accessibleTrips(_client.from('trips').count(), userId, shared)
          .eq('status', 'completed'),
    ]);
    return (total: counts[0], completed: counts[1]);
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

  /// Deletes a trip the user owns. A trip that is already gone counts as
  /// deleted (e.g. a rollback whose response was lost, retried later), but
  /// one that still exists after the delete throws: RLS silently matches zero
  /// rows for a trip the user only collaborates on, which must not be
  /// reported as a successful delete.
  Future<void> deleteTrip(String tripId) async {
    final deleted =
        await _client.from('trips').delete().eq('id', tripId).select('id');
    if (deleted.isNotEmpty) return;
    final stillThere = await _client
        .from('trips')
        .select('id')
        .eq('id', tripId)
        .maybeSingle();
    if (stillThere != null) {
      throw StateError('Trip $tripId was not deleted (not the owner?)');
    }
  }

}

final tripRepositoryProvider = Provider<TripRepository>((ref) {
  final client = ref.watch(supabaseClientProvider);
  return TripRepository(client);
});
