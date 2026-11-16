import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/stop.dart';

class StopRepository {
  StopRepository(this._client);

  final SupabaseClient _client;
  static const _table = 'stops';

  Future<List<Stop>> getStopsForTrip(String tripId) async {
    final response = await _client
        .from(_table)
        .select()
        .eq('trip_id', tripId)
        .order('order_index')
        // Deterministic tiebreak if two stops ever share an order_index.
        .order('created_at')
        .order('id');

    return (response as List)
        .map((e) => Stop.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<Stop> addStop(Stop stop) async {
    final data = stop.toJson()
      ..remove('id')
      ..remove('created_at')
      ..remove('updated_at');

    final response = await _client.from(_table).insert(data).select().single();

    return Stop.fromJson(response);
  }

  Future<void> addStops(List<Stop> stops) async {
    if (stops.isEmpty) return;

    final stopwatch = Stopwatch()..start();
    final payload = stops
        .map(
          (stop) => stop.toJson()
            ..remove('id')
            ..remove('created_at')
            ..remove('updated_at'),
        )
        .toList();

    try {
      await _client.from(_table).insert(payload);
      stopwatch.stop();
      debugPrint(
        '[Perf][StopRepo] addStops:done trip=${stops.first.tripId} count=${stops.length} elapsedMs=${stopwatch.elapsedMilliseconds}',
      );
    } catch (e) {
      stopwatch.stop();
      debugPrint(
        '[Perf][StopRepo] addStops:failed trip=${stops.first.tripId} count=${stops.length} elapsedMs=${stopwatch.elapsedMilliseconds} error=$e',
      );
      rethrow;
    }
  }

  /// Persists photo URLs found by a lazy lookup (e.g. Place Details photos),
  /// so the lookup — and its API cost — happens once per stop, not on every
  /// app launch. URLs must be key-less (see PlacePhotoUrls). Throws when no
  /// row was updated (RLS turns a view-only collaborator's write into 0 rows,
  /// not an error), so callers don't treat the photos as saved.
  Future<void> setPhotoUrls(String stopId, List<String> photoUrls) async {
    final updated = await _client
        .from(_table)
        .update({'photo_urls': photoUrls})
        .eq('id', stopId)
        .select('id');
    if (updated.isEmpty) {
      throw StateError('Photos for stop $stopId were not saved');
    }
  }

  Future<void> deleteStop(String id) async {
    await _client.from(_table).delete().eq('id', id);
  }

  /// Sets `order_index` = list position for every stop in [stops], in one
  /// atomic statement (all rows or none), so a dropped connection can't leave
  /// half the trip re-indexed with duplicate indices.
  Future<void> reorderStops(String tripId, List<Stop> stops) async {
    if (stops.isEmpty) return;
    try {
      // Single UPDATE ... FROM unnest(p_stop_ids) WITH ORDINALITY.
      await _client.rpc(
        'reorder_stops',
        params: {
          'p_trip_id': tripId,
          'p_stop_ids': [for (final s in stops) s.id],
        },
      );
      return;
    } on PostgrestException catch (e) {
      // Fall through only while the RPC isn't deployed yet.
      if (e.code != 'PGRST202' && e.code != '42883') rethrow;
    }
    // Fallback for databases without the RPC (migration 031): per-row
    // updates. Not atomic, but an UPDATE matches 0 rows for a stop deleted
    // meanwhile, where an upsert would re-create it as a stub. Callers may
    // pass already re-indexed copies, so every row is written.
    for (var i = 0; i < stops.length; i++) {
      await _client
          .from(_table)
          .update({'order_index': i})
          .eq('id', stops[i].id)
          .eq('trip_id', tripId);
    }
  }

  Future<void> toggleStopSelection(String id, bool isSelected) async {
    await _client
        .from(_table)
        .update({
          'is_selected': isSelected,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('id', id);
  }

  /// Sets `is_selected` on all [ids] in one round-trip.
  Future<void> bulkSetSelection(List<String> ids, {required bool isSelected}) async {
    if (ids.isEmpty) return;
    await _client
        .from(_table)
        .update({
          'is_selected': isSelected,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .inFilter('id', ids);
  }

  Future<void> toggleStopFavorite(String stopId, bool isFavorite) async {
    await _client
        .from(_table)
        .update({
          'is_favorite': isFavorite,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('id', stopId);
  }
}

final stopRepositoryProvider = Provider<StopRepository>((ref) {
  return StopRepository(ref.watch(supabaseClientProvider));
});
