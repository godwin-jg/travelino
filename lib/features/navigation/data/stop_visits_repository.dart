import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';

/// Device copy of a trip's visited stops plus the toggles that haven't
/// reached the server yet (stopId -> desired visited state).
typedef LocalStopVisits = ({Set<String> visited, Map<String, bool> pending});

/// Drive-mode "visited" state for a trip's stops.
///
/// `stop_visits` is the synced source of truth. SharedPreferences keeps a
/// device copy (`visited_stops_<tripId>`, also read by the trip summary) for
/// instant UI and offline use, and a list of pending toggles so a change made
/// offline is replayed instead of being overwritten by the next server sync.
class StopVisitsRepository {
  StopVisitsRepository(this._client);

  final SupabaseClient _client;
  static const _table = 'stop_visits';

  static String _visitedKey(String tripId) => 'visited_stops_$tripId';
  static String _pendingKey(String tripId) => 'visited_stops_pending_$tripId';

  Future<LocalStopVisits> loadLocal(String tripId) async {
    final prefs = await SharedPreferences.getInstance();
    final visited = (prefs.getStringList(_visitedKey(tripId)) ?? const [])
        .toSet();
    final rawPending = prefs.getStringList(_pendingKey(tripId));
    final pending = <String, bool>{};
    if (rawPending == null) {
      // Saved by an older build that dropped failed syncs silently: treat
      // the device copy as unsynced once so it isn't lost on the first sync
      // (re-upserting an existing visit is a no-op).
      for (final id in visited) {
        pending[id] = true;
      }
    }
    for (final entry in rawPending ?? const <String>[]) {
      final sep = entry.lastIndexOf(':');
      if (sep <= 0) continue;
      pending[entry.substring(0, sep)] = entry.substring(sep + 1) == '1';
    }
    return (visited: visited, pending: pending);
  }

  Future<void> saveLocal(
    String tripId,
    Set<String> visited,
    Map<String, bool> pending,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_visitedKey(tripId), visited.toList());
    await prefs.setStringList(_pendingKey(tripId), [
      for (final e in pending.entries) '${e.key}:${e.value ? 1 : 0}',
    ]);
  }

  /// Server-side visited ids among [stopIds] (this trip's stops only) for the
  /// signed-in user, or null when signed out. Throws on network errors.
  Future<Set<String>?> fetchRemote(List<String> stopIds) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return null;
    if (stopIds.isEmpty) return <String>{};
    final rows = await _client
        .from(_table)
        .select('stop_id')
        .eq('user_id', userId)
        .inFilter('stop_id', stopIds);
    return (rows as List)
        .map((r) => (r as Map)['stop_id']?.toString())
        .whereType<String>()
        .toSet();
  }

  /// Writes one visited/un-visited change to the server. Throws on failure.
  Future<void> push(String stopId, {required bool visited}) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) throw StateError('Not signed in');
    if (visited) {
      try {
        await _client.from(_table).upsert({
          'stop_id': stopId,
          'user_id': userId,
        }, onConflict: 'stop_id,user_id');
      } on PostgrestException catch (e) {
        // FK violation: the stop was deleted meanwhile — nothing to sync.
        if (e.code != '23503') rethrow;
      }
    } else {
      await _client
          .from(_table)
          .delete()
          .eq('stop_id', stopId)
          .eq('user_id', userId);
    }
  }

  /// [base] with the not-yet-synced toggles in [pending] applied on top.
  static Set<String> applyPending(Set<String> base, Map<String, bool> pending) {
    final result = {...base};
    pending.forEach((id, visited) {
      if (visited) {
        result.add(id);
      } else {
        result.remove(id);
      }
    });
    return result;
  }

  /// Best current answer for which of [stopIds] are visited: server state
  /// plus pending local toggles, or the device copy when offline/signed out.
  Future<Set<String>> loadVisited(String tripId, List<String> stopIds) async {
    final local = await loadLocal(tripId);
    try {
      final remote = await fetchRemote(stopIds);
      if (remote != null) {
        return applyPending(remote, local.pending);
      }
    } catch (_) {
      // Offline — fall back to the device copy below.
    }
    return applyPending(local.visited, local.pending);
  }
}

final stopVisitsRepositoryProvider = Provider<StopVisitsRepository>((ref) {
  return StopVisitsRepository(ref.watch(supabaseClientProvider));
});
