import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';

class OfflineCacheService {
  OfflineCacheService({
    required this.tripRepository,
    required this.stopRepository,
    required this.placesService,
  });

  final TripRepository tripRepository;
  final StopRepository stopRepository;
  final PlacesService placesService;

  static const _tripsBox = 'offline_trips';
  static const _stopsBox = 'offline_stops';
  static const _placesBox = 'offline_places';

  Box<Map> get _trips => Hive.box<Map>(_tripsBox);
  Box<Map> get _stops => Hive.box<Map>(_stopsBox);
  Box<Map> get _places => Hive.box<Map>(_placesBox);

  Future<void> cacheTrip(Trip trip) async {
    await _trips.put(trip.id, trip.toJson());
  }

  Trip? getCachedTrip(String id) {
    final data = _trips.get(id);
    if (data == null) return null;
    return Trip.fromJson(Map<String, dynamic>.from(data));
  }

  List<Trip> getCachedTrips() {
    return _trips.values
        .map((data) => Trip.fromJson(Map<String, dynamic>.from(data)))
        .toList();
  }

  Future<void> cacheStops(String tripId, List<Stop> stops) async {
    final encoded = stops.map((s) => s.toJson()).toList();
    await _stops.put(tripId, {'stops': encoded});
  }

  List<Stop> getCachedStops(String tripId) {
    final data = _stops.get(tripId);
    if (data == null) return [];
    final list = (data['stops'] as List?)?.cast<Map>() ?? [];
    return list
        .map((s) => Stop.fromJson(Map<String, dynamic>.from(s)))
        .toList();
  }

  Future<void> cachePlaceData(
      String placeId, Map<String, dynamic> data) async {
    await _places.put(placeId, data);
  }

  Map<String, dynamic>? getCachedPlaceData(String placeId) {
    final data = _places.get(placeId);
    if (data == null) return null;
    return Map<String, dynamic>.from(data);
  }

  Future<void> clearCache() async {
    await _trips.clear();
    await _stops.clear();
    await _places.clear();
  }

  Future<int> getCacheSize() async {
    int totalBytes = 0;
    for (final value in _trips.values) {
      totalBytes += utf8.encode(jsonEncode(value)).length;
    }
    for (final value in _stops.values) {
      totalBytes += utf8.encode(jsonEncode(value)).length;
    }
    for (final value in _places.values) {
      totalBytes += utf8.encode(jsonEncode(value)).length;
    }
    return totalBytes;
  }

  Future<void> downloadTripForOffline(
    String tripId, {
    void Function(double progress)? onProgress,
  }) async {
    final trips = await tripRepository.getTrips();
    final trip = trips.cast<Trip?>().firstWhere(
      (t) => t!.id == tripId,
      orElse: () => null,
    );
    if (trip == null) {
      throw Exception('Trip $tripId not found for offline download');
    }
    await cacheTrip(trip);
    onProgress?.call(0.2);

    final stops = await stopRepository.getStopsForTrip(tripId);
    await cacheStops(tripId, stops);
    onProgress?.call(0.5);

    final placesToFetch =
        stops.where((s) => s.placeId != null && s.placeId!.isNotEmpty).toList();
    for (var i = 0; i < placesToFetch.length; i++) {
      try {
        final details = await placesService.getPlaceDetails(
            placeId: placesToFetch[i].placeId!);
        await cachePlaceData(placesToFetch[i].placeId!, details);
      } catch (_) {}
      final placeProgress = 0.5 + (0.5 * (i + 1) / placesToFetch.length);
      onProgress?.call(placeProgress);
    }

    if (placesToFetch.isEmpty) {
      onProgress?.call(1.0);
    }
  }

  bool isOfflineCached(String tripId) {
    return _trips.containsKey(tripId);
  }
}

final offlineCacheServiceProvider = Provider<OfflineCacheService>((ref) {
  return OfflineCacheService(
    tripRepository: ref.watch(tripRepositoryProvider),
    stopRepository: ref.watch(stopRepositoryProvider),
    placesService: ref.watch(placesServiceProvider),
  );
});
