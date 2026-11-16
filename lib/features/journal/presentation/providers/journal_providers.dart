import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/journal/data/journal_repository.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/journal_entry.dart';
import 'package:travelino/shared/models/trip.dart';

/// Holds the journal entries for a trip in local state so that adds/edits/
/// deletes can be reflected in the UI before the round-trip to Supabase
/// completes. Mutations are applied optimistically and reverted on failure;
/// errors are rethrown so callers can show the user what went wrong instead
/// of silently swallowing them.
class JournalEntriesNotifier
    extends FamilyAsyncNotifier<List<JournalEntry>, String> {
  @override
  Future<List<JournalEntry>> build(String tripId) {
    return ref.read(journalRepositoryProvider).getEntriesForTrip(tripId);
  }

  void addLocal(JournalEntry entry) {
    final current = state.valueOrNull ?? const [];
    final next = [...current, entry]
      ..sort((a, b) => a.recordedAt.compareTo(b.recordedAt));
    state = AsyncValue.data(next);
  }

  void replaceLocal(String oldId, JournalEntry newEntry) {
    final current = state.valueOrNull ?? const [];
    state = AsyncValue.data(
      current.map((e) => e.id == oldId ? newEntry : e).toList(),
    );
  }

  void updateLocal(JournalEntry updated) {
    final current = state.valueOrNull ?? const [];
    state = AsyncValue.data(
      current.map((e) => e.id == updated.id ? updated : e).toList(),
    );
  }

  void removeLocal(String id) {
    final current = state.valueOrNull ?? const [];
    state = AsyncValue.data(current.where((e) => e.id != id).toList());
  }

  Future<void> refresh() async {
    final entries =
        await ref.read(journalRepositoryProvider).getEntriesForTrip(arg);
    state = AsyncValue.data(entries);
  }
}

final journalEntriesProvider = AsyncNotifierProvider.family<
    JournalEntriesNotifier, List<JournalEntry>, String>(
  JournalEntriesNotifier.new,
);

/// Optimistic entries carry a local id until Supabase returns the real row;
/// they can't be edited, summarized or deleted yet.
bool isUnsavedJournalEntry(JournalEntry entry) => entry.id.startsWith('temp_');

/// Keys in `trips.ai_itinerary` holding the trip story. The user's own text
/// wins over the AI one. Neither is published with a plan (PlanPrivacy only
/// copies its allow-listed keys).
const _customNarrativeKey = 'custom_narrative';
const _aiNarrativeKey = 'ai_narrative';

String? _savedStory(Trip? trip) {
  final itinerary = trip?.aiItinerary;
  if (itinerary == null) return null;
  for (final key in const [_customNarrativeKey, _aiNarrativeKey]) {
    final story = itinerary[key]?.toString();
    if (story != null && story.trim().isNotEmpty) return story;
  }
  return null;
}

/// The trip's story: the one the user wrote, else the saved AI story, else a
/// new AI story written from the journal and saved on the trip, so it isn't
/// regenerated (re-billed and reworded) on every visit. Only [regenerate]
/// replaces a saved story.
class TripStoryNotifier extends FamilyAsyncNotifier<String, String> {
  @override
  Future<String> build(String tripId) async {
    // Watch only the saved story, so unrelated trip updates don't rebuild
    // this (and can't trigger a generation).
    final saved = await ref.watch(
      tripDetailProvider(tripId).selectAsync(_savedStory),
    );
    if (saved != null) return saved;
    return _generateAndSave(tripId, fresh: false);
  }

  Future<void>? _regenerating;

  /// Writes a new AI story from the journal, replacing the saved one and any
  /// story the user wrote. On failure the current story stays and the error
  /// is rethrown for the caller to show.
  ///
  /// One at a time: a call while one is running joins it rather than
  /// starting a second (billed) Gemini request. Note that the state set
  /// meanwhile is a reload that keeps the previous value, so screens that
  /// skip reloads must track progress themselves.
  Future<void> regenerate() {
    return _regenerating ??=
        _regenerate().whenComplete(() => _regenerating = null);
  }

  Future<void> _regenerate() async {
    final previous = state;
    state = const AsyncLoading();
    try {
      final story = await _generateAndSave(
        arg,
        fresh: true,
        // Replacing a story on screen: make sure a different one comes back.
        varyRequest: previous.valueOrNull?.isNotEmpty ?? false,
      );
      // No journal entries: nothing was written or saved.
      if (story.isEmpty) throw StateError('No journal entries to tell');
      state = AsyncData(story);
    } catch (e) {
      state = previous;
      rethrow;
    }
    // Let the screen see that the user's own story is gone.
    ref.invalidate(tripDetailProvider(arg));
  }

  /// [fresh]: an explicit request, which replaces the user's own story and
  /// fails if it can't be saved. [varyRequest]: make the input unique, so
  /// GeminiService's response cache (keyed on the input) can't hand back the
  /// story being replaced.
  Future<String> _generateAndSave(
    String tripId, {
    required bool fresh,
    bool varyRequest = false,
  }) async {
    final entries =
        await ref.read(journalRepositoryProvider).getEntriesForTrip(tripId);
    if (entries.isEmpty) return '';

    final buffer = StringBuffer();
    for (final entry in entries) {
      buffer.writeln(
        '${entry.entryType} at ${entry.recordedAt.toIso8601String()}: '
        '${entry.content ?? entry.aiSummary ?? "photo entry"}',
      );
    }
    if (varyRequest) {
      buffer.writeln(
        '(New version requested ${DateTime.now().toUtc().toIso8601String()}: '
        'retell the trip in a fresh way.)',
      );
    }

    final story = await ref
        .read(geminiServiceProvider)
        .summarizeJournalEntry(rawData: buffer.toString());

    try {
      await _save(tripId, story, replaceCustom: fresh);
    } catch (e) {
      // Regenerating must also drop the user's story, so a failed save is a
      // failed regenerate. Otherwise the story is still shown, and the save
      // is retried on the next visit.
      if (fresh) rethrow;
      debugPrint('Could not save the story for trip $tripId: $e');
    }
    return story;
  }

  Future<void> _save(
    String tripId,
    String story, {
    required bool replaceCustom,
  }) async {
    final repo = ref.read(tripDetailRepositoryProvider);
    final trip = await repo.getTrip(tripId);
    final itinerary = trip?.aiItinerary;
    // A trip without a plan has no itinerary. Creating one just to hold the
    // story would make the trip look planned (plan badge, "Plan" button),
    // so such trips keep the story for this session only.
    if (itinerary == null) return;

    final updated = {...itinerary, _aiNarrativeKey: story};
    if (replaceCustom) updated.remove(_customNarrativeKey);
    await repo.updateItinerary(tripId, updated);
  }
}

final tripSummaryProvider =
    AsyncNotifierProvider.family<TripStoryNotifier, String, String>(
  TripStoryNotifier.new,
);


class JournalNotifier extends StateNotifier<AsyncValue<void>> {
  JournalNotifier(this._ref) : super(const AsyncData(null));

  final Ref _ref;

  JournalRepository get _repo => _ref.read(journalRepositoryProvider);
  GeminiService get _gemini => _ref.read(geminiServiceProvider);
  LocationService get _location => _ref.read(locationServiceProvider);

  JournalEntriesNotifier _entries(String tripId) =>
      _ref.read(journalEntriesProvider(tripId).notifier);

  String _tempId() => 'temp_${DateTime.now().microsecondsSinceEpoch}';

  /// After a saved add, edit or delete: the home "Your memories" carousel
  /// reads journal entries too.
  void _journalChanged() => _ref.invalidate(recentJournalMemoriesProvider);

  /// Best-effort location lookup — returns nulls on failure so adds never
  /// block on GPS (at most a few seconds, then the last known position). The
  /// entry will simply be saved without coordinates.
  Future<({double? lat, double? lng})> _tryLocation() async {
    try {
      final pos = await _location.getCurrentLocation(
        timeLimit: const Duration(seconds: 4),
      );
      return (lat: pos.latitude, lng: pos.longitude);
    } catch (_) {
      return (lat: null, lng: null);
    }
  }

  Future<void> addNote({
    required String tripId,
    required String content,
    String? stopId,
    Future<String?>? stopIdFuture,
  }) async {
    final user = _ref.read(currentUserProvider);
    if (user == null) throw Exception('Not authenticated');

    final tempId = _tempId();
    final now = DateTime.now();
    final optimistic = JournalEntry(
      id: tempId,
      tripId: tripId,
      stopId: stopId,
      userId: user.id,
      entryType: 'note',
      content: content,
      recordedAt: now,
      createdAt: now,
    );

    _entries(tripId).addLocal(optimistic);
    state = const AsyncLoading();

    try {
      final resolvedStopId = stopId ?? await stopIdFuture;
      final coords = await _tryLocation();
      final toSave = optimistic.copyWith(
        stopId: resolvedStopId,
        lat: coords.lat,
        lng: coords.lng,
      );
      final real = await _repo.addEntry(toSave);
      _entries(tripId).replaceLocal(tempId, real);
      state = const AsyncData(null);
      _journalChanged();
    } catch (e, st) {
      _entries(tripId).removeLocal(tempId);
      state = AsyncError(e, st);
      rethrow;
    }
  }

  Future<void> addPhotoEntry({
    required String tripId,
    required Uint8List bytes,
    required String fileName,
    String? stopId,
  }) async {
    final user = _ref.read(currentUserProvider);
    if (user == null) throw Exception('Not authenticated');

    final tempId = _tempId();
    final now = DateTime.now();
    final optimistic = JournalEntry(
      id: tempId,
      tripId: tripId,
      stopId: stopId,
      userId: user.id,
      entryType: 'photo',
      recordedAt: now,
      createdAt: now,
    );

    _entries(tripId).addLocal(optimistic);
    state = const AsyncLoading();

    String? photoUrl;
    try {
      final coords = await _tryLocation();
      photoUrl = await _repo.uploadPhoto(tripId, bytes, fileName);
      final toSave = optimistic.copyWith(
        photoUrl: photoUrl,
        lat: coords.lat,
        lng: coords.lng,
      );
      final real = await _repo.addEntry(toSave);
      _entries(tripId).replaceLocal(tempId, real);
      state = const AsyncData(null);
      _journalChanged();
    } catch (e, st) {
      _entries(tripId).removeLocal(tempId);
      // The upload worked but the entry didn't save: don't leave the photo
      // publicly reachable with nothing pointing at it.
      if (photoUrl != null) {
        try {
          await _repo.removePhoto(tripId, photoUrl);
        } catch (cleanupError) {
          debugPrint('Could not remove orphaned photo $photoUrl: $cleanupError');
        }
      }
      state = AsyncError(e, st);
      rethrow;
    }
  }

  Future<void> autoLogVisit({
    required String tripId,
    required String stopId,
    required String stopName,
  }) async {
    final user = _ref.read(currentUserProvider);
    if (user == null) throw Exception('Not authenticated');

    final tempId = _tempId();
    final now = DateTime.now();
    final optimistic = JournalEntry(
      id: tempId,
      tripId: tripId,
      stopId: stopId,
      userId: user.id,
      entryType: 'visit',
      content: 'Arrived at $stopName',
      recordedAt: now,
      createdAt: now,
    );

    _entries(tripId).addLocal(optimistic);
    state = const AsyncLoading();

    try {
      final coords = await _tryLocation();
      final toSave = optimistic.copyWith(lat: coords.lat, lng: coords.lng);
      final real = await _repo.addEntry(toSave);
      _entries(tripId).replaceLocal(tempId, real);
      state = const AsyncData(null);
      _journalChanged();
    } catch (e, st) {
      _entries(tripId).removeLocal(tempId);
      state = AsyncError(e, st);
      rethrow;
    }
  }

  Future<void> addMilestone({
    required String tripId,
    required String milestoneText,
  }) async {
    final user = _ref.read(currentUserProvider);
    if (user == null) throw Exception('Not authenticated');

    final tempId = _tempId();
    final now = DateTime.now();
    final optimistic = JournalEntry(
      id: tempId,
      tripId: tripId,
      userId: user.id,
      entryType: 'milestone',
      content: milestoneText,
      recordedAt: now,
      createdAt: now,
    );

    _entries(tripId).addLocal(optimistic);
    state = const AsyncLoading();

    try {
      final coords = await _tryLocation();
      final toSave = optimistic.copyWith(lat: coords.lat, lng: coords.lng);
      final real = await _repo.addEntry(toSave);
      _entries(tripId).replaceLocal(tempId, real);
      state = const AsyncData(null);
      _journalChanged();
    } catch (e, st) {
      _entries(tripId).removeLocal(tempId);
      state = AsyncError(e, st);
      rethrow;
    }
  }

  Future<void> generateSummaryForEntry({
    required String tripId,
    required JournalEntry entry,
  }) async {
    final previous = entry;
    state = const AsyncLoading();

    try {
      final rawData = StringBuffer()
        ..writeln('Type: ${entry.entryType}')
        ..writeln('Time: ${entry.recordedAt.toIso8601String()}')
        ..writeln('Content: ${entry.content ?? ""}')
        ..writeln('Location: ${entry.lat}, ${entry.lng}');

      final summary = await _gemini.summarizeJournalEntry(
        rawData: rawData.toString(),
      );
      final updated = entry.copyWith(aiSummary: summary);
      _entries(tripId).updateLocal(updated);
      await _repo.updateEntry(updated);
      state = const AsyncData(null);
      _journalChanged();
    } catch (e, st) {
      _entries(tripId).updateLocal(previous);
      state = AsyncError(e, st);
      rethrow;
    }
  }

  Future<void> deleteEntry({
    required String tripId,
    required String entryId,
  }) async {
    final current = _ref.read(journalEntriesProvider(tripId)).valueOrNull ?? const [];
    JournalEntry? removed;
    for (final e in current) {
      if (e.id == entryId) {
        removed = e;
        break;
      }
    }

    _entries(tripId).removeLocal(entryId);
    state = const AsyncLoading();

    final String? photoUrl;
    try {
      photoUrl = await _repo.deleteEntry(entryId);
    } catch (e, st) {
      if (removed != null) _entries(tripId).addLocal(removed);
      state = AsyncError(e, st);
      rethrow;
    }

    // The row is gone from here on, so never put the entry back. Its photo
    // sits in a public bucket and stays reachable until the file goes too.
    _journalChanged();
    if (photoUrl != null) {
      try {
        await _repo.removePhoto(tripId, photoUrl);
      } catch (e, st) {
        debugPrint('Could not remove photo $photoUrl: $e');
        final error = JournalPhotoNotRemovedException(photoUrl);
        state = AsyncError(error, st);
        throw error;
      }
    }
    state = const AsyncData(null);
  }

  Future<void> editNote({
    required String tripId,
    required JournalEntry entry,
    required String newContent,
  }) async {
    final previous = entry;
    final updated = entry.copyWith(content: newContent);

    _entries(tripId).updateLocal(updated);
    state = const AsyncLoading();

    try {
      await _repo.updateEntry(updated);
      state = const AsyncData(null);
      _journalChanged();
    } catch (e, st) {
      _entries(tripId).updateLocal(previous);
      state = AsyncError(e, st);
      rethrow;
    }
  }

  Future<void> updateEntrySummary({
    required String tripId,
    required JournalEntry entry,
    required String summary,
  }) async {
    final previous = entry;
    final updated = entry.copyWith(aiSummary: summary);

    _entries(tripId).updateLocal(updated);
    state = const AsyncLoading();

    try {
      await _repo.updateEntry(updated);
      state = const AsyncData(null);
      _journalChanged();
    } catch (e, st) {
      _entries(tripId).updateLocal(previous);
      state = AsyncError(e, st);
      rethrow;
    }
  }

  Future<void> checkProximityAndLog({
    required String tripId,
  }) async {
    try {
      final position = await _location.getCurrentLocation();
      final stops =
          await _ref.read(stopRepositoryProvider).getStopsForTrip(tripId);

      for (final stop in stops) {
        final distance = _location.calculateDistance(
          position.latitude,
          position.longitude,
          stop.lat,
          stop.lng,
        );

        if (distance <= 0.2) {
          final entries =
              _ref.read(journalEntriesProvider(tripId)).valueOrNull ??
                  const [];
          final alreadyLogged = entries.any(
            (e) =>
                e.stopId == stop.id &&
                e.entryType == 'visit' &&
                DateTime.now().difference(e.recordedAt).inMinutes < 60,
          );

          if (!alreadyLogged) {
            await autoLogVisit(
              tripId: tripId,
              stopId: stop.id,
              stopName: stop.name,
            );
          }
        }
      }
    } catch (_) {}
  }
}

final journalNotifierProvider =
    StateNotifierProvider<JournalNotifier, AsyncValue<void>>((ref) {
  return JournalNotifier(ref);
});
