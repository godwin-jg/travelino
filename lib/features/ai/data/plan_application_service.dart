import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';

class PlanApplyResult {
  const PlanApplyResult({
    required this.totalPlannedStops,
    required this.addedStops,
    required this.reusedStops,
  });

  final int totalPlannedStops;
  final int addedStops;
  final int reusedStops;

  bool get alreadySaved =>
      totalPlannedStops > 0 && addedStops == 0 && reusedStops == totalPlannedStops;
}

class _PlannedStopDraft {
  const _PlannedStopDraft({
    required this.name,
    required this.lat,
    required this.lng,
    required this.category,
    required this.entryFee,
    required this.estimatedDurationMinutes,
    required this.isHiddenGem,
    required this.placeId,
    required this.photoUrls,
  });

  final String name;
  final double lat;
  final double lng;
  final String? category;
  final double entryFee;
  final int? estimatedDurationMinutes;
  final bool isHiddenGem;
  final String? placeId;
  final List<String> photoUrls;
}

class PlanApplicationService {
  PlanApplicationService(this._stopRepo, this._tripRepo);

  final StopRepository _stopRepo;
  final TripDetailRepository _tripRepo;

  Future<PlanApplyResult> applyItinerary({
    required Trip trip,
    required Map<String, dynamic> itinerary,
    Map<String, String> placeIdLookup = const {},
    Map<String, String> photoUrlLookup = const {},
  }) async {
    final plannedStops = _extractPlannedStops(
      itinerary,
      placeIdLookup: placeIdLookup,
      photoUrlLookup: photoUrlLookup,
    );
    if (plannedStops.isEmpty) {
      return const PlanApplyResult(
        totalPlannedStops: 0,
        addedStops: 0,
        reusedStops: 0,
      );
    }

    final existingStops = await _stopRepo.getStopsForTrip(trip.id);
    final usedStopIds = <String>{};
    final matchedStops = <Stop>[];
    final newDrafts = <_PlannedStopDraft>[];

    for (final planned in plannedStops) {
      final match = _findMatchingStop(planned, existingStops, usedStopIds);
      if (match != null) {
        usedStopIds.add(match.id);
        matchedStops.add(match);
      } else {
        newDrafts.add(planned);
      }
    }

    final idsToSelect = matchedStops
        .where((stop) => !stop.isSelected)
        .map((stop) => stop.id)
        .toList();
    if (idsToSelect.isNotEmpty) {
      await _stopRepo.bulkSetSelection(idsToSelect, isSelected: true);
    }

    if (newDrafts.isNotEmpty) {
      final now = DateTime.now();
      final baseIndex = existingStops.length;
      final newStops = newDrafts.asMap().entries.map((entry) {
        final draft = entry.value;
        return Stop(
          id: '',
          tripId: trip.id,
          placeId: draft.placeId,
          name: draft.name,
          lat: draft.lat,
          lng: draft.lng,
          category: draft.category,
          entryFee: draft.entryFee,
          estimatedDurationMinutes: draft.estimatedDurationMinutes,
          vibeTags: const [],
          isHiddenGem: draft.isHiddenGem,
          isSelected: true,
          orderIndex: baseIndex + entry.key,
          photoUrls: draft.photoUrls,
          createdAt: now,
          updatedAt: now,
        );
      }).toList();
      await _stopRepo.addStops(newStops);
    }

    await optimizeSelectedStopOrder(trip);
    if (trip.status == 'draft') {
      await _tripRepo.updateTripStatus(trip.id, 'planned');
    }

    return PlanApplyResult(
      totalPlannedStops: plannedStops.length,
      addedStops: newDrafts.length,
      reusedStops: matchedStops.length,
    );
  }

  bool isItineraryApplied({
    required Map<String, dynamic>? itinerary,
    required List<Stop> stops,
  }) {
    if (itinerary == null) return false;

    final plannedStops = _extractPlannedStops(itinerary);
    if (plannedStops.isEmpty) return false;

    final selectedStops = stops.where((stop) => stop.isSelected).toList();
    final usedStopIds = <String>{};
    for (final planned in plannedStops) {
      final match = _findMatchingStop(planned, selectedStops, usedStopIds);
      if (match == null) return false;
      usedStopIds.add(match.id);
    }
    return true;
  }

  Future<void> optimizeSelectedStopOrder(Trip trip) async {
    final allStops = await _stopRepo.getStopsForTrip(trip.id);
    if (allStops.length < 2) return;

    final sortedAll = [...allStops]
      ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
    final selectedStops = sortedAll.where((stop) => stop.isSelected).toList();
    if (selectedStops.length < 2) return;

    final optimized = _optimizeStopOrderForTrip(
      selectedStops,
      startLat: trip.startLat,
      startLng: trip.startLng,
      endLat: trip.endLat,
      endLng: trip.endLng,
    );
    if (_sameStopOrder(selectedStops, optimized)) return;

    final reorderedAll = <Stop>[];
    var selectedCursor = 0;
    for (final stop in sortedAll) {
      if (!stop.isSelected) {
        reorderedAll.add(stop);
        continue;
      }
      reorderedAll.add(optimized[selectedCursor]);
      selectedCursor++;
    }

    await _stopRepo.reorderStops(trip.id, reorderedAll);
  }

  List<_PlannedStopDraft> _extractPlannedStops(
    Map<String, dynamic> itinerary, {
    Map<String, String> placeIdLookup = const {},
    Map<String, String> photoUrlLookup = const {},
  }) {
    final drafts = <_PlannedStopDraft>[];
    final seen = <String>{};

    final timeline = itinerary['timeline'] as List<dynamic>? ?? [];
    if (timeline.isNotEmpty) {
      const stoppableTypes = {
        'attraction',
        'viewpoint',
        'hidden_gem',
        'photo_op',
        'hotel',
      };

      for (final raw in timeline.cast<Map<String, dynamic>>()) {
        if (!stoppableTypes.contains(raw['type'])) continue;
        final lat = (raw['lat'] as num?)?.toDouble() ?? 0;
        final lng = (raw['lng'] as num?)?.toDouble() ?? 0;
        if (lat == 0 && lng == 0) continue;

        final name = (raw['title'] as String? ?? '').trim();
        if (name.isEmpty) continue;

        final key = '${_normalizeName(name)}:${lat.toStringAsFixed(3)}:${lng.toStringAsFixed(3)}';
        if (!seen.add(key)) continue;

        final lookupKey = _normalizeName(name);
        final photoUrl = photoUrlLookup[lookupKey];
        drafts.add(
          _PlannedStopDraft(
            name: name,
            lat: lat,
            lng: lng,
            category: AppConstants.mapCategoryForDb(raw['type'] as String?),
            entryFee: (raw['cost_estimate'] as num?)?.toDouble() ?? 0,
            estimatedDurationMinutes:
                (raw['duration_minutes'] as num?)?.toInt(),
            isHiddenGem: raw['is_hidden_gem'] as bool? ?? false,
            placeId: placeIdLookup[lookupKey],
            photoUrls: photoUrl == null ? const [] : [photoUrl],
          ),
        );
      }

      return drafts;
    }

    final legacyStops = itinerary['stops'] as List<dynamic>? ?? [];
    for (final raw in legacyStops.cast<Map<String, dynamic>>()) {
      final lat = (raw['lat'] as num?)?.toDouble() ?? 0;
      final lng = (raw['lng'] as num?)?.toDouble() ?? 0;
      if (lat == 0 && lng == 0) continue;

      final name = (raw['name'] as String? ?? '').trim();
      if (name.isEmpty) continue;

      final key = '${_normalizeName(name)}:${lat.toStringAsFixed(3)}:${lng.toStringAsFixed(3)}';
      if (!seen.add(key)) continue;

      drafts.add(
        _PlannedStopDraft(
          name: name,
          lat: lat,
          lng: lng,
          category: AppConstants.mapCategoryForDb(raw['category'] as String?),
          entryFee: (raw['entry_fee'] as num?)?.toDouble() ?? 0,
          estimatedDurationMinutes: (raw['duration_minutes'] as num?)?.toInt(),
          isHiddenGem: raw['is_hidden_gem'] as bool? ?? false,
          placeId: raw['place_id'] as String?,
          photoUrls: const [],
        ),
      );
    }

    return drafts;
  }

  Stop? _findMatchingStop(
    _PlannedStopDraft planned,
    List<Stop> candidates,
    Set<String> usedStopIds,
  ) {
    for (final stop in candidates) {
      if (usedStopIds.contains(stop.id)) continue;
      if (_matchesPlannedStop(stop, planned)) return stop;
    }
    return null;
  }

  bool _matchesPlannedStop(Stop stop, _PlannedStopDraft planned) {
    if (planned.placeId != null &&
        stop.placeId != null &&
        planned.placeId == stop.placeId) {
      return true;
    }

    final sameName = _normalizeName(stop.name) == _normalizeName(planned.name);
    final distanceKm = _haversineKm(stop.lat, stop.lng, planned.lat, planned.lng);
    if (sameName && distanceKm <= 0.35) {
      return true;
    }

    return distanceKm <= 0.12 && stop.category == planned.category;
  }

  List<Stop> _optimizeStopOrderForTrip(
    List<Stop> stops, {
    required double startLat,
    required double startLng,
    required double endLat,
    required double endLng,
  }) {
    if (stops.length < 2) return stops;
    if (stops.length == 2) {
      final forward = _openPathDistanceKm(
        stops,
        startLat: startLat,
        startLng: startLng,
        endLat: endLat,
        endLng: endLng,
      );
      final reversed = stops.reversed.toList();
      final reverseDistance = _openPathDistanceKm(
        reversed,
        startLat: startLat,
        startLng: startLng,
        endLat: endLat,
        endLng: endLng,
      );
      return reverseDistance + 0.001 < forward ? reversed : stops;
    }

    final remaining = [...stops];
    final seedOrder = <Stop>[];
    var currentLat = startLat;
    var currentLng = startLng;

    while (remaining.isNotEmpty) {
      var bestIdx = 0;
      var bestScore = double.infinity;
      for (var i = 0; i < remaining.length; i++) {
        final candidate = remaining[i];
        final stepDistance = _haversineKm(
          currentLat,
          currentLng,
          candidate.lat,
          candidate.lng,
        );
        final toDestination = _haversineKm(
          candidate.lat,
          candidate.lng,
          endLat,
          endLng,
        );
        final score = stepDistance + (toDestination * 0.15);
        if (score < bestScore) {
          bestScore = score;
          bestIdx = i;
        }
      }
      final next = remaining.removeAt(bestIdx);
      seedOrder.add(next);
      currentLat = next.lat;
      currentLng = next.lng;
    }

    var best = seedOrder;
    var bestDistance = _openPathDistanceKm(
      best,
      startLat: startLat,
      startLng: startLng,
      endLat: endLat,
      endLng: endLng,
    );

    var improved = true;
    while (improved) {
      improved = false;
      for (var i = 0; i < best.length - 1; i++) {
        for (var k = i + 1; k < best.length; k++) {
          final candidate = [
            ...best.sublist(0, i),
            ...best.sublist(i, k + 1).reversed,
            ...best.sublist(k + 1),
          ];
          final candidateDistance = _openPathDistanceKm(
            candidate,
            startLat: startLat,
            startLng: startLng,
            endLat: endLat,
            endLng: endLng,
          );
          if (candidateDistance + 0.001 < bestDistance) {
            best = candidate;
            bestDistance = candidateDistance;
            improved = true;
          }
        }
      }
    }

    return best;
  }

  double _openPathDistanceKm(
    List<Stop> route, {
    required double startLat,
    required double startLng,
    required double endLat,
    required double endLng,
  }) {
    if (route.isEmpty) return 0;

    var total = _haversineKm(
      startLat,
      startLng,
      route.first.lat,
      route.first.lng,
    );
    for (var i = 0; i < route.length - 1; i++) {
      total += _haversineKm(
        route[i].lat,
        route[i].lng,
        route[i + 1].lat,
        route[i + 1].lng,
      );
    }
    total += _haversineKm(
      route.last.lat,
      route.last.lng,
      endLat,
      endLng,
    );
    return total;
  }

  double _haversineKm(double lat1, double lng1, double lat2, double lng2) {
    const radiusKm = 6371.0;
    final dLat = (lat2 - lat1) * pi / 180;
    final dLng = (lng2 - lng1) * pi / 180;
    final sinLat = sin(dLat / 2);
    final sinLng = sin(dLng / 2);
    final a = sinLat * sinLat +
        cos(lat1 * pi / 180) * cos(lat2 * pi / 180) * sinLng * sinLng;
    return radiusKm * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  String _normalizeName(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  bool _sameStopOrder(List<Stop> a, List<Stop> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }
}

final planApplicationServiceProvider = Provider<PlanApplicationService>((ref) {
  return PlanApplicationService(
    ref.watch(stopRepositoryProvider),
    ref.watch(tripDetailRepositoryProvider),
  );
});
