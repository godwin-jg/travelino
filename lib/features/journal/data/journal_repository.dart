import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/journal/data/photo_sanitizer.dart';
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

  /// Deletes the entry row and returns its `photo_url` (null for entries
  /// without a photo), so the caller can remove the file with [removePhoto].
  ///
  /// RLS turns a disallowed delete into "0 rows" rather than an error, so
  /// that case throws [JournalEntryNotDeletedException].
  Future<String?> deleteEntry(String id) async {
    final deleted =
        await _client.from(_table).delete().eq('id', id).select('photo_url');
    if (deleted.isEmpty) throw const JournalEntryNotDeletedException();
    return deleted.first['photo_url'] as String?;
  }

  /// Uploads a journal photo and returns its public URL.
  ///
  /// The bucket is public, so the photo's metadata (EXIF GPS, camera
  /// details, ...) is stripped here, for every caller, rather than trusted
  /// to the picker. [fileName]'s extension is replaced by the one matching
  /// the uploaded bytes, since storage infers the content type from it.
  Future<String> uploadPhoto(
    String tripId,
    Uint8List bytes,
    String fileName,
  ) async {
    final photo = await sanitizePhoto(bytes);
    final dot = fileName.lastIndexOf('.');
    final baseName = dot > 0 ? fileName.substring(0, dot) : fileName;
    final path = '$tripId/$baseName.${photo.extension}';

    await _client.storage.from(_bucket).uploadBinary(
          path,
          photo.bytes,
          fileOptions: const FileOptions(upsert: true),
        );

    return _client.storage.from(_bucket).getPublicUrl(path);
  }

  /// Deletes a journal photo from storage, given the public URL that
  /// [uploadPhoto] returned. The bucket is public, so a file left behind
  /// stays reachable at that URL. Throws if the file wasn't removed.
  Future<void> removePhoto(String tripId, String photoUrl) async {
    final path = photoPathFromUrl(photoUrl);
    // Only files in this trip's folder, never an arbitrary object.
    if (path == null || !path.startsWith('$tripId/')) return;
    final removed = await _client.storage.from(_bucket).remove([path]);
    if (removed.isEmpty) throw StateError('Journal photo $path was not removed');
  }

  /// The storage path (`<trip_id>/<file>`) inside a journal-photos public
  /// URL, or null for any other URL.
  static String? photoPathFromUrl(String url) {
    const marker = '/object/public/$_bucket/';
    final path = Uri.tryParse(url)?.path;
    if (path == null) return null;
    final i = path.indexOf(marker);
    if (i < 0) return null;
    final objectPath = Uri.decodeComponent(path.substring(i + marker.length));
    return objectPath.isEmpty ? null : objectPath;
  }
}

/// The entry was deleted but its photo file could not be removed.
class JournalPhotoNotRemovedException implements Exception {
  const JournalPhotoNotRemovedException(this.photoUrl);

  final String photoUrl;

  @override
  String toString() =>
      'Entry deleted, but its photo could not be removed from storage.';
}

/// The delete matched no row the user may delete: someone else's entry, or
/// one that's already gone.
class JournalEntryNotDeletedException implements Exception {
  const JournalEntryNotDeletedException();

  @override
  String toString() =>
      'This entry could not be deleted. You can only delete entries you added.';
}

final journalRepositoryProvider = Provider<JournalRepository>((ref) {
  return JournalRepository(ref.watch(supabaseClientProvider));
});
