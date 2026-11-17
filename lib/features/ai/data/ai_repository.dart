import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

class AIRepository {
  AIRepository(this._gemini, this._client);

  final GeminiService _gemini;
  final SupabaseClient _client;
  static const _maxPlacesForStreaming = 30;

  /// Wall-clock limit for one plan generation, across the stream, its
  /// retries and the non-streaming fallback. Past it the user gets
  /// [kPlanDeadlineMessage] instead of a spinner that can run ~10 minutes.
  /// Through the API proxy it is at most AI_PROXY_MAX_STREAM_SECONDS
  /// (default 140 s), so a plan stream ends before the Edge Function's
  /// wall clock (150 s on the Free plan; 380 suits a paid plan's 400 s).
  Duration get _planDeadline =>
      _gemini.planDeadline(const Duration(minutes: 5));

  /// Prefix route discovery gives the user's own stops that have no Google
  /// place_id (see `existingStopPlaceIdPrefix`).
  static const _existingStopPrefix = 'existing_';

  DateTime _effectiveDepartureTime(Trip trip) {
    // started_at is a TIMESTAMPTZ (parsed as UTC); the prompt needs the
    // traveller's local clock time.
    if (trip.startedAt != null) return trip.startedAt!.toLocal();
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
  ///
  /// Intermediate values are partial plans for live UI updates only. The LAST
  /// value is always a complete, validated plan; it is persisted to
  /// `trips.ai_itinerary` before the stream completes, and a save failure is
  /// delivered as a stream error. If no complete plan can be produced the
  /// stream errors and nothing is saved. All attempts together are bounded
  /// by [_planDeadline].
  Stream<Map<String, dynamic>> generatePlanStream({
    required Trip trip,
    required List<Stop> stops,
    Vehicle? vehicle,
    required RouteOption route,
    required List<DiscoveredPlace> selectedPlaces,
    List<String> vibeTags = const [],
  }) async* {
    final totalStopwatch = Stopwatch()..start();
    final deadline = DateTime.now().add(_planDeadline);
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
        deadline: deadline,
      );
      directStopwatch.stop();
      final finalDirect = _withKnownPlaces(
        await _completePlan(
          directPlan,
          selectedPlaces: selectedPlaces,
          deadline: deadline,
        ),
        selectedPlaces,
      );
      final timelineLen = (finalDirect['timeline'] as List?)?.length ?? 0;
      debugPrint(
        '[Perf][AIRepo] generatePlanStream:directDone trip=${trip.id} elapsedMs=${directStopwatch.elapsedMilliseconds} timelineEvents=$timelineLen',
      );
      totalStopwatch.stop();
      debugPrint(
        '[Perf][AIRepo] generatePlanStream:emit trip=${trip.id} totalMs=${totalStopwatch.elapsedMilliseconds}',
      );
      // Yield first: a cancelled subscription stops at this yield, so a
      // generation the user abandoned is never saved.
      yield finalDirect;
      await _persistItinerary(trip, finalDirect);
      return;
    }

    Map<String, dynamic>? finalPlan;
    var lastTimelineLen = 0;
    var streamTruncated = false;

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
        deadline: deadline,
      );

      // Partials only drive the live UI — they are never saved or treated
      // as the final plan.
      await for (final chunk in rawStream) {
        buffer.write(chunk);

        final partial = _attemptPartialParse(buffer.toString());
        final timelineLen = (partial['timeline'] as List?)?.length ?? 0;
        if (timelineLen > lastTimelineLen || timelineLen == 0) {
          if (timelineLen > lastTimelineLen) {
            lastTimelineLen = timelineLen;
          }
          yield partial;
        }
      }
      streamStopwatch.stop();

      // The service throws if the model stopped early (MAX_TOKENS), so a
      // stream that ends here finished naturally; still decode strictly.
      final raw = buffer.toString().trim();
      final decoded = _decodePlan(raw);
      final normalized = decoded == null ? null : _normalizePlan(decoded);
      if (normalized != null &&
          _isUsablePlan(normalized, selectedPlaces: selectedPlaces)) {
        final parseStopwatch = Stopwatch()..start();
        finalPlan = await _finalizeItinerary(normalized, deadline: deadline);
        parseStopwatch.stop();
        final timelineLen = (finalPlan['timeline'] as List?)?.length ?? 0;
        debugPrint(
          '[Perf][AIRepo] generatePlanStream:streamDone trip=${trip.id} streamMs=${streamStopwatch.elapsedMilliseconds} parseMs=${parseStopwatch.elapsedMilliseconds} responseChars=${raw.length} timelineEvents=$timelineLen partialEvents=$lastTimelineLen',
        );
      } else {
        debugPrint(
          '[Perf][AIRepo] generatePlanStream:streamIncomplete trip=${trip.id} responseChars=${raw.length} partialEvents=$lastTimelineLen',
        );
      }
    } on GeminiException catch (e) {
      // A timed-out request is still being generated (and billed) server-side
      // and the service already retried it once — don't stack another. This
      // also covers the overall deadline. A proxy refusal (daily quota,
      // signed out) would refuse the fallback too.
      if (e.isTimeout || e.isProxyRefusal) rethrow;
      streamTruncated = e.isTruncated;
      debugPrint(
        '[Perf][AIRepo] generatePlanStream:streamFailed trip=${trip.id} error=$e',
      );
    } catch (e) {
      debugPrint(
        '[Perf][AIRepo] generatePlanStream:streamFailed trip=${trip.id} error=$e',
      );
    }

    if (finalPlan == null) {
      // Fresh non-streaming request: nothing from the failed stream is reused.
      final fallbackStopwatch = Stopwatch()..start();
      final fallbackPlan = await _generatePlanDirect(
        start: start,
        end: end,
        placesJson: placesJson,
        routeJson: routeJson,
        trip: trip,
        vehicleMap: vehicleMap,
        vibeTags: vTags,
        maxRetries: 1,
        expandOutputBudget: streamTruncated,
        deadline: deadline,
      );
      fallbackStopwatch.stop();
      finalPlan = await _completePlan(
        fallbackPlan,
        selectedPlaces: selectedPlaces,
        deadline: deadline,
      );
      final timelineLen = (finalPlan['timeline'] as List?)?.length ?? 0;
      debugPrint(
        '[Perf][AIRepo] generatePlanStream:fallbackDone trip=${trip.id} elapsedMs=${fallbackStopwatch.elapsedMilliseconds} timelineEvents=$timelineLen',
      );
    }

    totalStopwatch.stop();
    debugPrint(
      '[Perf][AIRepo] generatePlanStream:emit trip=${trip.id} totalMs=${totalStopwatch.elapsedMilliseconds}',
    );
    final completePlan = _withKnownPlaces(finalPlan, selectedPlaces);
    // Yield first: a cancelled subscription stops at this yield, so a
    // generation the user abandoned is never saved. Otherwise the stream only
    // completes once the save has landed, so callers can refresh on done.
    yield completePlan;
    await _persistItinerary(trip, completePlan);
  }

  /// [plan] with the selected places it visits saved under
  /// [PlanPlaceRef.itineraryKey]. The plan is saved before the user taps
  /// Start Trip, and the selected places exist only on the generator
  /// screen. Without this list, applying the saved plan later (Plan View)
  /// could not resolve a meal at a selected restaurant, which is matched by
  /// place_id alone, so the restaurant would never become a stop. The match
  /// is deliberately loose (see [_mayReferTo]): an extra place costs a few
  /// hundred bytes, a missing one loses a stop. The user's own stops
  /// (`existing_…`) are left out because they resolve from the trip's stops.
  Map<String, dynamic> _withKnownPlaces(
    Map<String, dynamic> plan,
    List<DiscoveredPlace> selectedPlaces,
  ) {
    final timeline = _timelineOf(plan);
    final seenIds = <String>{};
    final known = [
      for (final place in selectedPlaces)
        if (!place.placeId.startsWith(_existingStopPrefix) &&
            (place.placeId.isEmpty || seenIds.add(place.placeId)) &&
            timeline.any((event) => _mayReferTo(event, place)))
          PlanPlaceRef.fromDiscoveredPlace(place).toJson(),
    ];
    final out = Map<String, dynamic>.of(plan)
      ..remove(PlanPlaceRef.itineraryKey);
    if (known.isNotEmpty) out[PlanPlaceRef.itineraryKey] = known;
    return out;
  }

  /// Whether plan application could resolve [event] to [place]. This is a
  /// superset of what its resolution uses: the echoed place_id, the same
  /// name or one name containing the other, or the event lying within
  /// 500 m of the place.
  bool _mayReferTo(Map<String, dynamic> event, DiscoveredPlace place) {
    final placeId = event['place_id']?.toString().trim();
    if (placeId != null && placeId.isNotEmpty && placeId == place.placeId) {
      return true;
    }
    final title = _nameKey(event['title']?.toString() ?? '');
    final name = _nameKey(place.name);
    if (title.isNotEmpty && name.isNotEmpty) {
      if (title == name) return true;
      final (shorter, longer) =
          title.length <= name.length ? (title, name) : (name, title);
      if (shorter.length >= 4 && ' $longer '.contains(' $shorter ')) {
        return true;
      }
    }
    final lat = _asNum(event['lat'])?.toDouble();
    final lng = _asNum(event['lng'])?.toDouble();
    return lat != null &&
        lng != null &&
        (lat != 0 || lng != 0) &&
        _haversineKm(lat, lng, place.lat, place.lng) <= 0.5;
  }

  /// Writes [plan] to `trips.ai_itinerary`. Throws a user-facing
  /// [GeminiException] on failure so the caller can surface it, including
  /// when RLS (a viewer collaborator) or a deleted trip let the update match
  /// no row.
  Future<void> _persistItinerary(
    Trip trip,
    Map<String, dynamic> plan,
  ) async {
    final stopwatch = Stopwatch()..start();
    final List<dynamic> rows;
    try {
      final updates = <String, dynamic>{
        'ai_itinerary': plan,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };
      if (trip.status == 'draft') {
        updates['status'] = 'planned';
      }
      rows = await _client
          .from('trips')
          .update(updates)
          .eq('id', trip.id)
          .select('id');
      stopwatch.stop();
      debugPrint(
        '[Perf][AIRepo] persistItinerary:done trip=${trip.id} elapsedMs=${stopwatch.elapsedMilliseconds}',
      );
    } catch (e) {
      stopwatch.stop();
      debugPrint(
        '[Perf][AIRepo] persistItinerary:failed trip=${trip.id} elapsedMs=${stopwatch.elapsedMilliseconds} error=$e',
      );
      throw GeminiException(
        'Your plan was created but could not be saved. Check your connection and try again.',
      );
    }
    if (rows.isEmpty) {
      debugPrint(
        '[Perf][AIRepo] persistItinerary:noRow trip=${trip.id} (no edit access or trip deleted)',
      );
      throw GeminiException(
        'Your plan was created but could not be saved: you don\'t have permission to edit this trip.',
      );
    }
  }

  /// Normalizes a complete model response and runs the travel-time pass.
  /// Throws when the plan has no usable timeline.
  Future<Map<String, dynamic>> _completePlan(
    Map<String, dynamic> raw, {
    required List<DiscoveredPlace> selectedPlaces,
    DateTime? deadline,
  }) {
    final normalized = _normalizePlan(_unwrapPlan(raw));
    if (!_isUsablePlan(normalized, selectedPlaces: selectedPlaces)) {
      throw GeminiException(
        'The AI returned an incomplete plan. Please try again.',
      );
    }
    return _finalizeItinerary(normalized, deadline: deadline);
  }

  /// Strictly decodes a WHOLE plan object. Returns null for truncated or
  /// malformed text — partial output must never pass as a finished plan.
  Map<String, dynamic>? _decodePlan(String raw) {
    try {
      final decoded = jsonDecode(_extractJson(raw.trim()));
      if (decoded is! Map) return null;
      return _unwrapPlan(decoded.map((k, v) => MapEntry(k.toString(), v)));
    } on FormatException {
      return null;
    }
  }

  /// Tolerates a single wrapper object such as `{"itinerary": {...}}`.
  Map<String, dynamic> _unwrapPlan(Map<String, dynamic> plan) {
    if (plan['timeline'] == null && plan.length == 1) {
      final inner = plan.values.first;
      if (inner is Map && inner['timeline'] is List) {
        return inner.map((k, v) => MapEntry(k.toString(), v));
      }
    }
    return plan;
  }

  /// A plan is usable when it has a timeline and — when [selectedPlaces] is
  /// not empty — visits at least one of them. A meal/snack event counts as a
  /// visit when it is at one of the selected places, so a food-only
  /// selection (Foodie vibe: restaurants, cafes) scheduled as meals passes.
  bool _isUsablePlan(
    Map<String, dynamic> plan, {
    List<DiscoveredPlace> selectedPlaces = const [],
  }) {
    final timeline = _timelineOf(plan);
    if (timeline.isEmpty) return false;
    if (selectedPlaces.isEmpty) return true;
    return timeline.any(
      (e) =>
          _visitEventTypes.contains(e['type']) ||
          (_foodEventTypes.contains(e['type']) &&
              _isAtSelectedPlace(e, selectedPlaces)),
    );
  }

  /// Whether [event] takes place at one of [places]: by the place_id the
  /// model echoes, by the place's full name appearing in the title (whole
  /// words), or by sitting on its coordinates. Never by the title appearing
  /// in the name: a generic "Lunch" or "Cafe" would match "Cafe Mondegar".
  bool _isAtSelectedPlace(
    Map<String, dynamic> event,
    List<DiscoveredPlace> places,
  ) {
    final placeId = event['place_id']?.toString();
    final title = _nameKey(event['title']?.toString() ?? '');
    final lat = _asNum(event['lat'])?.toDouble();
    final lng = _asNum(event['lng'])?.toDouble();
    final hasCoords = lat != null && lng != null && (lat != 0 || lng != 0);
    for (final place in places) {
      if (placeId != null && placeId == place.placeId) return true;
      final name = _nameKey(place.name);
      if (title.isNotEmpty &&
          name.length >= 4 &&
          ' $title '.contains(' $name ')) {
        return true;
      }
      if (hasCoords && _haversineKm(lat, lng, place.lat, place.lng) <= 0.15) {
        return true;
      }
    }
    return false;
  }

  /// Lower-case words of [name]: letters (with combining marks) and digits
  /// of every script.
  static String _nameKey(String name) => name
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true), ' ')
      .trim();

  List<Map<String, dynamic>> _timelineOf(Map<String, dynamic> plan) {
    final timeline = plan['timeline'];
    if (timeline is! List) return const [];
    return timeline
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
  }


  Map<String, dynamic> _attemptPartialParse(String raw) {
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

  /// Timeline event fields that must be numbers / strings (see
  /// [_normalizeEvent]).
  static const _eventNumFields = ['lat', 'lng', 'cost_estimate', 'distance_km'];
  static const _eventStringFields = [
    'title',
    'subtitle',
    'time',
    'end_time',
    'tip',
    'road_info',
  ];

  /// Model JSON is untrusted: coerces types the UI reads with hard casts
  /// (`event['day'] as int?`, `warnings as List`) so a stray string or
  /// double can't crash the plan views.
  Map<String, dynamic> _normalizePlan(Map<String, dynamic> raw) {
    final timeline = _timelineOf(raw).map(_normalizeEvent).toList();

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
      'recommended_days': _asNum(raw['recommended_days'])?.toInt() ?? 1,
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
      'warnings': _asStringList(raw['warnings']),
      'pro_tips': _asStringList(raw['pro_tips']),
    };
  }

  /// One timeline event with its fields coerced: day / duration_minutes to
  /// int, coordinates / cost / distance to num, is_hidden_gem to bool, and
  /// text fields (title, type, place_id, times, ...) to String. Absent keys
  /// stay absent; `place_id` is kept so plan application can resolve the
  /// event back to its place.
  Map<String, dynamic> _normalizeEvent(Map<String, dynamic> e) {
    final placeId = e['place_id']?.toString().trim();
    return {
      ...e,
      if (e.containsKey('day')) 'day': _asNum(e['day'])?.toInt(),
      if (e.containsKey('duration_minutes'))
        'duration_minutes': _asNum(e['duration_minutes'])?.toInt(),
      for (final key in _eventNumFields)
        if (e.containsKey(key)) key: _asNum(e[key]),
      for (final key in _eventStringFields)
        if (e.containsKey(key)) key: e[key]?.toString(),
      if (e.containsKey('type'))
        'type': e['type']?.toString().trim().toLowerCase(),
      if (e.containsKey('place_id'))
        'place_id': placeId == null ||
                placeId.isEmpty ||
                placeId.toLowerCase() == 'null'
            ? null
            : placeId,
      if (e.containsKey('is_hidden_gem'))
        'is_hidden_gem': _asBool(e['is_hidden_gem']),
    };
  }

  List<String> _asStringList(Object? value) {
    if (value is List) {
      return value.where((e) => e != null).map((e) => e.toString()).toList();
    }
    if (value is String && value.trim().isNotEmpty) return [value.trim()];
    return const <String>[];
  }

  /// Numbers from model output: `12.5`, `"12.5"`, `"₹1,200"`. Null for
  /// anything without a number ("Free", null) and for NaN/infinity.
  num? _asNum(Object? value) {
    if (value is num) return value.isFinite ? value : null;
    if (value is! String) return null;
    final text = value.trim();
    final parsed = num.tryParse(text) ??
        num.tryParse(
          RegExp(r'-?\d+(?:\.\d+)?')
                  .firstMatch(text.replaceAll(',', ''))
                  ?.group(0) ??
              '',
        );
    return parsed != null && parsed.isFinite ? parsed : null;
  }

  /// `true`, `"true"`, `"yes"`, `1` -> true; anything else -> false.
  bool _asBool(Object? value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      return const {'true', 'yes', '1'}.contains(value.trim().toLowerCase());
    }
    return false;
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

  /// Event types that are a visit to a selected place.
  static const _visitEventTypes = {
    'attraction',
    'viewpoint',
    'hidden_gem',
    'photo_op',
  };

  /// Meal event types; a visit when held at a selected place (a selected
  /// restaurant or cafe). The schema's types plus ones models drift to.
  static const _foodEventTypes = {
    'breakfast',
    'lunch',
    'dinner',
    'snack',
    'meal',
    'restaurant',
    'cafe',
    'food',
  };

  /// A packed leg must be short by at least this much before it is worth a
  /// model round trip to re-time the plan.
  static const _minRepairShortfallMinutes = 10;

  /// Past [deadline] the (model) repair is skipped and the gap-filled plan
  /// is returned as is.
  Future<Map<String, dynamic>> _finalizeItinerary(
    Map<String, dynamic> plan, {
    DateTime? deadline,
  }) async {
    final filled = _fillDriveGaps(plan);
    final violations = _travelViolationCount(filled);
    if (violations == 0) return filled;
    if (deadline != null && DateTime.now().isAfter(deadline)) {
      debugPrint('[AIRepo] plan deadline passed; skipping timeline repair');
      return filled;
    }

    try {
      final original = _timelineOf(filled);
      final repairedTimeline = await _gemini.repairTimelineTimings(original);
      // Only the timeline comes from the repair; budget, warnings, tips etc.
      // stay exactly as generated.
      final normalizedRepair =
          _normalizePlan({...filled, 'timeline': repairedTimeline});
      final repaired = _fillDriveGaps({
        ...normalizedRepair,
        'timeline': _restoreEventIdentity(
          original,
          _timelineOf(normalizedRepair),
        ),
      });
      // The repair must keep every place, in order, and actually help —
      // otherwise keep the gap-filled original. We never mechanically re-time
      // (that could break the model's open/closed placement).
      final repairedTimelineOut = _timelineOf(repaired);
      if (!listEquals(_placeTitles(original), _placeTitles(repairedTimelineOut)) ||
          repairedTimelineOut.length < original.length ||
          _travelViolationCount(repaired) >= violations) {
        debugPrint(
          '[AIRepo] timeline repair rejected (places changed or no improvement); keeping gap-filled plan',
        );
        return filled;
      }
      return repaired;
    } catch (e) {
      debugPrint('[AIRepo] timeline repair failed, keeping gap-filled plan: $e');
      return filled;
    }
  }

  List<String> _placeTitles(List<Map<String, dynamic>> timeline) => timeline
      .where((e) => _placeEventTypes.contains(e['type']))
      .map(_titleKey)
      .toList();

  static String _titleKey(Map<String, dynamic> event) =>
      (event['title']?.toString() ?? '').trim().toLowerCase();

  static String _dayTitleKey(Map<String, dynamic> event) =>
      '${event['day']}|${_titleKey(event)}';

  /// Fields that tie an event to its place. The timing repair must not
  /// change them, but the budget model may drop or rewrite them.
  static const _eventIdentityFields = ['place_id', 'lat', 'lng'];

  /// Copies [_eventIdentityFields] from [original] onto the matching
  /// [repaired] events: the n-th place event with the same title as the
  /// original's n-th (a repair whose places differ is rejected anyway), any
  /// other event by day and title, in order. Unmatched events (new drives)
  /// are left as they are.
  List<Map<String, dynamic>> _restoreEventIdentity(
    List<Map<String, dynamic>> original,
    List<Map<String, dynamic>> repaired,
  ) {
    final originalPlaces =
        original.where((e) => _placeEventTypes.contains(e['type'])).toList();
    final otherByTitle = <String, List<Map<String, dynamic>>>{};
    for (final e in original) {
      if (_placeEventTypes.contains(e['type'])) continue;
      otherByTitle.putIfAbsent(_dayTitleKey(e), () => []).add(e);
    }

    var placeIndex = 0;
    final out = <Map<String, dynamic>>[];
    for (final event in repaired) {
      Map<String, dynamic>? source;
      if (_placeEventTypes.contains(event['type'])) {
        final candidate = placeIndex < originalPlaces.length
            ? originalPlaces[placeIndex++]
            : null;
        if (candidate != null && _titleKey(candidate) == _titleKey(event)) {
          source = candidate;
        }
      } else {
        final queue = otherByTitle[_dayTitleKey(event)];
        if (queue != null && queue.isNotEmpty) source = queue.removeAt(0);
      }
      if (source == null) {
        out.add(event);
        continue;
      }
      final restored = Map<String, dynamic>.of(event);
      for (final key in _eventIdentityFields) {
        if (source.containsKey(key)) {
          restored[key] = source[key];
        } else {
          restored.remove(key);
        }
      }
      out.add(restored);
    }
    return out;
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
      if (_asNum(cur['day'])?.toInt() != _asNum(next['day'])?.toInt()) {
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
        'distance_km': ?km,
        'is_hidden_gem': false,
      });
      // Avoid showing the same distance twice (drive leg + destination chip).
      if (km != null) next['distance_km'] = null;
    }
    return {...plan, 'timeline': out};
  }

  /// Number of adjacent place-event pairs packed with far less time than the
  /// distance between them requires — the case the model must re-time.
  /// Minor shortfalls (under [_minRepairShortfallMinutes]) are ignored.
  int _travelViolationCount(Map<String, dynamic> plan) {
    final timeline = _timelineOf(plan);
    var count = 0;
    for (var i = 0; i < timeline.length - 1; i++) {
      final a = timeline[i];
      final b = timeline[i + 1];
      if (!_placeEventTypes.contains(a['type']) ||
          !_placeEventTypes.contains(b['type'])) {
        continue;
      }
      if (_asNum(a['day'])?.toInt() != _asNum(b['day'])?.toInt()) continue;
      final km = _legKm(a, b);
      if (km == null || km < 1.0) continue;
      final endA = _parseHhmm(a['end_time'] ?? a['time']);
      final startB = _parseHhmm(b['time']);
      if (endA == null || startB == null) continue;
      final gap = startB - endA;
      final needed = _driveMinutes(km);
      if (gap < needed * 0.5 && needed - gap >= _minRepairShortfallMinutes) {
        count++;
      }
    }
    return count;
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
    int? maxRetries,
    bool expandOutputBudget = false,
    DateTime? deadline,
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
      maxRetries: maxRetries,
      expandOutputBudget: expandOutputBudget,
      deadline: deadline,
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
  /// Yields partial plans as Gemini streams them (UI only), then the complete
  /// replanned itinerary, which is persisted to `trips.ai_itinerary` before
  /// the stream completes — callers invalidate [tripDetailProvider] on done.
  /// If the response is incomplete or the save fails, the stream errors and
  /// the existing itinerary is left untouched.
  Stream<Map<String, dynamic>> replanFromPositionStream({
    required Trip trip,
    required List<Stop> remainingStops,
    required double currentLat,
    required double currentLng,
    Vehicle? vehicle,
  }) async* {
    if (remainingStops.isEmpty) return;

    final now = DateTime.now();
    final deadline = now.add(_planDeadline);
    // The saved place list is app data for plan application, not something
    // the model should read (or pay tokens for). Every remaining place is
    // already a stop, so the replanned plan doesn't need it either.
    final existingItinerary = <String, dynamic>{...?trip.aiItinerary}
      ..remove(PlanPlaceRef.itineraryKey);

    final placesJson = remainingStops.map((s) {
      final googleId = s.placeId?.trim();
      final map = {
        // Echoed on the events that visit this stop, so plan application
        // resolves them to it. Same ids route discovery uses.
        'place_id': googleId != null &&
                googleId.isNotEmpty &&
                !googleId.startsWith(_existingStopPrefix)
            ? googleId
            : '$_existingStopPrefix${s.id}',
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

    var lastTimelineLen = 0;
    final buffer = StringBuffer();

    try {
      final rawStream = _gemini.replanStream(
        existingItinerary: existingItinerary,
        remainingPlaces: placesJson,
        currentLat: currentLat,
        currentLng: currentLng,
        currentTime: now,
        currentDay: _currentTripDay(trip, existingItinerary, now),
        deadline: deadline,
      );

      await for (final chunk in rawStream) {
        buffer.write(chunk);
        final partial = _attemptPartialParse(buffer.toString());
        final len = (partial['timeline'] as List?)?.length ?? 0;
        if (len > lastTimelineLen || len == 0) {
          if (len > lastTimelineLen) lastTimelineLen = len;
          yield partial;
        }
      }
    } catch (e) {
      debugPrint('[AIRepo] replanFromPosition: stream failed: $e');
      rethrow;
    }

    // Only a whole, parseable plan may replace the saved itinerary — a
    // partial would silently drop the rest of the trip.
    final decoded = _decodePlan(buffer.toString());
    final finalPlan = decoded == null ? null : _normalizePlan(decoded);
    // The model may legitimately drop places that no longer fit the day, so
    // only an empty timeline counts as unusable here.
    if (finalPlan == null || !_isUsablePlan(finalPlan)) {
      debugPrint(
        '[AIRepo] replanFromPosition: incomplete response (${buffer.length} chars)',
      );
      throw GeminiException(
        'The AI returned an incomplete plan, so your current plan was kept. Please try again.',
      );
    }

    yield finalPlan;
    await _persistItinerary(trip, finalPlan);
  }

  /// 1-based itinerary day the traveller is on at [now], from the trip's
  /// start date, clamped to the itinerary's days.
  int _currentTripDay(
    Trip trip,
    Map<String, dynamic> itinerary,
    DateTime now,
  ) {
    final start = trip.startedAt?.toLocal();
    if (start == null) return 1;
    var lastDay = 1;
    for (final e in _timelineOf(itinerary)) {
      final day = _asNum(e['day'])?.toInt() ?? 1;
      if (day > lastDay) lastDay = day;
    }
    // Compare calendar dates in UTC so a DST change can't shorten a day.
    final elapsed = DateTime.utc(now.year, now.month, now.day)
        .difference(DateTime.utc(start.year, start.month, start.day))
        .inDays;
    return (elapsed + 1).clamp(1, lastDay);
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
