import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

class AIRepository {
  AIRepository(this._gemini, this._client);

  final GeminiService _gemini;
  final SupabaseClient _client;
  static const _maxPlacesForStreaming = 30;

  DateTime _effectiveDepartureTime(Trip trip) {
    if (trip.startedAt != null) return trip.startedAt!;
    final now = DateTime.now();
    var fallback = DateTime(now.year, now.month, now.day, 7, 0);
    if (!fallback.isAfter(now)) {
      fallback = fallback.add(const Duration(days: 1));
    }
    return fallback;
  }

  Map<String, dynamic>? _buildVehicleMap(Vehicle? vehicle) {
    if (vehicle == null) return null;
    return {
      'name': vehicle.name,
      'type': vehicle.type,
      'mileage_km_per_liter': vehicle.mileageKmPerLiter,
      'fuel_tank_capacity_liters': vehicle.fuelTankCapacityLiters,
    };
  }

  /// Streaming plan generation with incremental fragment parsing.
  /// For very large place counts, skips streaming and directly uses non-streaming JSON generation.
  Stream<Map<String, dynamic>> generatePlanStream({
    required Trip trip,
    required List<Stop> stops,
    Vehicle? vehicle,
    required RouteOption route,
    required List<DiscoveredPlace> selectedPlaces,
    List<String> vibeTags = const [],
  }) async* {
    final totalStopwatch = Stopwatch()..start();
    final vehicleMap = _buildVehicleMap(vehicle);
    final placesJson = selectedPlaces.map((p) => p.toPromptJson()).toList();
    final routeJson = route.toPromptJson();
    final vTags = vibeTags.isNotEmpty ? vibeTags : trip.vibeTags;
    final start =
        '${trip.startLocationName} (${trip.startLat}, ${trip.startLng})';
    final end = '${trip.endLocationName} (${trip.endLat}, ${trip.endLng})';
    debugPrint(
      '[Perf][AIRepo] generatePlanStream:start trip=${trip.id} places=${selectedPlaces.length}',
    );

    if (selectedPlaces.length > _maxPlacesForStreaming) {
      debugPrint(
        '[Perf][AIRepo] generatePlanStream:skipStreaming trip=${trip.id} places=${selectedPlaces.length} threshold=$_maxPlacesForStreaming',
      );
      final directStopwatch = Stopwatch()..start();
      final directPlan = await _generatePlanDirect(
        start: start,
        end: end,
        placesJson: placesJson,
        routeJson: routeJson,
        trip: trip,
        vehicleMap: vehicleMap,
        vibeTags: vTags,
      );
      directStopwatch.stop();
      final timelineLen = (directPlan['timeline'] as List?)?.length ?? 0;
      debugPrint(
        '[Perf][AIRepo] generatePlanStream:directDone trip=${trip.id} elapsedMs=${directStopwatch.elapsedMilliseconds} timelineEvents=$timelineLen',
      );
      totalStopwatch.stop();
      debugPrint(
        '[Perf][AIRepo] generatePlanStream:emit trip=${trip.id} totalMs=${totalStopwatch.elapsedMilliseconds}',
      );
      yield directPlan;
      unawaited(_persistItinerary(trip, directPlan));
      return;
    }

    Map<String, dynamic>? latestPartial;
    var lastTimelineLen = 0;

    try {
      final buffer = StringBuffer();
      final streamStopwatch = Stopwatch()..start();
      final tripCurrency = trip.currency ?? 'INR';
      final rawStream = _gemini.generatePlanStream(
        startLocation: start,
        endLocation: end,
        selectedPlaces: placesJson,
        route: routeJson,
        durationDays: trip.durationDays,
        budgetAmount: trip.budget,
        vehicle: vehicleMap,
        vibeTags: vTags,
        stayPreference: trip.stayPreference,
        travelDate: _effectiveDepartureTime(trip),
        currencyCode: tripCurrency,
        currencySymbol: currencySymbol(tripCurrency),
      );

      await for (final chunk in rawStream) {
        buffer.write(chunk);

        final partial = _attemptPartialParse(buffer.toString());
        if (partial != null) {
          final timelineLen = (partial['timeline'] as List?)?.length ?? 0;
          if (timelineLen > lastTimelineLen) {
            lastTimelineLen = timelineLen;
            latestPartial = partial;
            yield partial;
          }
        }
      }
      streamStopwatch.stop();

      final raw = buffer.toString().trim();
      final cleaned = _extractJson(raw);
      try {
        final parseStopwatch = Stopwatch()..start();
        final decoded = jsonDecode(cleaned) as Map<String, dynamic>;
        final finalPlan = _normalizePlan(decoded);
        parseStopwatch.stop();
        final timelineLen = (finalPlan['timeline'] as List?)?.length ?? 0;
        debugPrint(
          '[Perf][AIRepo] generatePlanStream:streamDone trip=${trip.id} streamMs=${streamStopwatch.elapsedMilliseconds} parseMs=${parseStopwatch.elapsedMilliseconds} responseChars=${raw.length} timelineEvents=$timelineLen partialEvents=$lastTimelineLen',
        );
        yield finalPlan;
        latestPartial = finalPlan;
      } on FormatException catch (e) {
        debugPrint(
          '[Perf][AIRepo] generatePlanStream:streamMalformed trip=${trip.id} error=$e partialEvents=$lastTimelineLen',
        );
      }
    } catch (e) {
      debugPrint(
        '[Perf][AIRepo] generatePlanStream:streamFailed trip=${trip.id} error=$e',
      );
    }

    if (latestPartial == null) {
      final fallbackStopwatch = Stopwatch()..start();
      final fallbackPlan = await _generatePlanDirect(
        start: start,
        end: end,
        placesJson: placesJson,
        routeJson: routeJson,
        trip: trip,
        vehicleMap: vehicleMap,
        vibeTags: vTags,
      );
      fallbackStopwatch.stop();
      final normalizedFallback = _normalizePlan(fallbackPlan);
      final timelineLen =
          (normalizedFallback['timeline'] as List?)?.length ?? 0;
      debugPrint(
        '[Perf][AIRepo] generatePlanStream:fallbackDone trip=${trip.id} elapsedMs=${fallbackStopwatch.elapsedMilliseconds} timelineEvents=$timelineLen',
      );
      latestPartial = normalizedFallback;
      yield normalizedFallback;
    }

    totalStopwatch.stop();
    debugPrint(
      '[Perf][AIRepo] generatePlanStream:emit trip=${trip.id} totalMs=${totalStopwatch.elapsedMilliseconds}',
    );
    unawaited(_persistItinerary(trip, latestPartial));
  }

  Future<void> _persistItinerary(
    Trip trip,
    Map<String, dynamic> plan,
  ) async {
    final stopwatch = Stopwatch()..start();
    try {
      final updates = <String, dynamic>{
        'ai_itinerary': plan,
        'updated_at': DateTime.now().toIso8601String(),
      };
      if (trip.status == 'draft') {
        updates['status'] = 'planned';
      }
      await _client
          .from('trips')
          .update(updates)
          .eq('id', trip.id);
      stopwatch.stop();
      debugPrint(
        '[Perf][AIRepo] persistItinerary:done trip=${trip.id} elapsedMs=${stopwatch.elapsedMilliseconds}',
      );
    } catch (e) {
      stopwatch.stop();
      debugPrint(
        '[Perf][AIRepo] persistItinerary:failed trip=${trip.id} elapsedMs=${stopwatch.elapsedMilliseconds} error=$e',
      );
    }
  }


  Map<String, dynamic>? _attemptPartialParse(String raw) {
    final cleaned = _extractJson(raw);
    final timeline = _extractTimelineEvents(cleaned);
    if (timeline.isEmpty) return null;

    return _normalizePlan({
      'route_label': _extractStringField(cleaned, 'route_label') ?? 'Draft',
      'route_summary': _extractStringField(cleaned, 'route_summary') ?? '',
      'total_distance_km': _extractNumField(cleaned, 'total_distance_km') ?? 0,
      'total_driving_hours':
          _extractNumField(cleaned, 'total_driving_hours') ?? 0,
      'total_trip_hours': _extractNumField(cleaned, 'total_trip_hours') ?? 0,
      'fuel_cost_estimate': _extractNullableNumField(
        cleaned,
        'fuel_cost_estimate',
      ),
      'total_cost_estimate':
          _extractNumField(cleaned, 'total_cost_estimate') ?? 0,
      'recommended_days': _extractNumField(cleaned, 'recommended_days') ?? 1,
      'timeline': timeline,
      'budget_breakdown': const {
        'fuel': null,
        'food': 0,
        'entry_fees': 0,
        'tolls': 0,
        'total': 0,
      },
      'warnings': const <String>[],
      'pro_tips': const <String>[],
    });
  }

  List<Map<String, dynamic>> _extractTimelineEvents(String raw) {
    final timelineKeyIdx = raw.indexOf('"timeline"');
    if (timelineKeyIdx == -1) return const [];

    final listStart = raw.indexOf('[', timelineKeyIdx);
    if (listStart == -1) return const [];

    final events = <Map<String, dynamic>>[];
    var depth = 0;
    var objectStart = -1;
    var inString = false;
    var escaping = false;

    for (var i = listStart + 1; i < raw.length; i++) {
      final ch = raw[i];

      if (escaping) {
        escaping = false;
        continue;
      }
      if (ch == '\\' && inString) {
        escaping = true;
        continue;
      }
      if (ch == '"') {
        inString = !inString;
        continue;
      }
      if (inString) continue;

      if (ch == '{') {
        if (depth == 0) objectStart = i;
        depth++;
      } else if (ch == '}') {
        if (depth == 0) continue;
        depth--;
        if (depth == 0 && objectStart != -1) {
          final objectJson = raw.substring(objectStart, i + 1);
          try {
            final decoded = jsonDecode(objectJson);
            if (decoded is Map) {
              events.add(decoded.map((k, v) => MapEntry(k.toString(), v)));
            }
          } catch (_) {
            // Keep buffering; this object may still be incomplete.
          }
          objectStart = -1;
        }
      } else if (ch == ']' && depth == 0) {
        break;
      }
    }

    return events;
  }

  Map<String, dynamic> _normalizePlan(Map<String, dynamic> raw) {
    final rawTimeline = raw['timeline'] as List<dynamic>? ?? const [];
    final timeline = rawTimeline
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();

    final rawBudget = raw['budget_breakdown'];
    final budget = rawBudget is Map
        ? rawBudget.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};

    final fuelCostEst = _asNum(raw['fuel_cost_estimate']);
    var fuel = _asNum(budget['fuel']) ?? fuelCostEst;
    var food = _asNum(budget['food']) ?? 0;
    var entryFees = _asNum(budget['entry_fees']) ?? 0;
    var tolls = _asNum(budget['tolls']) ?? 0;
    var total = _asNum(budget['total']) ?? 0;

    // Fallback if the AI returned empty or we are streaming partial JSON
    if (food == 0 && entryFees == 0 && total <= (fuel ?? 0)) {
      num calcFood = 0;
      num calcEntryFees = 0;
      for (final event in timeline) {
        final cost = _asNum(event['cost_estimate']) ?? 0;
        if (cost > 0) {
          final type = event['type']?.toString();
          if (type == 'breakfast' || type == 'lunch' || type == 'dinner') {
            calcFood += cost;
          } else if (type == 'attraction' || type == 'viewpoint' || type == 'hidden_gem') {
            calcEntryFees += cost;
          }
        }
      }
      food = calcFood;
      entryFees = calcEntryFees;
      total = (fuel ?? 0) + food + entryFees + tolls;
    }

    return {
      'route_label': raw['route_label']?.toString() ?? '',
      'route_summary': raw['route_summary']?.toString() ?? '',
      'total_distance_km': _asNum(raw['total_distance_km']) ?? 0,
      'total_driving_hours': _asNum(raw['total_driving_hours']) ?? 0,
      'total_trip_hours': _asNum(raw['total_trip_hours']) ?? 0,
      'fuel_cost_estimate': fuelCostEst,
      'total_cost_estimate': _asNum(raw['total_cost_estimate']) ?? total,
      'recommended_days': _asNum(raw['recommended_days']) ?? 1,
      'timeline': timeline,
      'budget_breakdown': {
        'fuel': fuel,
        'food': food,
        'entry_fees': entryFees,
        'tolls': tolls,
        'total': total,
      },
      'pros_cons': raw['pros_cons'] is Map<String, dynamic>
          ? raw['pros_cons']
          : raw['pros_cons'] is Map
              ? (raw['pros_cons'] as Map).map((k, v) => MapEntry(k.toString(), v))
              : null,
      'warnings':
          (raw['warnings'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const <String>[],
      'pro_tips':
          (raw['pro_tips'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const <String>[],
    };
  }

  num? _asNum(Object? value) {
    if (value == null) return null;
    if (value is num) return value;
    if (value is String) return num.tryParse(value);
    return null;
  }

  String? _extractStringField(String text, String field) {
    final match = RegExp('"$field"\\s*:\\s*"([^"]*)').firstMatch(text);
    return match?.group(1);
  }

  num? _extractNumField(String text, String field) {
    final match = RegExp(
      '"$field"\\s*:\\s*(-?\\d+(?:\\.\\d+)?)',
    ).firstMatch(text);
    if (match == null) return null;
    return num.tryParse(match.group(1)!);
  }

  num? _extractNullableNumField(String text, String field) {
    if (RegExp('"$field"\\s*:\\s*null').hasMatch(text)) return null;
    return _extractNumField(text, field);
  }

  Future<Map<String, dynamic>> _generatePlanDirect({
    required String start,
    required String end,
    required List<Map<String, dynamic>> placesJson,
    required Map<String, dynamic> routeJson,
    required Trip trip,
    required Map<String, dynamic>? vehicleMap,
    required List<String> vibeTags,
  }) {
    final tripCurrency = trip.currency ?? 'INR';
    return _gemini.generatePlan(
      startLocation: start,
      endLocation: end,
      selectedPlaces: placesJson,
      route: routeJson,
      durationDays: trip.durationDays,
      budgetAmount: trip.budget,
      vehicle: vehicleMap,
      vibeTags: vibeTags,
      stayPreference: trip.stayPreference,
      travelDate: _effectiveDepartureTime(trip),
      currencyCode: tripCurrency,
      currencySymbol: currencySymbol(tripCurrency),
    );
  }

  String _extractJson(String text) {
    if (text.startsWith('{') || text.startsWith('[')) return text;
    final fenceMatch = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(text);
    if (fenceMatch != null) return fenceMatch.group(1)!.trim();
    return text;
  }

  /// Regenerates the AI itinerary starting from the user's current GPS
  /// position, visiting only [remainingStops] on the way to the trip's
  /// original end point.
  ///
  /// Yields partial plans as Gemini streams them, then persists the final
  /// plan to `trips.ai_itinerary` automatically — callers only need to
  /// invalidate [tripDetailProvider] after the stream completes.
  Stream<Map<String, dynamic>> replanFromPositionStream({
    required Trip trip,
    required List<Stop> remainingStops,
    required double currentLat,
    required double currentLng,
    Vehicle? vehicle,
  }) async* {
    if (remainingStops.isEmpty) return;

    final vehicleMap = _buildVehicleMap(vehicle);
    final now = DateTime.now();

    final start = 'Current location ($currentLat, $currentLng)';
    final end = '${trip.endLocationName} (${trip.endLat}, ${trip.endLng})';

    // Straight-line estimate: haversine to trip end, assume ~55 km/h avg.
    final distKm = _haversineKm(
        currentLat, currentLng, trip.endLat, trip.endLng);
    final durationMin = (distKm / 55 * 60).round();

    final routeJson = {
      'route_index': 0,
      'summary': 'Replan from current position',
      'distance': '${distKm.round()} km',
      'distance_km': distKm,
      'duration': '${(durationMin / 60).toStringAsFixed(1)}h',
      'duration_minutes': durationMin,
    };

    final placesJson = remainingStops
        .map((s) => {
              'name': s.name,
              'lat': s.lat,
              'lng': s.lng,
              'category': s.category,
              'rating': s.averageRating,
              'review_count': s.reviewCount,
            })
        .toList();

    Map<String, dynamic>? latestPartial;
    var lastTimelineLen = 0;

    try {
      final buffer = StringBuffer();
      final rawStream = _gemini.generatePlanStream(
        startLocation: start,
        endLocation: end,
        selectedPlaces: placesJson,
        route: routeJson,
        durationDays: trip.durationDays,
        budgetAmount: trip.budget,
        vehicle: vehicleMap,
        vibeTags: trip.vibeTags,
        stayPreference: trip.stayPreference,
        travelDate: now,
      );

      await for (final chunk in rawStream) {
        buffer.write(chunk);
        final partial = _attemptPartialParse(buffer.toString());
        if (partial != null) {
          final len = (partial['timeline'] as List?)?.length ?? 0;
          if (len > lastTimelineLen) {
            lastTimelineLen = len;
            latestPartial = partial;
            yield partial;
          }
        }
      }

      final raw = buffer.toString().trim();
      final cleaned = _extractJson(raw);
      try {
        final decoded = jsonDecode(cleaned) as Map<String, dynamic>;
        final finalPlan = _normalizePlan(decoded);
        yield finalPlan;
        latestPartial = finalPlan;
      } on FormatException catch (e) {
        debugPrint('[AIRepo] replanFromPosition: parse failed: $e');
      }
    } catch (e) {
      debugPrint('[AIRepo] replanFromPosition: stream failed: $e');
      rethrow;
    }

    if (latestPartial != null) {
      unawaited(_persistItinerary(trip, latestPartial));
    }
  }

  /// Haversine great-circle distance in km.
  static double _haversineKm(
      double lat1, double lng1, double lat2, double lng2) {
    const r = 6371.0;
    final dLat = (lat2 - lat1) * pi / 180;
    final dLng = (lng2 - lng1) * pi / 180;
    final sinLat = sin(dLat / 2);
    final sinLng = sin(dLng / 2);
    final a = sinLat * sinLat +
        cos(lat1 * pi / 180) * cos(lat2 * pi / 180) * sinLng * sinLng;
    return r * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  /// Non-streaming fallback (kept for direct usage if needed).
  Future<Map<String, dynamic>> generatePlan({
    required Trip trip,
    required List<Stop> stops,
    Vehicle? vehicle,
    required RouteOption route,
    required List<DiscoveredPlace> selectedPlaces,
    List<String> vibeTags = const [],
  }) async {
    final vehicleMap = _buildVehicleMap(vehicle);

    final plan = await _gemini.generatePlan(
      startLocation:
          '${trip.startLocationName} (${trip.startLat}, ${trip.startLng})',
      endLocation: '${trip.endLocationName} (${trip.endLat}, ${trip.endLng})',
      selectedPlaces: selectedPlaces.map((p) => p.toPromptJson()).toList(),
      route: route.toPromptJson(),
      durationDays: trip.durationDays,
      budgetAmount: trip.budget,
      vehicle: vehicleMap,
      vibeTags: vibeTags.isNotEmpty ? vibeTags : trip.vibeTags,
      stayPreference: trip.stayPreference,
      travelDate: _effectiveDepartureTime(trip),
    );

    final updates = <String, dynamic>{
      'ai_itinerary': plan,
      'updated_at': DateTime.now().toIso8601String(),
    };
    if (trip.status == 'draft') {
      updates['status'] = 'planned';
    }
    await _client.from('trips').update(updates).eq('id', trip.id);

    return plan;
  }

  Future<List<Map<String, dynamic>>> matchVibeForPlaces(
    String vibeQuery,
    List<Map<String, dynamic>> places,
  ) async {
    return _gemini.matchVibe(vibeQuery: vibeQuery, places: places);
  }

  Future<String> askAboutLandmark(String question, Stop stop) async {
    final context = {
      'name': stop.name,
      'lat': stop.lat,
      'lng': stop.lng,
      'category': stop.category,
      'vibe_tags': stop.vibeTags,
      'entry_fee': stop.entryFee,
      'average_rating': stop.averageRating,
      'review_count': stop.reviewCount,
      'opening_hours': stop.openingHours,
    };

    return _gemini.answerLandmarkQuestion(
      question: question,
      placeContext: context,
    );
  }
}

final aiRepositoryProvider = Provider<AIRepository>((ref) {
  return AIRepository(
    ref.watch(geminiServiceProvider),
    ref.watch(supabaseClientProvider),
  );
});
