import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/journal_entry.dart';

class JournalRepository {
  JournalRepository(this._client);

  final SupabaseClient _client;
  static const _table = 'journal_entries';
  static const _bucket = 'journal-photos';

  Future<List<JournalEntry>> getEntriesForTrip(String tripId) async {
    final response = await _client
        .from(_table)
        .select()
        .eq('trip_id', tripId)
        .order('recorded_at');

    return (response as List)
        .map((e) => JournalEntry.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<JournalEntry> addEntry(JournalEntry entry) async {
    final data = entry.toJson()
      ..remove('id')
      ..remove('created_at');

    final response =
        await _client.from(_table).insert(data).select().single();

    return JournalEntry.fromJson(response);
  }

  Future<JournalEntry> updateEntry(JournalEntry entry) async {
    final data = entry.toJson()
      ..remove('id')
      ..remove('created_at');

    final response = await _client
        .from(_table)
        .update(data)
        .eq('id', entry.id)
        .select()
        .single();

    return JournalEntry.fromJson(response);
  }

  Future<void> deleteEntry(String id) async {
    await _client.from(_table).delete().eq('id', id);
  }

  Future<String> uploadPhoto(
    String tripId,
    Uint8List bytes,
    String fileName,
  ) async {
    final path = '$tripId/$fileName';

    await _client.storage.from(_bucket).uploadBinary(
          path,
          bytes,
          fileOptions: const FileOptions(upsert: true),
        );

    return _client.storage.from(_bucket).getPublicUrl(path);
  }

  Future<Map<String?, List<JournalEntry>>> getEntriesGroupedByStop(
    String tripId,
  ) async {
    final entries = await getEntriesForTrip(tripId);
    final grouped = <String?, List<JournalEntry>>{};

    for (final entry in entries) {
      grouped.putIfAbsent(entry.stopId, () => []).add(entry);
    }

    return grouped;
  }
}

final journalRepositoryProvider = Provider<JournalRepository>((ref) {
  return JournalRepository(ref.watch(supabaseClientProvider));
});
