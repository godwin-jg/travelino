import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/journal/data/journal_repository.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/journal_entry.dart';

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

final tripSummaryProvider =
    FutureProvider.family<String, String>((ref, tripId) async {
  // 1. Check if the trip already has a manually written narrative
  final trip = await ref.watch(tripDetailProvider(tripId).future);
  if (trip != null &&
      trip.aiItinerary != null &&
      trip.aiItinerary!['custom_narrative'] != null) {
    return trip.aiItinerary!['custom_narrative'] as String;
  }

  // 2. Fall back to generating from journal entries
  final entries =
      await ref.watch(journalRepositoryProvider).getEntriesForTrip(tripId);
  if (entries.isEmpty) return '';

  final gemini = ref.watch(geminiServiceProvider);
  final buffer = StringBuffer();
  for (final entry in entries) {
    buffer.writeln(
      '${entry.entryType} at ${entry.recordedAt.toIso8601String()}: '
      '${entry.content ?? entry.aiSummary ?? "photo entry"}',
    );
  }

  return gemini.summarizeJournalEntry(rawData: buffer.toString());
});


class JournalNotifier extends StateNotifier<AsyncValue<void>> {
  JournalNotifier(this._ref) : super(const AsyncData(null));

  final Ref _ref;

  JournalRepository get _repo => _ref.read(journalRepositoryProvider);
  GeminiService get _gemini => _ref.read(geminiServiceProvider);
  LocationService get _location => _ref.read(locationServiceProvider);

  JournalEntriesNotifier _entries(String tripId) =>
      _ref.read(journalEntriesProvider(tripId).notifier);

  String _tempId() => 'temp_${DateTime.now().microsecondsSinceEpoch}';

  /// Best-effort location lookup — returns nulls on failure so adds never
  /// block on GPS. The entry will simply be saved without coordinates.
  Future<({double? lat, double? lng})> _tryLocation() async {
    try {
      final pos = await _location.getCurrentLocation();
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

    try {
      final coords = await _tryLocation();
      final photoUrl = await _repo.uploadPhoto(tripId, bytes, fileName);
      final toSave = optimistic.copyWith(
        photoUrl: photoUrl,
        lat: coords.lat,
        lng: coords.lng,
      );
      final real = await _repo.addEntry(toSave);
      _entries(tripId).replaceLocal(tempId, real);
      state = const AsyncData(null);
    } catch (e, st) {
      _entries(tripId).removeLocal(tempId);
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

    try {
      await _repo.deleteEntry(entryId);
      state = const AsyncData(null);
    } catch (e, st) {
      if (removed != null) _entries(tripId).addLocal(removed);
      state = AsyncError(e, st);
      rethrow;
    }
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
