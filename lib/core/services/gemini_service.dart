// coverage:ignore-file

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_generative_ai/google_generative_ai.dart';

class GeminiException implements Exception {
  GeminiException(this.message);
  final String message;

  @override
  String toString() => 'GeminiException: $message';
}

/// Primary plan model: Gemini 2.5 Flash.
///
/// Based on current Gemini docs, 2.5 Flash is the best fit for this app's
/// structured itinerary generation: strong price-performance, low latency,
/// high-volume capability, and better reasoning than Flash-Lite.
const String kDefaultPlanModel = 'gemini-2.5-flash';

/// Backup plan model: Gemini 2.5 Flash-Lite.
///
/// Used automatically when the primary plan model remains overloaded after
/// retries. Flash-Lite is the most cost-efficient high-throughput option and
/// a strong fallback for JSON itinerary generation.
const String kDefaultPlanBackupModel = 'gemini-2.5-flash-lite';

class GeminiService {
  GeminiService({
    required this.expert,
    required this.workhorse,
    required this.budget,
    required this.planModelId,
    required this.planBackupModelId,
    GenerativeModel? plan,
    GenerativeModel? planBackup,
  }) : plan = plan ?? workhorse,
       planBackup = planBackup ?? plan ?? workhorse;

  factory GeminiService.fromEnv() {
    final apiKey = dotenv.env['GEMINI_API_KEY'] ?? '';
    final planModelId = dotenv.env['MODEL_PLAN'] ?? kDefaultPlanModel;
    final planBackupModelId =
        dotenv.env['MODEL_PLAN_BACKUP'] ?? kDefaultPlanBackupModel;
    final workhorseModel = dotenv.env['MODEL_WORKHORSE'] ?? planModelId;
    return GeminiService(
      expert: GenerativeModel(
        model: dotenv.env['MODEL_EXPERT'] ?? planModelId,
        apiKey: apiKey,
      ),
      workhorse: GenerativeModel(model: workhorseModel, apiKey: apiKey),
      budget: GenerativeModel(
        model: dotenv.env['MODEL_BUDGET'] ?? planBackupModelId,
        apiKey: apiKey,
      ),
      planModelId: planModelId,
      planBackupModelId: planBackupModelId,
      plan: GenerativeModel(model: planModelId, apiKey: apiKey),
      planBackup: GenerativeModel(model: planBackupModelId, apiKey: apiKey),
    );
  }

  final GenerativeModel expert;
  final GenerativeModel workhorse;
  final GenerativeModel budget;

  /// Primary model used for plan generation.
  final GenerativeModel plan;
  final String planModelId;

  /// Automatic failover model for plan generation.
  final GenerativeModel planBackup;
  final String planBackupModelId;

  // Cache for repeatable queries (landmark QA, journal summaries)
  static final _responseCache = <String, _GeminiCacheEntry>{};
  static const _cacheTtl = Duration(hours: 4);
  static const _maxCacheEntries = 100;
  static const _planRetryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
  ];

  List<({String id, GenerativeModel model})> get _planCandidates {
    final seen = <String>{};
    final candidates = <({String id, GenerativeModel model})>[];

    if (seen.add(planModelId)) {
      candidates.add((id: planModelId, model: plan));
    }
    if (seen.add(planBackupModelId)) {
      candidates.add((id: planBackupModelId, model: planBackup));
    }

    return candidates;
  }

  // ---------------------------------------------------------------------------
  // Replan Generation (State-Aware Mutation)
  // ---------------------------------------------------------------------------

  Stream<String> replanStream({
    required Map<String, dynamic> existingItinerary,
    required List<Map<String, dynamic>> remainingPlaces,
    required double currentLat,
    required double currentLng,
    required DateTime currentTime,
  }) async* {
    final promptStr = _buildReplanPrompt(
      existingItinerary: existingItinerary,
      remainingPlaces: remainingPlaces,
      currentLat: currentLat,
      currentLng: currentLng,
      currentTime: currentTime,
    );

    final tokenLimit = _tokenLimitForPlaceCount(remainingPlaces.length);
    final timeoutSecs = 60 + (remainingPlaces.length * 3).clamp(0, 60);

    debugPrint(
      '[Gemini] replanStream: ${promptStr.length} chars, ${remainingPlaces.length} places',
    );

    GeminiException? lastError;

    for (final candidate in _planCandidates) {
      debugPrint('[Gemini] replanStream using model=${candidate.id}');
      for (var attempt = 0; attempt <= _planRetryDelays.length; attempt++) {
        var emittedAnyChunk = false;
        try {
          final stream = candidate.model.generateContentStream(
            [Content.text(promptStr)],
            generationConfig: GenerationConfig(
              responseMimeType: 'application/json',
              maxOutputTokens: tokenLimit,
              temperature: 0.7,
            ),
          );

          await for (final chunk in stream.timeout(
            Duration(seconds: timeoutSecs),
          )) {
            if (chunk.text != null && chunk.text!.isNotEmpty) {
              emittedAnyChunk = true;
              yield chunk.text!;
            }
          }
          return; // Success
        } on TimeoutException {
          final hasRetryLeft = attempt < _planRetryDelays.length;
          if (hasRetryLeft) {
            debugPrint(
              '[Gemini] replanStream timeout on attempt $attempt. Retrying in ${_planRetryDelays[attempt].inSeconds}s...',
            );
            await Future.delayed(_planRetryDelays[attempt]);
            continue;
          }
          lastError = GeminiException(
            'AI replan generation timed out. Please try again in a moment.',
          );
          if (emittedAnyChunk) {
            throw lastError;
          }
          break;
        } catch (e) {
          debugPrint('[Gemini] replanStream error: $e');
          lastError = GeminiException('Failed to replan itinerary: $e');
          if (emittedAnyChunk) {
            throw lastError;
          }
          break;
        }
      }
    }

    throw lastError ?? GeminiException('Replan generation failed.');
  }

  void _addCurrencyRules(StringBuffer prompt, String code, String symbol) {
    prompt.writeln(
      'CURRENCY: All monetary values (cost_estimate, fuel_cost_estimate, '
      'budget_breakdown, total_cost_estimate) MUST be in $code '
      '($symbol). Use local price levels typical for the trip region.',
    );
  }

  void _addCrowdRules(
    StringBuffer prompt,
    DateTime? travelDate,
    String? departureTimeText,
  ) {
    if (travelDate != null) {
      const days = [
        'Monday',
        'Tuesday',
        'Wednesday',
        'Thursday',
        'Friday',
        'Saturday',
        'Sunday',
      ];
      final dayName = days[travelDate.weekday - 1];
      final isWeekend = travelDate.weekday >= 6;
      prompt.writeln(
        'CROWD AWARENESS: Trip starts on $dayName ${travelDate.day}/${travelDate.month}/${travelDate.year}.'
        ' Planned departure time is ${departureTimeText ?? "early morning"} local time.'
        '${isWeekend ? " It is a WEEKEND — temples, parks, and popular attractions will be significantly more crowded. Increase duration_minutes by 30-50% for these." : " Weekday — normal crowd levels."}'
        ' Adjust duration_minutes per stop based on expected crowd patterns for the specific day of week.',
      );
    }
  }

  void _addScheduleRules(StringBuffer prompt) {
    prompt.writeln(
      '  - SCHEDULE AWARENESS: You are provided with the operating hours ("operating_hours") for the selected places. '
      'Ensure the arrival and departure times for each attraction fall strictly within these hours for the scheduled day of the week. '
      'If a place is entirely closed on the day of travel, or closed during the only available time window, you MUST still include the place in the timeline, but add a clear warning to the "subtitle" or "tip" field indicating that it is expected to be closed at this time.',
    );
  }

  void _addExtrasRules(StringBuffer prompt) {
    prompt.writeln(
      'PROS_CONS: Provide a "pros_cons" object with "pros" (3-4 high-level advantages) and "cons" (2-3 general challenges) specific to this route/itinerary.',
    );
    prompt.writeln(
      'WARNINGS: You MUST provide 2-3 specific, actionable safety/timing "warnings" in the "warnings" array. These should be critical (e.g. "Night driving not recommended on Ghats", "Avoid XYZ during monsoon", "Expect heavy traffic at ABC toll"). Do NOT leave this empty.',
    );
    prompt.writeln(
      'PRO_TIPS: You MUST provide 3-5 practical "pro_tips" in the "pro_tips" array (e.g. "Best view is from the left side", "Try the tea at XYZ", "Carry cash for ABC").',
    );
  }

  void _addPlacesAndVehicle(
    StringBuffer prompt,
    List<Map<String, dynamic>> selectedPlaces,
    Map<String, dynamic>? vehicle,
  ) {
    prompt.writeln(
      'Selected places (name|lat|lng|category|rating|review_count):',
    );
    for (final p in selectedPlaces) {
      final name = p['name'] ?? '';
      final lat = p['lat'];
      final lng = p['lng'];
      final category = p['category'] ?? '';
      final rating = p['rating'] != null ? p['rating'].toString() : '';
      final reviews = p['review_count'] != null
          ? p['review_count'].toString()
          : '';
      prompt.writeln('$name|$lat|$lng|$category|$rating|$reviews');
    }

    if (vehicle != null) {
      prompt.writeln(
        'Vehicle: ${vehicle['name']} (${vehicle['mileage_km_per_liter']} km/l)',
      );
    }
  }

  void _addJsonSchemaRule(StringBuffer prompt, int placeCount) {
    prompt.writeln();
    prompt.writeln(
      'IMPORTANT: Provide a rich, detailed timeline. Include "photo_op", "hidden_gem", and "snack" events ONLY IF relevant to the $placeCount selected places or necessary for logistics. Keep subtitles and tips concise but engaging.',
    );
    prompt.writeln(
      '"route_summary": write ONE vivid, specific sentence (max ~22 words) that sells the trip — name the standout experience or hidden gem and the mood, like a friend who has done it. Avoid generic filler ("a great trip with many attractions") and never start with "This trip".',
    );
    prompt.writeln(
      'TIMING (mandatory): the schedule must be physically continuous. Every event\'s "time" MUST equal the previous event\'s "end_time", and "end_time" MUST equal "time" + "duration_minutes". Insert "drive" events so travel between places is ALWAYS on the clock — two places with distance between them can never share the same start/end time.',
    );
    prompt.writeln('Respond ONLY with valid JSON, no markdown fences.');
    prompt.writeln(
      'JSON schema: {"route_label":"string","route_summary":"string","total_distance_km":0,"total_driving_hours":0,"total_trip_hours":0,"fuel_cost_estimate":null,"total_cost_estimate":0,"recommended_days":1,"timeline":[{"day":1,"time":"HH:MM","end_time":"HH:MM","title":"string","subtitle":"string","type":"depart|drive|breakfast|lunch|dinner|snack|fuel|rest_break|attraction|viewpoint|hidden_gem|photo_op|hotel|arrive","duration_minutes":0,"distance_km":null,"cost_estimate":null,"lat":null,"lng":null,"road_info":null,"tip":null,"is_hidden_gem":false}],"budget_breakdown":{"fuel":null,"food":0,"entry_fees":0,"tolls":0,"total":0},"pros_cons":{"pros":["str"],"cons":["str"]},"warnings":["str"],"pro_tips":["str"]}',
    );
  }

  String _buildRoadTripPrompt({
    required String startLocation,
    required String endLocation,
    required List<Map<String, dynamic>> selectedPlaces,
    required Map<String, dynamic> route,
    int? durationDays,
    double? budgetAmount,
    Map<String, dynamic>? vehicle,
    List<String> vibeTags = const [],
    String stayPreference = 'without',
    DateTime? travelDate,
    String currencyCode = 'USD',
    String currencySymbol = '\$',
  }) {
    // "without stay" means no hotel bookings — it does NOT cap the trip to one
    // day. Day count is driven solely by durationDays; stayPreference only
    // controls whether hotel events are added.
    final isMultiDay = (durationDays ?? 1) > 1;
    final addHotels = stayPreference != 'without';
    final hasVehicle =
        vehicle != null && vehicle['mileage_km_per_liter'] != null;
    final placeCount = selectedPlaces.length;

    final departureTimeText = travelDate == null
        ? null
        : '${travelDate.hour.toString().padLeft(2, '0')}:${travelDate.minute.toString().padLeft(2, '0')}';

    final prompt = StringBuffer()
      ..writeln(
        'You are an elite road-trip planner with deep local knowledge of routes worldwide. Create a detailed, optimized timeline for this trip.',
      )
      ..writeln();

    _addCurrencyRules(prompt, currencyCode, currencySymbol);

    prompt
      ..writeln()
      ..writeln('CRITICAL RULES:')
      ..writeln(
        '1. Include EVERY selected place below as an "attraction" or "viewpoint" event. Do NOT skip any.',
      )
      ..writeln(
        '2. ACCOUNT FOR TRAVEL TIME between EVERY two consecutive places. Unless they are literally walking-adjacent (<1 km / under ~15 min on foot), you MUST insert a "drive" event with realistic distance_km and duration_minutes between them. The clock MUST advance for this travel: every event\'s "time" MUST equal the previous event\'s "end_time" — NEVER schedule a place to start at the exact moment the previous one ended when there is distance between them. If accounting for travel would push a place past its closing time, START THE DAY EARLIER or reorder nearby places — never drop the travel time and never let a place fall outside its operating hours.',
      )
      ..writeln(
        '3. Do NOT add any extra "attraction", "viewpoint", "hidden_gem", or "photo_op" stops beyond the $placeCount selected places. If a selected place is obscure or highly scenic, you MAY label it as "hidden_gem" or "photo_op".',
      )
      ..writeln(
        '4. You MAY only add "meal", "fuel", "rest_break", "depart", "arrive", and "snack" events to fill the schedule. These are logistic stops, not new attractions.',
      )
      ..writeln(
        '5. Visit places in GEOGRAPHIC ORDER along the route (nearest to start first, progressing toward destination). No backtracking or circular loops.',
      )
      ..writeln(
        '6. Estimate realistic driving times based on the local geography, regional road quality, and speed limits of the specified route/country.',
      );

    if (departureTimeText != null) {
      prompt.writeln(
        '7. Respect departure time: day 1 must start at $departureTimeText local time (user-selected). '
        'Set the first "depart" event time to exactly $departureTimeText unless unavoidable (+/- 15 minutes max). '
        'Do not shift to early-morning defaults.',
      );
    } else {
      prompt.writeln('7. Start early (05:00-07:00), no driving after 22:00.');
    }

    _addCrowdRules(prompt, travelDate, departureTimeText);

    if (hasVehicle) {
      prompt.writeln(
        '8. FUEL: Vehicle does ${vehicle['mileage_km_per_liter']} km/l. Add fuel stops. Set fuel_cost_estimate.',
      );
    } else {
      prompt.writeln(
        '8. FUEL: No vehicle — set fuel_cost_estimate to null, no fuel events.',
      );
    }

    if (!isMultiDay) {
      prompt.writeln('9. DAY TRIP: No hotel/stay events.');
    } else if (addHotels) {
      prompt.writeln(
        '9. MULTI-DAY: $durationDays days. Distribute the places across all '
        '$durationDays days (roughly balanced) — every event MUST carry the '
        'correct "day" number from 1 to $durationDays. Add a hotel event at '
        'the end of each day except the last.',
      );
    } else {
      prompt.writeln(
        '9. MULTI-DAY (no stays): $durationDays days. Distribute the places '
        'across all $durationDays days (roughly balanced) — every event MUST '
        'carry the correct "day" number from 1 to $durationDays. Do NOT add '
        'hotel/stay events; instead end each day (except the last) with a brief '
        '"rest_break" marker noting the traveller arranges their own overnight.',
      );
    }

    if (isMultiDay) {
      prompt.writeln(
        'MULTI-DAY PLACES: Some places (amusement parks, large temple complexes, national parks, hill stations) '
        'need a full day or more. If a selected place is known to require 4+ hours, set duration_minutes accordingly '
        'and DO NOT rush it into a packed day. If the trip is long enough, split the visit across two days '
        '(e.g. morning + next morning)${addHotels ? ' with a hotel stay nearby' : ' (no hotel — the traveller arranges their own overnight)'}. '
        'Add a subtitle note like "Full day recommended" '
        'or "Continue from yesterday" for such places.',
      );
    }

    _addScheduleRules(prompt);

    if (vibeTags.isNotEmpty) {
      prompt.writeln('10. VIBE: ${vibeTags.join(", ")}');
    }
    if (budgetAmount != null) {
      prompt.writeln(
        '11. BUDGET: Stay under $currencySymbol${budgetAmount.toStringAsFixed(0)} ($currencyCode).',
      );
    }

    prompt.writeln(
      '12. BUDGET_BREAKDOWN: You MUST calculate and output a breakdown of estimated costs in the "budget_breakdown" object. Calculate "food" based on meal events, "entry_fees" based on attraction events, "tolls" based on the route, and "fuel" based on "fuel_cost_estimate". "total" must be the sum of these.',
    );

    _addExtrasRules(prompt);

    prompt
      ..writeln()
      ..writeln(
        'Route: ${route['summary']} | ${route['distance_km']} km | ${route['duration_minutes']} min',
      )
      ..writeln('Start: $startLocation')
      ..writeln('End: $endLocation');

    _addPlacesAndVehicle(prompt, selectedPlaces, vehicle);
    _addJsonSchemaRule(prompt, placeCount);

    return prompt.toString();
  }

  String _buildSingleDestinationPrompt({
    required String endLocation,
    required List<Map<String, dynamic>> selectedPlaces,
    int? durationDays,
    double? budgetAmount,
    List<String> vibeTags = const [],
    String stayPreference = 'without',
    DateTime? travelDate,
    String currencyCode = 'USD',
    String currencySymbol = '\$',
  }) {
    // See note in the road-trip builder: stayPreference controls hotels only,
    // never the number of days.
    final isMultiDay = (durationDays ?? 1) > 1;
    final addHotels = stayPreference != 'without';
    final placeCount = selectedPlaces.length;

    final departureTimeText = travelDate == null
        ? null
        : '${travelDate.hour.toString().padLeft(2, '0')}:${travelDate.minute.toString().padLeft(2, '0')}';

    final prompt = StringBuffer()
      ..writeln(
        'You are an elite city-break planner with deep local knowledge. Create a detailed, optimized timeline for exploring this destination.',
      )
      ..writeln();

    _addCurrencyRules(prompt, currencyCode, currencySymbol);

    prompt
      ..writeln()
      ..writeln('CRITICAL RULES:')
      ..writeln(
        '1. Include EVERY selected place below as an "attraction" or "viewpoint" event. Do NOT skip any.',
      )
      ..writeln(
        '2. This is a single-destination trip (city break). Group places by neighborhood/proximity each day to minimize criss-crossing. Between EVERY two consecutive places insert a short "drive" event (walking or local transit) with realistic distance_km and duration_minutes — the clock MUST advance for it: every event\'s "time" MUST equal the previous event\'s "end_time". NEVER schedule the next place to start the instant the previous one ended when they are apart. If travel time would push a place past its closing time, start the day earlier or reorder — never let a place fall outside its operating hours.',
      )
      ..writeln(
        '3. Do NOT add any extra "attraction", "viewpoint", "hidden_gem", or "photo_op" stops beyond the $placeCount selected places. If a selected place is obscure or highly scenic, you MAY label it as "hidden_gem" or "photo_op".',
      )
      ..writeln(
        '4. You MAY only add "meal", "rest_break", "depart", "arrive", and "snack" events to fill the schedule. These are logistic stops, not new attractions.',
      )
      ..writeln(
        '5. Estimate realistic travel times between places within the city, assuming local traffic and transit options.',
      );

    if (departureTimeText != null) {
      prompt.writeln(
        '6. Respect departure time: day 1 must start at $departureTimeText local time (user-selected). '
        'Set the first "depart" event time to exactly $departureTimeText unless unavoidable (+/- 15 minutes max). '
        'Do not shift to early-morning defaults.',
      );
    } else {
      prompt.writeln(
        '6. Start the day around 08:00-09:00, finish exploring around 20:00-22:00.',
      );
    }

    _addCrowdRules(prompt, travelDate, departureTimeText);
    _addScheduleRules(prompt);

    prompt.writeln(
      '7. FUEL: This is a city trip, so inter-city fuel calculation is not needed. Set fuel_cost_estimate to null or 0.',
    );

    if (!isMultiDay) {
      prompt.writeln('8. DAY TRIP: No hotel/stay events.');
    } else if (addHotels) {
      prompt.writeln(
        '8. MULTI-DAY: $durationDays days. Distribute the places across all '
        '$durationDays days (roughly balanced) — every event MUST carry the '
        'correct "day" number from 1 to $durationDays. Add a hotel event at '
        'the end of each day except the last.',
      );
    } else {
      prompt.writeln(
        '8. MULTI-DAY (no stays): $durationDays days. Distribute the places '
        'across all $durationDays days (roughly balanced) — every event MUST '
        'carry the correct "day" number from 1 to $durationDays. Do NOT add '
        'hotel/stay events; instead end each day (except the last) with a brief '
        '"rest_break" marker noting the traveller arranges their own overnight.',
      );
    }

    if (isMultiDay) {
      prompt.writeln(
        'MULTI-DAY PLACES: Some places (amusement parks, large temple complexes, national parks, hill stations) '
        'need a full day or more. If a selected place is known to require 4+ hours, set duration_minutes accordingly '
        'and DO NOT rush it into a packed day. If the trip is long enough, split the visit across two days '
        '(e.g. morning + next morning)${addHotels ? ' with a hotel stay nearby' : ' (no hotel — the traveller arranges their own overnight)'}. '
        'Add a subtitle note like "Full day recommended" '
        'or "Continue from yesterday" for such places.',
      );
    }

    if (vibeTags.isNotEmpty) {
      prompt.writeln('9. VIBE: ${vibeTags.join(", ")}');
    }
    if (budgetAmount != null) {
      prompt.writeln(
        '10. BUDGET: Stay under $currencySymbol${budgetAmount.toStringAsFixed(0)} ($currencyCode).',
      );
    }

    prompt.writeln(
      '11. BUDGET_BREAKDOWN: You MUST calculate and output a breakdown of estimated costs in the "budget_breakdown" object. Calculate "food" based on meal events, "entry_fees" based on attraction events, and "tolls" to 0. "total" must be the sum of these.',
    );

    _addExtrasRules(prompt);

    prompt
      ..writeln()
      ..writeln('Destination: $endLocation');

    _addPlacesAndVehicle(prompt, selectedPlaces, null);
    _addJsonSchemaRule(prompt, placeCount);

    return prompt.toString();
  }

  String _buildReplanPrompt({
    required Map<String, dynamic> existingItinerary,
    required List<Map<String, dynamic>> remainingPlaces,
    required double currentLat,
    required double currentLng,
    required DateTime currentTime,
  }) {
    final currentTimeStr =
        '${currentTime.hour.toString().padLeft(2, '0')}:${currentTime.minute.toString().padLeft(2, '0')}';

    final prompt = StringBuffer()
      ..writeln('You are an elite, state-aware AI travel coordinator.')
      ..writeln(
        'The user is currently on an active trip and needs to adjust their itinerary dynamically.',
      )
      ..writeln()
      ..writeln('CURRENT STATE:')
      ..writeln('- Current Time: $currentTimeStr')
      ..writeln(
        '- Current Location: Latitude $currentLat, Longitude $currentLng',
      )
      ..writeln()
      ..writeln('REMAINING PLACES TO VISIT:')
      ..writeln(jsonEncode(remainingPlaces))
      ..writeln()
      ..writeln('EXISTING ITINERARY JSON:')
      ..writeln(jsonEncode(existingItinerary))
      ..writeln()
      ..writeln('CRITICAL RULES:')
      ..writeln(
        '1. Do NOT build a new plan from scratch. You must output a JSON object that perfectly matches the existing schema (timeline, budget_breakdown, fuel_cost_estimate, etc.).',
      )
      ..writeln(
        '2. Drop any timeline events from the existing itinerary that have already occurred or finished *before* the Current Time ($currentTimeStr).',
      )
      ..writeln(
        '3. Shift the upcoming timeline events forward. The very next event should ideally start near the Current Time.',
      )
      ..writeln(
        '4. If the new times conflict with the operating hours ("operating_hours") of the remaining places, or if daylight runs out, drop the lowest-priority place (based on review_count/rating) so the schedule remains realistic.',
      )
      ..writeln(
        '5. Ensure the sequence of places mostly respects the original logic, unless rerouting from the current location drastically saves time.',
      )
      ..writeln(
        '6. Keep the existing hotel/stay events intact unless they must be shifted later into the evening.',
      )
      ..writeln()
      ..writeln(
        'Output ONLY valid JSON without markdown wrapping (no ```json).',
      );

    return prompt.toString();
  }

  int _tokenLimitForPlaceCount(int count) {
    // Tightly sized to avoid over-generation and reduce TTFT.
    if (count > 15) return 8192;
    if (count > 8) return 5120;
    if (count > 4) return 3072;
    return 2048; // 2–4 places need ~1000–1500 tokens; 2048 gives safe headroom
  }

  /// Streaming plan generation — yields raw text chunks as they arrive.
  Stream<String> generatePlanStream({
    required String startLocation,
    required String endLocation,
    required List<Map<String, dynamic>> selectedPlaces,
    required Map<String, dynamic> route,
    int? durationDays,
    double? budgetAmount,
    Map<String, dynamic>? vehicle,
    List<String> vibeTags = const [],
    String stayPreference = 'without',
    DateTime? travelDate,
    String currencyCode = 'USD',
    String currencySymbol = '\$',
  }) async* {
    final isSingleDestination = startLocation == endLocation;
    final promptStr = isSingleDestination
        ? _buildSingleDestinationPrompt(
            endLocation: endLocation,
            selectedPlaces: selectedPlaces,
            durationDays: durationDays,
            budgetAmount: budgetAmount,
            vibeTags: vibeTags,
            stayPreference: stayPreference,
            travelDate: travelDate,
            currencyCode: currencyCode,
            currencySymbol: currencySymbol,
          )
        : _buildRoadTripPrompt(
            startLocation: startLocation,
            endLocation: endLocation,
            selectedPlaces: selectedPlaces,
            route: route,
            durationDays: durationDays,
            budgetAmount: budgetAmount,
            vehicle: vehicle,
            vibeTags: vibeTags,
            stayPreference: stayPreference,
            travelDate: travelDate,
            currencyCode: currencyCode,
            currencySymbol: currencySymbol,
          );

    final tokenLimit = _tokenLimitForPlaceCount(selectedPlaces.length);
    debugPrint(
      '[Gemini] generatePlanStream: ${promptStr.length} chars, ${selectedPlaces.length} places, tokenLimit=$tokenLimit',
    );

    GeminiException? lastError;

    for (final candidate in _planCandidates) {
      debugPrint('[Gemini] generatePlanStream using model=${candidate.id}');

      for (var attempt = 0; attempt <= _planRetryDelays.length; attempt++) {
        var emittedAnyChunk = false;
        try {
          final stream = candidate.model.generateContentStream(
            [Content.text(promptStr)],
            generationConfig: GenerationConfig(
              responseMimeType: 'application/json',
              maxOutputTokens: tokenLimit,
              temperature: 0.8,
            ),
          );

          await for (final chunk in stream) {
            final text = chunk.text;
            if (text != null && text.isNotEmpty) {
              emittedAnyChunk = true;
              yield text;
            }
          }
          return;
        } on GenerativeAIException catch (e) {
          final shouldRetry = _isTransientPlanError(e.message);
          final hasRetryLeft = attempt < _planRetryDelays.length;
          if (shouldRetry && hasRetryLeft && !emittedAnyChunk) {
            debugPrint(
              '[Gemini] generatePlanStream model=${candidate.id} transient error; retrying in ${_planRetryDelays[attempt].inSeconds}s (attempt ${attempt + 1}): ${e.message}',
            );
            await Future.delayed(_planRetryDelays[attempt]);
            continue;
          }
          lastError = GeminiException(_friendlyPlanFailureMessage(e.message));
          if (emittedAnyChunk || !shouldRetry) {
            throw lastError;
          }
          break;
        } on TimeoutException catch (_) {
          final hasRetryLeft = attempt < _planRetryDelays.length;
          if (hasRetryLeft && !emittedAnyChunk) {
            debugPrint(
              '[Gemini] generatePlanStream model=${candidate.id} timeout; retrying in ${_planRetryDelays[attempt].inSeconds}s (attempt ${attempt + 1})',
            );
            await Future.delayed(_planRetryDelays[attempt]);
            continue;
          }
          lastError = GeminiException(
            'AI generation timed out. Please try again in a moment.',
          );
          if (emittedAnyChunk) {
            throw lastError;
          }
          break;
        }
      }
    }

    throw lastError ??
        GeminiException('Plan generation failed. Please try again.');
  }

  /// Non-streaming fallback — used if streaming fails.
  Future<Map<String, dynamic>> generatePlan({
    required String startLocation,
    required String endLocation,
    required List<Map<String, dynamic>> selectedPlaces,
    required Map<String, dynamic> route,
    int? durationDays,
    double? budgetAmount,
    Map<String, dynamic>? vehicle,
    List<String> vibeTags = const [],
    String stayPreference = 'without',
    DateTime? travelDate,
    String currencyCode = 'USD',
    String currencySymbol = '\$',
  }) async {
    final isSingleDestination = startLocation == endLocation;
    final promptStr = isSingleDestination
        ? _buildSingleDestinationPrompt(
            endLocation: endLocation,
            selectedPlaces: selectedPlaces,
            durationDays: durationDays,
            budgetAmount: budgetAmount,
            vibeTags: vibeTags,
            stayPreference: stayPreference,
            travelDate: travelDate,
            currencyCode: currencyCode,
            currencySymbol: currencySymbol,
          )
        : _buildRoadTripPrompt(
            startLocation: startLocation,
            endLocation: endLocation,
            selectedPlaces: selectedPlaces,
            route: route,
            durationDays: durationDays,
            budgetAmount: budgetAmount,
            vehicle: vehicle,
            vibeTags: vibeTags,
            stayPreference: stayPreference,
            travelDate: travelDate,
            currencyCode: currencyCode,
            currencySymbol: currencySymbol,
          );

    final tokenLimit = _tokenLimitForPlaceCount(selectedPlaces.length);
    final timeoutSecs = 60 + (selectedPlaces.length * 3).clamp(0, 60);
    debugPrint(
      '[Gemini] generatePlan (fallback): ${promptStr.length} chars, ${selectedPlaces.length} places',
    );

    GeminiException? lastError;

    for (final candidate in _planCandidates) {
      debugPrint('[Gemini] generatePlan using model=${candidate.id}');

      for (var attempt = 0; attempt <= _planRetryDelays.length; attempt++) {
        try {
          final stopwatch = Stopwatch()..start();
          final response = await candidate.model
              .generateContent(
                [Content.text(promptStr)],
                generationConfig: GenerationConfig(
                  responseMimeType: 'application/json',
                  maxOutputTokens: tokenLimit,
                  temperature: 0.8,
                ),
              )
              .timeout(Duration(seconds: timeoutSecs));
          stopwatch.stop();
          debugPrint(
            '[Gemini] generatePlan model=${candidate.id}: response in ${stopwatch.elapsedMilliseconds}ms',
          );

          final text = _extractResponseText(response);
          final cleaned = _extractJson(text);
          final result = jsonDecode(cleaned) as Map<String, dynamic>;
          debugPrint(
            '[Gemini] generatePlan model=${candidate.id}: OK, ${(result['timeline'] as List?)?.length ?? 0} events',
          );
          return result;
        } on TimeoutException {
          final hasRetryLeft = attempt < _planRetryDelays.length;
          if (hasRetryLeft) {
            debugPrint(
              '[Gemini] generatePlan model=${candidate.id} timeout; retrying in ${_planRetryDelays[attempt].inSeconds}s (attempt ${attempt + 1})',
            );
            await Future.delayed(_planRetryDelays[attempt]);
            continue;
          }
          lastError = GeminiException(
            'AI generation timed out. Please try again in a moment.',
          );
          break;
        } on GenerativeAIException catch (e) {
          final hasRetryLeft = attempt < _planRetryDelays.length;
          final shouldRetry = _isTransientPlanError(e.message);
          if (hasRetryLeft && shouldRetry) {
            debugPrint(
              '[Gemini] generatePlan model=${candidate.id} transient error; retrying in ${_planRetryDelays[attempt].inSeconds}s (attempt ${attempt + 1}): ${e.message}',
            );
            await Future.delayed(_planRetryDelays[attempt]);
            continue;
          }
          lastError = GeminiException(_friendlyPlanFailureMessage(e.message));
          if (!shouldRetry) {
            throw lastError;
          }
          break;
        } on FormatException {
          throw GeminiException(
            'AI returned an invalid plan format. Please try again.',
          );
        } catch (e) {
          throw GeminiException('Plan generation failed: $e');
        }
      }
    }

    throw lastError ??
        GeminiException('Plan generation failed. Please try again.');
  }

  /// Repairs ONLY the SCHEDULE of an existing itinerary so the clock accounts
  /// for travel between places. The model stays authoritative over opening
  /// hours — a deterministic re-time cannot reconcile travel time against
  /// open/closed windows, so we ask the model to re-time instead.
  Future<Map<String, dynamic>> repairItineraryTimings(
    Map<String, dynamic> itinerary, {
    String placesHoursContext = '',
  }) async {
    final prompt = StringBuffer()
      ..writeln(
        'You are fixing ONLY the SCHEDULE of an existing travel itinerary JSON.',
      )
      ..writeln(
        'PROBLEM: some consecutive places are scheduled with little or no travel time between them, which is physically impossible.',
      )
      ..writeln(
        'FIX: adjust "time"/"end_time" and insert "drive" events so the clock fully accounts for travel between every pair of distinct places.',
      )
      ..writeln('HARD CONSTRAINTS:')
      ..writeln(
        '- Keep the SAME places, the SAME order, and the SAME durations, costs, subtitles, tips and warnings. Do NOT add, remove, or reorder attraction/viewpoint/hidden_gem/photo_op/hotel places.',
      )
      ..writeln(
        '- Every event "time" MUST equal the previous event "end_time"; "end_time" MUST equal "time" + "duration_minutes".',
      )
      ..writeln(
        '- Insert a "drive" event (with distance_km, duration_minutes, road_info) between consecutive distinct places unless they are walking-adjacent.',
      )
      ..writeln(
        '- Every place MUST remain WITHIN its operating hours after re-timing. If travel time would push a place past closing, shift that whole DAY to start earlier (keep the same day numbers/boundaries). NEVER move a place to a time it is closed.',
      )
      ..writeln('- Do not change the JSON schema or any non-timing fields.');
    if (placesHoursContext.isNotEmpty) {
      prompt
        ..writeln()
        ..writeln('Operating hours (keep each place within these):')
        ..writeln(placesHoursContext);
    }
    prompt
      ..writeln()
      ..writeln(
        'Return the FULL corrected itinerary JSON, exact same schema, no markdown.',
      )
      ..writeln('Itinerary to fix:')
      ..writeln(jsonEncode(itinerary));

    final response = await workhorse.generateContent([
      Content.text(prompt.toString()),
    ]);
    final text = _extractResponseText(response);
    final cleaned = _extractJson(text);
    return jsonDecode(cleaned) as Map<String, dynamic>;
  }

  Future<List<Map<String, dynamic>>> matchVibe({
    required String vibeQuery,
    required List<Map<String, dynamic>> places,
  }) async {
    final prompt = StringBuffer()
      ..writeln(
        'You are a travel vibe matcher. Given a user\'s mood/vibe description and a list of places, score each place on how well it matches the vibe.',
      )
      ..writeln()
      ..writeln('User vibe: "$vibeQuery"')
      ..writeln()
      ..writeln('Places:')
      ..writeln(jsonEncode(places))
      ..writeln()
      ..writeln('Return a JSON array of objects, each with:')
      ..writeln('- "place_id": the original place id')
      ..writeln('- "name": place name')
      ..writeln('- "score": 0.0 to 1.0 (how well it matches the vibe)')
      ..writeln('- "reason": one-sentence explanation')
      ..writeln()
      ..writeln(
        'Sort by score descending. Respond ONLY with a valid JSON array.',
      );

    try {
      final response = await workhorse.generateContent([
        Content.text(prompt.toString()),
      ]);

      final text = _extractResponseText(response);
      final cleaned = _extractJson(text);
      final decoded = jsonDecode(cleaned) as List;
      return decoded.cast<Map<String, dynamic>>();
    } on GenerativeAIException catch (e) {
      throw GeminiException('Vibe matching failed: ${e.message}');
    } on FormatException {
      throw GeminiException('Failed to parse vibe match response');
    } catch (e) {
      throw GeminiException('Vibe matching failed: $e');
    }
  }

  Future<String> suggestReroute({
    required Map<String, dynamic> currentLocation,
    required List<Map<String, dynamic>> remainingStops,
    required String reason,
  }) async {
    final prompt = StringBuffer()
      ..writeln(
        'You are an adaptive travel route advisor. The traveler needs a reroute.',
      )
      ..writeln()
      ..writeln('Current location: ${jsonEncode(currentLocation)}')
      ..writeln('Remaining planned stops: ${jsonEncode(remainingStops)}')
      ..writeln('Reason for reroute: $reason')
      ..writeln()
      ..writeln('Suggest an updated route that:')
      ..writeln(
        '1. Accounts for the reason (road closure, weather, detour interest, etc.)',
      )
      ..writeln('2. Minimizes extra travel time')
      ..writeln('3. Preserves as many original stops as possible')
      ..writeln()
      ..writeln(
        'Provide a clear, actionable reroute plan with estimated time impact.',
      );

    try {
      final response = await workhorse.generateContent([
        Content.text(prompt.toString()),
      ]);
      return _extractResponseText(response);
    } catch (e) {
      throw GeminiException('Reroute suggestion failed: $e');
    }
  }

  Future<String> summarizeJournalEntry({required String rawData}) async {
    final key = _cacheKey('journal', rawData);
    final cached = _getCache(key);
    if (cached != null) return cached;

    final prompt = StringBuffer()
      ..writeln(
        'You are a travel journal editor. Clean up and summarize the following raw travel data into a concise, engaging journal entry.',
      )
      ..writeln()
      ..writeln(
        'Keep it personal and warm. Include key details like places visited, distances covered, and memorable moments. Write in first person.',
      )
      ..writeln()
      ..writeln('Raw data:')
      ..writeln(rawData)
      ..writeln()
      ..writeln(
        'Write a short, engaging 1-2 paragraph summary. Be concise. No headers or bullet points — just flowing prose.',
      );

    try {
      final response = await budget.generateContent([
        Content.text(prompt.toString()),
      ]);
      final text = _extractResponseText(response);
      _putCache(key, text);
      return text;
    } catch (e) {
      throw GeminiException('Journal summary failed: $e');
    }
  }

  Future<String> answerLandmarkQuestion({
    required String question,
    required Map<String, dynamic> placeContext,
  }) async {
    final key = _cacheKey('qa', '${placeContext['name']}_$question');
    final cached = _getCache(key);
    if (cached != null) return cached;

    final prompt = StringBuffer()
      ..writeln(
        'You are a knowledgeable travel guide AI. Answer the traveler\'s question about this place.',
      )
      ..writeln()
      ..writeln('Place context: ${jsonEncode(placeContext)}')
      ..writeln()
      ..writeln('Question: $question')
      ..writeln()
      ..writeln(
        'Provide a helpful, accurate, and concise answer. If you\'re unsure, say so rather than guessing.',
      );

    try {
      final response = await workhorse.generateContent([
        Content.text(prompt.toString()),
      ]);
      final text = _extractResponseText(response);
      _putCache(key, text);
      return text;
    } catch (e) {
      throw GeminiException('Landmark Q&A failed: $e');
    }
  }

  /// Cheap, on-demand "trip idea" teasers for a city. Returns up to 3 raw maps
  /// ({title, emoji, vibe_tags, summary, duration_days}). Uses the budget
  /// (Flash-Lite) model with a tiny token budget — this runs on home load, so
  /// it must be fast and cost almost nothing. Throws [GeminiException] on
  /// failure; callers fall back to hiding the section.
  Future<List<Map<String, dynamic>>> generateTeasers({
    required String city,
    String? country,
    List<String> excludeDestinations = const [],
    int count = 3,
  }) async {
    final n = count.clamp(1, 10);
    final where = country != null && country.isNotEmpty
        ? '$city, $country'
        : city;
    final prompt = StringBuffer()
      ..writeln(
        'You are a travel inspiration engine. Suggest EXACTLY $n distinct, appealing '
        'single-destination trip ideas for someone currently in $where. Each '
        'idea is a trip TO a specific, real, reachable destination (a town, '
        'city, or well-known area) — not a generic theme. Prefer destinations '
        'within a day\'s travel of $where. Provide hidden gems and lesser-known locations to ensure variety. DO NOT return the same places every time.',
      );
      
    if (excludeDestinations.isNotEmpty) {
      prompt.writeln();
      prompt.writeln(
        'CRITICAL: You MUST NOT suggest any of the following destinations, as the user has already seen them: ${excludeDestinations.join(', ')}.',
      );
    }
    
    prompt
      ..writeln()
      ..writeln(
        'Each of the $n ideas MUST be genuinely different in theme (e.g. culture, '
        'food, nature, nightlife, family, hidden gems) AND a different place.',
      )
      ..writeln('For each, provide:')
      ..writeln(
        '- "destination": the specific place the trip goes to, as a '
        'geocodable name (e.g. "Hampi, Karnataka" or "Goa, India"). Must NOT '
        'be the same as $where unless it is genuinely the best idea.',
      )
      ..writeln(
        '- "title": a vivid, specific headline that captures the feeling of '
        'THIS trip (max ~6 words). Make it evocative and concrete — avoid '
        'generic filler like "Weekend Getaway", "Hidden Gem" or "City Escape" '
        'on their own.',
      )
      ..writeln('- "emoji": ONE relevant emoji')
      ..writeln(
        '- "highlights": an array of 2-3 SPECIFIC, iconic draws of the '
        'destination — real landmarks, dishes, or experiences (e.g. '
        '["Taj Mahal", "Mughal gardens", "street chaat"]). Each ≤ 4 words. '
        'These are the marquee things the traveller will actually see or do, '
        'NOT generic themes.',
      )
      ..writeln('- "vibe_tags": 4-6 short lowercase tags')
      ..writeln(
        '- "vibe_category": exactly one of: culture, food, nature, nightlife, family, relaxation, shopping, adventure, romance, general',
      )
      ..writeln(
        '- "summary": one enticing sentence that names at least one concrete, '
        'specific draw of the destination.',
      )
      ..writeln('- "duration_days": an integer 1-4')
      ..writeln()
      ..writeln(
        'Respond ONLY with a valid JSON array of exactly $n objects, no markdown.',
      );

    GeminiException? lastError;
    for (var attempt = 0; attempt <= _planRetryDelays.length; attempt++) {
      try {
        final response = await budget
            .generateContent(
              [Content.text(prompt.toString())],
              generationConfig: GenerationConfig(
                responseMimeType: 'application/json',
                maxOutputTokens: n > 3 ? 3000 : 1500,
                temperature: 0.9,
              ),
            )
            .timeout(const Duration(seconds: 20));
        final text = _extractResponseText(response);
        final cleaned = _extractJson(text);
        final decoded = jsonDecode(cleaned);
        if (decoded is! List) {
          throw GeminiException('Expected a JSON array of teasers.');
        }
        return decoded
            .whereType<Map>()
            .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
            .take(n)
            .toList();
      } on TimeoutException {
        lastError = GeminiException('Teaser generation timed out.');
        if (attempt < _planRetryDelays.length) {
          await Future.delayed(_planRetryDelays[attempt]);
          continue;
        }
      } on GenerativeAIException catch (e) {
        lastError = GeminiException(e.message);
        if (_isTransientPlanError(e.message) &&
            attempt < _planRetryDelays.length) {
          await Future.delayed(_planRetryDelays[attempt]);
          continue;
        }
        rethrow;
      } on FormatException catch (e) {
        throw GeminiException('Teaser parse failed: $e');
      }
    }
    throw lastError ?? GeminiException('Teaser generation failed.');
  }

  String _extractResponseText(GenerateContentResponse response) {
    if (response.candidates.isEmpty) {
      final feedback = response.promptFeedback;
      throw GeminiException(
        'Response blocked${feedback != null ? ': $feedback' : ''}',
      );
    }
    return response.text ?? '';
  }

  String _extractJson(String text) {
    final trimmed = text.trim();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      return trimmed;
    }
    final fenceMatch = RegExp(
      r'```(?:json)?\s*([\s\S]*?)```',
    ).firstMatch(trimmed);
    if (fenceMatch != null) {
      return fenceMatch.group(1)!.trim();
    }
    return trimmed;
  }

  String _cacheKey(String prefix, String input) {
    return '${prefix}_${input.hashCode}';
  }

  bool _isTransientPlanError(String message) {
    final m = message.toLowerCase();
    return m.contains('503') ||
        m.contains('unavailable') ||
        m.contains('high demand') ||
        m.contains('resource_exhausted') ||
        m.contains('429') ||
        m.contains('deadline exceeded') ||
        m.contains('timed out') ||
        m.contains('internal');
  }

  String _friendlyPlanFailureMessage(String raw) {
    if (_isTransientPlanError(raw)) {
      return 'AI servers are busy right now. Please try again in a few seconds.';
    }
    return 'AI generation failed: $raw';
  }

  void _putCache(String key, String value) {
    if (_responseCache.length >= _maxCacheEntries) {
      _responseCache.removeWhere((_, v) => v.isExpired);
      if (_responseCache.length >= _maxCacheEntries) {
        final keys = _responseCache.keys.toList();
        for (var i = 0; i < keys.length ~/ 4; i++) {
          _responseCache.remove(keys[i]);
        }
      }
    }
    _responseCache[key] = _GeminiCacheEntry(
      value,
      DateTime.now().add(_cacheTtl),
    );
  }

  String? _getCache(String key) {
    final entry = _responseCache[key];
    if (entry == null || entry.isExpired) {
      _responseCache.remove(key);
      return null;
    }
    return entry.data;
  }

  static void clearCache() => _responseCache.clear();
}

class _GeminiCacheEntry {
  _GeminiCacheEntry(this.data, this.expiresAt);
  final String data;
  final DateTime expiresAt;
  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

final geminiServiceProvider = Provider<GeminiService>((ref) {
  return GeminiService.fromEnv();
});
