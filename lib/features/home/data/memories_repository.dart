import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/shared/models/journal_entry.dart';
import 'package:travelino/shared/models/trip.dart';

typedef JournalMemory = ({
  JournalEntry entry,
  String tripId,
  String tripTitle,
});

typedef TripMemories = ({
  Trip trip,
  List<JournalEntry> entries,
});

/// Journal-entry queries for the Home memories carousel and the /memories
/// screen, across every trip the user owns or has joined.
///
/// Each query filters on the user's trip ids (`trip_id IN (...)`) instead of
/// leaving row selection to RLS. The journal_entries SELECT policies call
/// SECURITY DEFINER functions (is_trip_owner / is_trip_collaborator) that
/// Postgres can't inline, so an unscoped query runs them on every user's
/// rows and gets slower as the whole user base grows. The trip_id filter
/// uses idx_journal_entries_trip_id, so RLS only checks the caller's own
/// rows.
class MemoriesRepository {
  MemoriesRepository(this._client, this._trips);

  final SupabaseClient _client;
  final TripRepository _trips;

  static const _table = 'journal_entries';

  /// Upper bound for the /memories screen (Supabase's default max rows).
  static const _maxEntries = 1000;

  /// Trip ids per `in.(...)` filter. Keeps each request URL around 4 KB.
  static const _idsPerQuery = 100;

  /// Rows that can hold a memory: a photo, or some text.
  static const _memoryFilter = 'photo_url.not.is.null,content.not.is.null';

  /// Newest-first memories (a photo entry with a photo, or any entry with
  /// text) for the Home carousel.
  Future<List<JournalMemory>> getRecentMemories({int limit = 15}) async {
    final rows = await _newestMemoryRows(
      // A plain (left) embed rather than `!inner`: the trip_id filter already
      // limits rows to the user's trips, and a left join keeps the plan
      // driven by the journal_entries index instead of a scan of trips.
      columns: '*, trips(title, start_location_name, end_location_name)',
      // Over-fetch: empty-string content is only filtered client-side.
      limit: limit * 2,
    );

    final memories = <JournalMemory>[];
    for (final row in rows) {
      // No visible trip row (e.g. access removed since the id lookup): skip
      // it, as the old `!inner` join did.
      final trip = row['trips'] as Map<String, dynamic>?;
      if (trip == null) continue;
      final entry = JournalEntry.fromJson(row);
      final hasPhoto = entry.entryType == 'photo' && entry.photoUrl != null;
      final hasText = entry.content != null && entry.content!.isNotEmpty;
      if (!hasPhoto && !hasText) continue;
      final title = trip['title'] as String? ??
          '${trip['start_location_name']} → ${trip['end_location_name']}';
      memories.add((entry: entry, tripId: entry.tripId, tripTitle: title));
      if (memories.length >= limit) break;
    }
    return memories;
  }

  /// Every trip that has at least one memory, most recently updated trip
  /// first, entries oldest first within a trip.
  Future<List<TripMemories>> getMemoriesByTrip() async {
    // Newest first so the cap drops the oldest entries, not the newest;
    // walked in reverse below to keep each trip's entries oldest first.
    final rows = await _newestMemoryRows(columns: '*', limit: _maxEntries);

    final byTrip = <String, List<JournalEntry>>{};
    for (final row in rows.reversed) {
      final entry = JournalEntry.fromJson(row);
      final keep = entry.entryType == 'photo'
          ? entry.photoUrl != null
          : entry.content != null && entry.content!.isNotEmpty;
      if (keep) (byTrip[entry.tripId] ??= []).add(entry);
    }
    if (byTrip.isEmpty) return const [];

    final tripIds = byTrip.keys.toList();
    final tripRows = await _inSlices(
      tripIds,
      (ids) => _client
          .from('trips')
          .select()
          .inFilter('id', ids)
          .order('updated_at', ascending: false),
    );
    final trips = [for (final json in tripRows) Trip.fromJson(json)];
    if (tripIds.length > _idsPerQuery) {
      // Each slice came back sorted on its own.
      trips.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    }

    return [
      for (final trip in trips) (trip: trip, entries: byTrip[trip.id]!),
    ];
  }

  /// Up to [limit] journal rows that may hold a memory, newest first (rows
  /// without a recorded_at last), from the trips the user owns or has
  /// joined.
  Future<List<Map<String, dynamic>>> _newestMemoryRows({
    required String columns,
    required int limit,
  }) async {
    final tripIds = await _trips.accessibleTripIds();
    if (tripIds.isEmpty) return const [];

    final rows = await _inSlices(
      tripIds,
      (ids) => _client
          .from(_table)
          .select(columns)
          .inFilter('trip_id', ids)
          .or(_memoryFilter)
          .order('recorded_at', ascending: false, nullsFirst: false)
          .limit(limit),
    );
    if (tripIds.length <= _idsPerQuery) return rows;
    // Each slice was sorted and capped on its own: merge, then re-cap.
    rows.sort(_newestFirst);
    return rows.take(limit).toList();
  }

  /// Runs [query] once per slice of [ids] (at most [_idsPerQuery] each, in
  /// parallel) and concatenates the rows in slice order.
  Future<List<Map<String, dynamic>>> _inSlices(
    List<String> ids,
    Future<PostgrestList> Function(List<String> slice) query,
  ) async {
    final results = await Future.wait([
      for (var i = 0; i < ids.length; i += _idsPerQuery)
        query(ids.sublist(i, math.min(i + _idsPerQuery, ids.length))),
    ]);
    if (results.length == 1) return results.single;
    return [for (final rows in results) ...rows];
  }

  /// Same order as `.order('recorded_at', ascending: false,
  /// nullsFirst: false)`.
  static int _newestFirst(Map<String, dynamic> a, Map<String, dynamic> b) {
    final ra = a['recorded_at'] as String?;
    final rb = b['recorded_at'] as String?;
    if (ra == null || rb == null) {
      return (ra == null ? 1 : 0) - (rb == null ? 1 : 0);
    }
    return DateTime.parse(rb).compareTo(DateTime.parse(ra));
  }
}

final memoriesRepositoryProvider = Provider<MemoriesRepository>((ref) {
  return MemoriesRepository(
    ref.watch(supabaseClientProvider),
    ref.watch(tripRepositoryProvider),
  );
});
