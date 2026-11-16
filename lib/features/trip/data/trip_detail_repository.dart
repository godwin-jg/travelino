import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/trip.dart';

class TripDetailRepository {
  TripDetailRepository(this._client);

  final SupabaseClient _client;
  static const _table = 'trips';
  static const _journalPhotosBucket = 'journal-photos';

  /// TIMESTAMPTZ columns get an explicit UTC instant. A local DateTime's
  /// offset-less ISO string is read by Postgres in the session zone (UTC),
  /// which shifts the stored moment by the device's UTC offset.
  static String _utc(DateTime t) => t.toUtc().toIso8601String();

  Future<Trip?> getTrip(String id) async {
    final response =
        await _client.from(_table).select().eq('id', id).maybeSingle();
    if (response == null) return null;
    return Trip.fromJson(response);
  }

  Future<Trip> updateTrip(Trip trip) async {
    final data = trip.toJson()
      ..remove('created_at')
      // Columns with their own writers. Callers often hold an older copy of
      // the trip, and writing these back would undo those writers: status
      // and completed_at move only through [updateTripStatus], share_code
      // only through the rotate RPC, template_id through [setTripTemplate],
      // and budget_spent is derived from the selected stops.
      ..remove('status')
      ..remove('completed_at')
      ..remove('share_code')
      ..remove('template_id')
      ..remove('budget_spent')
      ..['updated_at'] = _utc(DateTime.now());

    final response =
        await _client.from(_table).update(data).eq('id', trip.id).select().single();
    return Trip.fromJson(response);
  }

  /// Writes only the saved plan, leaving every other column untouched.
  /// Throws when no row was updated: RLS turns a write the caller may not
  /// make (e.g. a view-only collaborator) into "0 rows", not an error.
  Future<void> updateItinerary(
    String tripId,
    Map<String, dynamic> itinerary,
  ) async {
    final updated = await _client
        .from(_table)
        .update({
          'ai_itinerary': itinerary,
          'updated_at': _utc(DateTime.now()),
        })
        .eq('id', tripId)
        .select('id');
    if (updated.isEmpty) {
      throw StateError('Plan for trip $tripId was not saved');
    }
  }

  Future<void> updateCurrency(String tripId, String currency) async {
    await _client.from(_table).update({
      'currency': currency,
      'updated_at': _utc(DateTime.now()),
    }).eq('id', tripId);
  }

  /// Links a trip to the plan template it was promoted into, so the template's
  /// completion_count bumps (via the trips completion trigger) when the trip is
  /// later marked complete.
  Future<void> setTripTemplate(String tripId, String templateId) async {
    await _client.from(_table).update({
      'template_id': templateId,
      'updated_at': _utc(DateTime.now()),
    }).eq('id', tripId);
  }

  /// Moves a trip forward through draft/planned -> active -> completed.
  ///
  /// Each transition is guarded by the row's current status, so it happens at
  /// most once: resuming navigation on an active trip keeps its real
  /// started_at, a stray 'active' never reopens a completed trip, and
  /// completing twice doesn't re-fire the completion trigger. A guarded
  /// no-op is not an error.
  Future<void> updateTripStatus(String id, String status) async {
    final now = _utc(DateTime.now());
    final updates = <String, dynamic>{'status': status, 'updated_at': now};
    final List<String> allowedFrom;
    switch (status) {
      case 'planned':
        allowedFrom = const ['draft'];
      case 'active':
        updates['started_at'] = now;
        allowedFrom = const ['draft', 'planned'];
      case 'completed':
        updates['completed_at'] = now;
        allowedFrom = const ['draft', 'planned', 'active'];
      default:
        throw ArgumentError.value(status, 'status', 'Unsupported transition');
    }
    await _client
        .from(_table)
        .update(updates)
        .eq('id', id)
        .inFilter('status', allowedFrom);
  }

  /// Deletes a trip the current user owns, and its journal photos.
  ///
  /// The photos go first: the bucket's delete policy checks trip ownership,
  /// which can no longer pass once the trips row is gone, so files left
  /// behind would stay publicly reachable with no way to remove them. Throws
  /// (and leaves the trip in place) if any photo could not be removed.
  Future<void> deleteTrip(String tripId) async {
    // Collaborators may delete journal photos but not the trip. Check first,
    // so a collaborator's attempt can't wipe the photos and then fail.
    final userId = _client.auth.currentUser?.id;
    final owned = userId == null
        ? null
        : await _client
            .from(_table)
            .select('id')
            .eq('id', tripId)
            .eq('user_id', userId)
            .maybeSingle();
    if (owned == null) {
      throw StateError('Only the owner can delete trip $tripId');
    }

    final bucket = _client.storage.from(_journalPhotosBucket);
    const pageSize = 100;
    while (true) {
      // Always page from offset 0: each pass removes what the last one listed.
      final files = await bucket.list(
        path: tripId,
        searchOptions: const SearchOptions(limit: pageSize),
      );
      // Entries without an id are folder placeholders, not objects.
      final paths = [
        for (final f in files)
          if (f.id != null) '$tripId/${f.name}',
      ];
      if (paths.isEmpty) break;
      final removed = await bucket.remove(paths);
      if (removed.length < paths.length) {
        throw StateError(
          'Removed ${removed.length} of ${paths.length} journal photos for '
          'trip $tripId',
        );
      }
      if (files.length < pageSize) break;
    }
    // RLS turns a delete the caller may not make into "0 rows", not an error.
    final deleted =
        await _client.from(_table).delete().eq('id', tripId).select('id');
    if (deleted.isEmpty) {
      throw StateError('Trip $tripId was not deleted');
    }
  }

  /// Throws when the story could not be saved (see [updateItinerary]).
  Future<void> updateCustomNarrative(String tripId, String? narrative) async {
    final trip = await getTrip(tripId);
    if (trip == null) throw StateError('Trip $tripId not found');

    final existingItinerary = trip.aiItinerary ?? {};
    final updatedItinerary = {...existingItinerary};
    if (narrative == null) {
      updatedItinerary.remove('custom_narrative');
    } else {
      updatedItinerary['custom_narrative'] = narrative;
    }

    await updateItinerary(tripId, updatedItinerary);
  }
}

final tripDetailRepositoryProvider = Provider<TripDetailRepository>((ref) {
  return TripDetailRepository(ref.watch(supabaseClientProvider));
});
