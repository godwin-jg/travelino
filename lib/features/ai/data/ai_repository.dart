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
      final finalDirect = await _finalizeItinerary(directPlan, selectedPlaces);
      yield finalDirect;
      unawaited(_persistItinerary(trip, finalDirect));
      return;
    }

    Map<String, dynamic>? latestPartial;
    var lastTimelineLen = 0;

    try {
      final buffer = StringBuffer();
      final streamStopwatch = Stopwatch()..start();
      final tripCurrency = trip.currency ?? 'USD';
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
          if (timelineLen > lastTimelineLen || timelineLen == 0) {
            if (timelineLen > lastTimelineLen) {
              lastTimelineLen = timelineLen;
            }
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
        final finalPlan =
            await _finalizeItinerary(_normalizePlan(decoded), selectedPlaces);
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
      final normalizedFallback =
          await _finalizeItinerary(_normalizePlan(fallbackPlan), selectedPlaces);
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

  // ---------------------------------------------------------------------------
  // Travel-time correctness
  //
  // The AI sometimes schedules consecutive places back-to-back, ignoring the
  // drive between them. We fix this WITHOUT mechanically re-timing (which would
  // desync the model's open/closed scheduling): we render drive legs in any gap
  // the model already left (zero-risk), and when two places are genuinely packed
  // with no travel time we ask the model itself to re-time, keeping it
  // authoritative over opening hours.
  // ---------------------------------------------------------------------------

  static const _placeEventTypes = {
    'attraction',
    'viewpoint',
    'hidden_gem',
    'photo_op',
    'hotel',
  };

  Future<Map<String, dynamic>> _finalizeItinerary(
    Map<String, dynamic> plan,
    List<DiscoveredPlace> places,
  ) async {
    final filled = _fillDriveGaps(plan);
    if (!_hasTravelViolation(filled)) return filled;

    try {
      final repaired = await _gemini.repairItineraryTimings(
        filled,
        placesHoursContext: _hoursContext(places),
      );
      // Re-normalize + re-fill the repaired plan. We keep it even if a tiny
      // residual remains — it is never worse, and we never mechanically
      // re-time (that could break the model's open/closed placement).
      return _fillDriveGaps(_normalizePlan(repaired));
    } catch (e) {
      debugPrint('[AIRepo] timeline repair failed, keeping gap-filled plan: $e');
      return filled;
    }
  }

  /// Inserts a `drive` event into any gap the model already left between two
  /// consecutive place events. Never moves an existing time, so it cannot
  /// affect the model's open/closed scheduling.
  Map<String, dynamic> _fillDriveGaps(Map<String, dynamic> plan) {
    final timeline = (plan['timeline'] as List?)
        ?.whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
    if (timeline == null || timeline.length < 2) return plan;

    final out = <Map<String, dynamic>>[];
    for (var i = 0; i < timeline.length; i++) {
      final cur = timeline[i];
      out.add(cur);
      if (i + 1 >= timeline.length) break;
      final next = timeline[i + 1];
      // Only between two adjacent place events (no logistic event between them).
      if (!_placeEventTypes.contains(cur['type']) ||
          !_placeEventTypes.contains(next['type'])) {
        continue;
      }
      if ((cur['day'] as num?)?.toInt() != (next['day'] as num?)?.toInt()) {
        continue;
      }
      final endA = _parseHhmm(cur['end_time'] ?? cur['time']);
      final startB = _parseHhmm(next['time']);
      if (endA == null || startB == null) continue;
      final gap = startB - endA;
      if (gap < 5) continue; // no meaningful gap to surface as a drive

      final km = _legKm(cur, next);
      out.add({
        'day': cur['day'],
        'time': cur['end_time'] ?? cur['time'],
        'end_time': next['time'],
        'title': 'Drive to ${next['title'] ?? 'next stop'}',
        'type': 'drive',
        'duration_minutes': gap,
        if (km != null) 'distance_km': km,
        'is_hidden_gem': false,
      });
      // Avoid showing the same distance twice (drive leg + destination chip).
      if (km != null) next['distance_km'] = null;
    }
    return {...plan, 'timeline': out};
  }

  /// True when two adjacent place events are packed with far less time than the
  /// distance between them requires — the case the model must re-time.
  bool _hasTravelViolation(Map<String, dynamic> plan) {
    final timeline = (plan['timeline'] as List?)?.whereType<Map>().toList();
    if (timeline == null) return false;
    for (var i = 0; i < timeline.length - 1; i++) {
      final a = timeline[i];
      final b = timeline[i + 1];
      if (!_placeEventTypes.contains(a['type']) ||
          !_placeEventTypes.contains(b['type'])) {
        continue;
      }
      if ((a['day'] as num?)?.toInt() != (b['day'] as num?)?.toInt()) continue;
      final km = _legKm(a, b);
      if (km == null || km < 1.0) continue;
      final endA = _parseHhmm(a['end_time'] ?? a['time']);
      final startB = _parseHhmm(b['time']);
      if (endA == null || startB == null) continue;
      final gap = startB - endA;
      if (gap < _driveMinutes(km) * 0.5) return true;
    }
    return false;
  }

  double? _legKm(Map<dynamic, dynamic> a, Map<dynamic, dynamic> b) {
    final d = _asNum(b['distance_km'])?.toDouble();
    if (d != null && d > 0) return d;
    final aLat = _asNum(a['lat'])?.toDouble();
    final aLng = _asNum(a['lng'])?.toDouble();
    final bLat = _asNum(b['lat'])?.toDouble();
    final bLng = _asNum(b['lng'])?.toDouble();
    if (aLat == null || aLng == null || bLat == null || bLng == null) {
      return null;
    }
    if ((aLat == 0 && aLng == 0) || (bLat == 0 && bLng == 0)) return null;
    return _haversineKm(aLat, aLng, bLat, bLng);
  }

  int _driveMinutes(double km) {
    final speed = km < 8 ? 25.0 : 45.0; // km/h: dense city vs. open road
    return max(5, (km / speed * 60).round());
  }

  int? _parseHhmm(Object? value) {
    if (value is! String) return null;
    final parts = value.split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0].trim());
    final m = int.tryParse(parts[1].trim());
    if (h == null || m == null) return null;
    return h * 60 + m;
  }

  String _hoursContext(List<DiscoveredPlace> places) {
    final lines = <String>[];
    for (final p in places) {
      final h = p.openingHoursText;
      if (h != null && h.isNotEmpty) lines.add('${p.name}: ${h.join("; ")}');
    }
    return lines.join('\n');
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
    final tripCurrency = trip.currency ?? 'USD';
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

    final now = DateTime.now();

    final placesJson = remainingStops.map((s) {
      final map = {
        'name': s.name,
        'lat': s.lat,
        'lng': s.lng,
        'category': s.category,
        'rating': s.averageRating,
        'review_count': s.reviewCount,
      };
      if (s.openingHours != null && s.openingHours!['weekday_text'] != null) {
        map['opening_hours'] = s.openingHours!['weekday_text'];
      }
      return map;
    }).toList();

    Map<String, dynamic>? latestPartial;
    var lastTimelineLen = 0;

    try {
      final buffer = StringBuffer();
      final rawStream = _gemini.replanStream(
        existingItinerary: trip.aiItinerary ?? {},
        remainingPlaces: placesJson,
        currentLat: currentLat,
        currentLng: currentLng,
        currentTime: now,
      );

      await for (final chunk in rawStream) {
        buffer.write(chunk);
        final partial = _attemptPartialParse(buffer.toString());
        if (partial != null) {
          final len = (partial['timeline'] as List?)?.length ?? 0;
          if (len > lastTimelineLen || len == 0) {
            if (len > lastTimelineLen) lastTimelineLen = len;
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
