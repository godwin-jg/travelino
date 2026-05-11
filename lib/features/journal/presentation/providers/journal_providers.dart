import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/journal/data/journal_repository.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/shared/models/journal_entry.dart';

final journalEntriesProvider =
    FutureProvider.family<List<JournalEntry>, String>((ref, tripId) {
  return ref.watch(journalRepositoryProvider).getEntriesForTrip(tripId);
});

final tripSummaryProvider =
    FutureProvider.family<String, String>((ref, tripId) async {
  final entries =
      await ref.watch(journalRepositoryProvider).getEntriesForTrip(tripId);
  if (entries.isEmpty) return 'No journal entries to summarize.';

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

  Future<void> addNote({
    required String tripId,
    required String content,
    String? stopId,
  }) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final user = _ref.read(currentUserProvider);
      if (user == null) throw Exception('Not authenticated');

      final position = await _location.getCurrentLocation();

      final entry = JournalEntry(
        id: '',
        tripId: tripId,
        stopId: stopId,
        userId: user.id,
        entryType: 'note',
        content: content,
        recordedAt: DateTime.now(),
        lat: position.latitude,
        lng: position.longitude,
        createdAt: DateTime.now(),
      );

      await _repo.addEntry(entry);
      _ref.invalidate(journalEntriesProvider(tripId));
    });
  }

  Future<void> addPhotoEntry({
    required String tripId,
    required Uint8List bytes,
    required String fileName,
    String? stopId,
  }) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final user = _ref.read(currentUserProvider);
      if (user == null) throw Exception('Not authenticated');

      final position = await _location.getCurrentLocation();
      final photoUrl = await _repo.uploadPhoto(tripId, bytes, fileName);

      final entry = JournalEntry(
        id: '',
        tripId: tripId,
        stopId: stopId,
        userId: user.id,
        entryType: 'photo',
        photoUrl: photoUrl,
        recordedAt: DateTime.now(),
        lat: position.latitude,
        lng: position.longitude,
        createdAt: DateTime.now(),
      );

      await _repo.addEntry(entry);
      _ref.invalidate(journalEntriesProvider(tripId));
    });
  }

  Future<void> autoLogVisit({
    required String tripId,
    required String stopId,
    required String stopName,
  }) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final user = _ref.read(currentUserProvider);
      if (user == null) throw Exception('Not authenticated');

      final position = await _location.getCurrentLocation();

      final entry = JournalEntry(
        id: '',
        tripId: tripId,
        stopId: stopId,
        userId: user.id,
        entryType: 'visit',
        content: 'Arrived at $stopName',
        recordedAt: DateTime.now(),
        lat: position.latitude,
        lng: position.longitude,
        createdAt: DateTime.now(),
      );

      await _repo.addEntry(entry);
      _ref.invalidate(journalEntriesProvider(tripId));
    });
  }

  Future<void> addMilestone({
    required String tripId,
    required String milestoneText,
  }) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final user = _ref.read(currentUserProvider);
      if (user == null) throw Exception('Not authenticated');

      final position = await _location.getCurrentLocation();

      final entry = JournalEntry(
        id: '',
        tripId: tripId,
        userId: user.id,
        entryType: 'milestone',
        content: milestoneText,
        recordedAt: DateTime.now(),
        lat: position.latitude,
        lng: position.longitude,
        createdAt: DateTime.now(),
      );

      await _repo.addEntry(entry);
      _ref.invalidate(journalEntriesProvider(tripId));
    });
  }

  Future<void> generateSummaryForEntry({
    required String tripId,
    required JournalEntry entry,
  }) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final rawData = StringBuffer()
        ..writeln('Type: ${entry.entryType}')
        ..writeln('Time: ${entry.recordedAt.toIso8601String()}')
        ..writeln('Content: ${entry.content ?? ""}')
        ..writeln('Location: ${entry.lat}, ${entry.lng}');

      final summary = await _gemini.summarizeJournalEntry(
        rawData: rawData.toString(),
      );

      final updated = entry.copyWith(aiSummary: summary);
      await _repo.updateEntry(updated);
      _ref.invalidate(journalEntriesProvider(tripId));
    });
  }

  Future<void> deleteEntry({
    required String tripId,
    required String entryId,
  }) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      await _repo.deleteEntry(entryId);
      _ref.invalidate(journalEntriesProvider(tripId));
    });
  }

  Future<void> editNote({
    required String tripId,
    required JournalEntry entry,
    required String newContent,
  }) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final updated = entry.copyWith(content: newContent);
      await _repo.updateEntry(updated);
      _ref.invalidate(journalEntriesProvider(tripId));
    });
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
          final entries = await _repo.getEntriesForTrip(tripId);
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
