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
        .order('order_index');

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

  Future<void> deleteStop(String id) async {
    await _client.from(_table).delete().eq('id', id);
  }

  Future<void> reorderStops(String tripId, List<Stop> stops) async {
    final updates = stops.asMap().entries.map(
      (entry) => {
        'id': entry.value.id,
        'trip_id': tripId,
        'order_index': entry.key,
      },
    );

    for (final update in updates) {
      await _client
          .from(_table)
          .update({'order_index': update['order_index']})
          .eq('id', update['id'] as String);
    }
  }

  Future<void> toggleStopSelection(String id, bool isSelected) async {
    await _client
        .from(_table)
        .update({
          'is_selected': isSelected,
          'updated_at': DateTime.now().toIso8601String(),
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
          'updated_at': DateTime.now().toIso8601String(),
        })
        .inFilter('id', ids);
  }

  Future<void> toggleStopFavorite(String stopId, bool isFavorite) async {
    await _client
        .from(_table)
        .update({
          'is_favorite': isFavorite,
          'updated_at': DateTime.now().toIso8601String(),
        })
        .eq('id', stopId);
  }
}

final stopRepositoryProvider = Provider<StopRepository>((ref) {
  return StopRepository(ref.watch(supabaseClientProvider));
});
