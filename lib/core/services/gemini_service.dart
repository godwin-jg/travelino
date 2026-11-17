// coverage:ignore-file

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:http/http.dart' as http;

import 'api_proxy.dart';

class GeminiException implements Exception {
  GeminiException(
    this.message, {
    this.isTimeout = false,
    this.isTruncated = false,
    this.isQuotaExceeded = false,
    this.isProxyRefusal = false,
  });

  /// An error the API proxy reported ([ApiProxyException]): its user-facing
  /// message. Everything but an upstream failure (`upstream_error`) is a
  /// refusal that no retry can get past.
  factory GeminiException.fromProxy(ApiProxyException e) => GeminiException(
        e.message,
        isQuotaExceeded: e is ApiQuotaExceededException,
        isProxyRefusal: !e.isTransient,
      );

  final String message;

  /// The request was abandoned client-side after a timeout. The server may
  /// still be generating (and billing) it, so callers must not immediately
  /// re-issue the same request.
  final bool isTimeout;

  /// The model stopped at maxOutputTokens: the output is incomplete.
  final bool isTruncated;

  /// The API proxy's daily AI quota is used up. Any retry (another model,
  /// the non-streaming fallback) hits the same quota, so callers must not
  /// retry; [message] says when it resets.
  final bool isQuotaExceeded;

  /// The API proxy refused the request (daily quota, signed out, quota store
  /// or server key unavailable, invalid request). Retrying cannot succeed,
  /// so callers must not.
  final bool isProxyRefusal;

  // Plain message: UI surfaces show `error.toString()` directly.
  @override
  String toString() => message;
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

/// Default for landmark Q&A, vibe matching and reroute advice when
/// MODEL_WORKHORSE is unset. A GA (non-preview) id so shipped builds do not
/// break when a preview model is retired.
const String kDefaultWorkhorseModel = 'gemini-2.5-flash';

/// Logical model names the API proxy maps to real model ids (function
/// secrets AI_MODEL_PLAN, AI_MODEL_PLAN_BACKUP, AI_MODEL_EXPERT,
/// AI_MODEL_WORKHORSE, AI_MODEL_BUDGET), so ids change without an app update.
const String kProxyPlanModel = 'plan';
const String kProxyPlanBackupModel = 'plan_backup';
const String kProxyExpertModel = 'expert';
const String kProxyWorkhorseModel = 'workhorse';
const String kProxyBudgetModel = 'budget';

/// API key handed to the SDK in proxy mode. Never sent:
/// [ProxyGenerativeHttpClient] removes the header and adds the user's auth.
const String kProxyPlaceholderApiKey = 'proxy';

/// Shown when one plan generation (all attempts together) ran past the
/// caller's deadline.
const String kPlanDeadlineMessage =
    'Planning took too long, so it was stopped. Please try again in a moment.';

const _weekdayNames = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

class GeminiService {
  GeminiService({
    required this.expert,
    required this.workhorse,
    required this.budget,
    required this.planModelId,
    required this.planBackupModelId,
    GenerativeModel? plan,
    GenerativeModel? planBackup,
    this.viaProxy = false,
  }) : plan = plan ?? workhorse,
       planBackup = planBackup ?? plan ?? workhorse;

  /// Proxy mode (always in release builds), else direct mode with the key
  /// and model ids from `.env.direct` (debug builds run with
  /// `--dart-define-from-file=.env.direct` and `API_MODE=direct`).
  factory GeminiService.fromEnv() {
    if (ApiProxy.enabled) return GeminiService.proxied();
    String setting(String name, String fallback) {
      final value = ApiProxy.directSetting(name);
      return value.isEmpty ? fallback : value;
    }

    final apiKey = ApiProxy.directKey('GEMINI_API_KEY');
    final planModelId = setting('MODEL_PLAN', kDefaultPlanModel);
    final planBackupModelId =
        setting('MODEL_PLAN_BACKUP', kDefaultPlanBackupModel);
    final workhorseModel = setting('MODEL_WORKHORSE', kDefaultWorkhorseModel);
    return GeminiService(
      expert: GenerativeModel(
        model: setting('MODEL_EXPERT', planModelId),
        apiKey: apiKey,
      ),
      workhorse: GenerativeModel(model: workhorseModel, apiKey: apiKey),
      budget: GenerativeModel(
        model: setting('MODEL_BUDGET', planBackupModelId),
        apiKey: apiKey,
      ),
      planModelId: planModelId,
      planBackupModelId: planBackupModelId,
      plan: GenerativeModel(model: planModelId, apiKey: apiKey),
      planBackup: GenerativeModel(model: planBackupModelId, apiKey: apiKey),
    );
  }

  /// Every model goes through the API proxy under its logical name (the
  /// proxy picks the real model id and holds the key). [httpClient]
  /// defaults to a [ProxyGenerativeHttpClient] shared by all models.
  factory GeminiService.proxied({http.Client? httpClient}) {
    final client = httpClient ?? ProxyGenerativeHttpClient();
    GenerativeModel model(String name) => GenerativeModel(
          model: name,
          apiKey: kProxyPlaceholderApiKey,
          httpClient: client,
        );
    return GeminiService(
      expert: model(kProxyExpertModel),
      workhorse: model(kProxyWorkhorseModel),
      budget: model(kProxyBudgetModel),
      planModelId: kProxyPlanModel,
      planBackupModelId: kProxyPlanBackupModel,
      plan: model(kProxyPlanModel),
      planBackup: model(kProxyPlanBackupModel),
      viaProxy: true,
    );
  }

  /// Requests go through the API proxy: each request is bounded by the Edge
  /// Function limits ([ApiProxy.maxStreamDuration], and
  /// [ApiProxy.maxResponseStart] for a non-streaming plan).
  final bool viaProxy;

  /// The overall limit for one plan generation whose direct-mode limit is
  /// [deadline]: through the proxy at most AI_PROXY_MAX_STREAM_SECONDS
  /// (default 140 s, under the Free plan's 150 s wall clock; 380 on a paid
  /// plan), so the stream ends before the Edge Function is stopped.
  Duration planDeadline(Duration deadline) =>
      viaProxy ? ApiProxy.capPlanDeadline(deadline) : deadline;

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

  /// Backoff before each retry. Its length is the retry cap (2) for one
  /// logical request, across both plan models. A client-side timeout is
  /// retried at most once: the abandoned request is still generated, and
  /// billed, server-side.
  static const _planRetryDelays = [Duration(seconds: 1), Duration(seconds: 3)];

  /// Thinking tokens count toward maxOutputTokens on 2.5/3 Flash, and
  /// google_generative_ai 0.4.7 cannot set a thinking budget, so every output
  /// cap leaves this much room for reasoning on top of the visible output.
  /// Billing is per generated token, so unused headroom costs nothing.
  static const _planThinkingHeadroom = 8192;
  static const _answerThinkingHeadroom = 2048;
  static const _maxPlanOutputTokens = 65536;

  /// A stream that has started producing text and then goes quiet this long
  /// has stalled.
  static const _streamIdleTimeout = Duration(seconds: 30);

  /// Total budget for short, non-plan calls (Q&A, vibe match, reroute).
  static const _assistTimeout = Duration(seconds: 45);
  static const _repairTimeout = Duration(seconds: 45);

  /// A plan attempt is not started with less time than this left before the
  /// caller's deadline: it could not finish, but would still be billed. At
  /// least the shortest first-chunk timeout ([_firstChunkTimeout], 45 s and
  /// up) plus time to stream the plan.
  static const _minPlanAttemptTime = Duration(seconds: 60);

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

  /// Streams a replanned itinerary as raw JSON text chunks. [currentDay] is
  /// the 1-based itinerary day the traveller is on right now. Past
  /// [deadline] no further attempt or chunk is awaited.
  Stream<String> replanStream({
    required Map<String, dynamic> existingItinerary,
    required List<Map<String, dynamic>> remainingPlaces,
    required double currentLat,
    required double currentLng,
    required DateTime currentTime,
    int currentDay = 1,
    DateTime? deadline,
  }) async* {
    final promptStr = _buildReplanPrompt(
      existingItinerary: existingItinerary,
      remainingPlaces: remainingPlaces,
      currentLat: currentLat,
      currentLng: currentLng,
      currentTime: currentTime,
      currentDay: currentDay,
    );

    var lastDay = currentDay;
    final timeline = existingItinerary['timeline'];
    if (timeline is List) {
      for (final e in timeline.whereType<Map>()) {
        final raw = e['day'];
        final day = raw is num ? raw.toInt() : int.tryParse('$raw') ?? 0;
        if (day > lastDay) lastDay = day;
      }
    }
    final tokenLimit = _planTokenLimit(
      placeCount: remainingPlaces.length,
      days: lastDay - currentDay + 1,
    );

    debugPrint(
      '[Gemini] replanStream: ${promptStr.length} chars, ${remainingPlaces.length} places, day=$currentDay/$lastDay, tokenLimit=$tokenLimit',
    );

    yield* _streamPlanJson(
      label: 'replanStream',
      prompt: promptStr,
      tokenLimit: tokenLimit,
      firstChunkTimeout: _firstChunkTimeout(remainingPlaces.length),
      temperature: 0.7,
      deadline: deadline,
    );
  }

  /// Streams one JSON plan response as text chunks.
  ///
  /// Retries (rotating between the primary and backup plan model) happen
  /// only BEFORE any text was emitted, so a consumer never receives two
  /// responses glued together. Once text was emitted, any failure is thrown
  /// and the consumer must discard what it buffered. Throws a
  /// [GeminiException] with `isTruncated` when the model stopped at
  /// maxOutputTokens, so a cut-off plan is never mistaken for a full one.
  /// Transient server and network errors before the first chunk fail over
  /// to the next model. Past [deadline] it throws an `isTimeout`
  /// [GeminiException] ([kPlanDeadlineMessage]).
  Stream<String> _streamPlanJson({
    required String label,
    required String prompt,
    required int tokenLimit,
    required Duration firstChunkTimeout,
    required double temperature,
    DateTime? deadline,
  }) async* {
    final candidates = _planCandidates;
    var timedOut = false;

    for (var attempt = 0; ; attempt++) {
      final candidate = candidates[attempt % candidates.length];
      final canRetry = attempt < _planRetryDelays.length;
      _throwIfPastDeadline(deadline, margin: _minPlanAttemptTime);
      // One proxied request must end within the Edge Function wall clock.
      final requestDeadline = _requestDeadline(deadline);
      debugPrint('[Gemini] $label using model=${candidate.id}');

      final chunks = StreamIterator(
        candidate.model.generateContentStream(
          [Content.text(prompt)],
          generationConfig: GenerationConfig(
            responseMimeType: 'application/json',
            maxOutputTokens: tokenLimit,
            temperature: temperature,
          ),
        ),
      );
      var emittedAnyChunk = false;
      try {
        FinishReason? finishReason;
        // Thinking models send nothing until they finish reasoning, so the
        // first chunk gets a longer allowance than the gaps between chunks.
        while (await chunks.moveNext().timeout(
          _capToDeadline(
            emittedAnyChunk ? _streamIdleTimeout : firstChunkTimeout,
            requestDeadline,
          ),
        )) {
          final chunk = chunks.current;
          finishReason =
              chunk.candidates.firstOrNull?.finishReason ?? finishReason;
          final text = chunk.text;
          if (text != null && text.isNotEmpty) {
            emittedAnyChunk = true;
            yield text;
          }
        }
        _throwIfUnfinished(finishReason);
        return;
      } on GeminiException {
        rethrow;
      } on ApiProxyException catch (e) {
        // A refusal (quota, signed out, quota store or key unavailable)
        // hits the backup model too; only an upstream failure is retried.
        if (!e.isTransient || emittedAnyChunk || !canRetry) {
          throw GeminiException.fromProxy(e);
        }
        debugPrint(
          '[Gemini] $label model=${candidate.id} proxy upstream error before first chunk',
        );
      } on TimeoutException {
        _throwIfPastDeadline(deadline);
        if (emittedAnyChunk || timedOut || !canRetry) {
          throw GeminiException(
            emittedAnyChunk
                ? 'The AI stopped responding mid-plan. Please try again.'
                : 'AI generation timed out. Please try again in a moment.',
            isTimeout: true,
          );
        }
        timedOut = true;
        debugPrint(
          '[Gemini] $label model=${candidate.id} timed out before first chunk',
        );
      } on GenerativeAIException catch (e) {
        if (emittedAnyChunk || !canRetry || !_isTransientPlanError(e.message)) {
          throw GeminiException(_friendlyPlanFailureMessage(e.message));
        }
        debugPrint(
          '[Gemini] $label model=${candidate.id} transient error: ${e.message}',
        );
      } on GenerativeAISdkException catch (e) {
        if (_isThinkingExhausted(e)) {
          // Same as MAX_TOKENS: the caller's fallback gets a larger cap.
          throw GeminiException(_cutOffMessage('plan'), isTruncated: true);
        }
        throw GeminiException('AI generation failed: ${e.message}');
      } catch (e) {
        final network = _isTransientNetworkError(e);
        if (emittedAnyChunk || !canRetry || !network) {
          throw GeminiException(
            network
                ? 'The connection to the AI was lost. Check your connection and try again.'
                : 'AI generation failed: $e',
          );
        }
        debugPrint(
          '[Gemini] $label model=${candidate.id} network error before first chunk: $e',
        );
      } finally {
        // Releases the response if we bailed out early (timeout, error, or
        // the consumer cancelled). The SDK closes the connection when its
        // next chunk arrives; a timed-out attempt is never read again.
        chunks.cancel().ignore();
      }

      debugPrint(
        '[Gemini] $label retrying in ${_planRetryDelays[attempt].inSeconds}s (attempt ${attempt + 2})',
      );
      await Future.delayed(_planRetryDelays[attempt]);
    }
  }

  /// Throws when a response did not end naturally — MAX_TOKENS means the JSON
  /// was cut off. Safety/recitation blocks already throw from `text`. [task]
  /// names what was being generated in the user-facing message.
  void _throwIfUnfinished(FinishReason? reason, {String task = 'plan'}) {
    if (reason == FinishReason.maxTokens) {
      throw GeminiException(_cutOffMessage(task), isTruncated: true);
    }
    if (reason == FinishReason.other) {
      throw GeminiException(
        'The AI could not finish this $task. Please try again.',
      );
    }
  }

  static String _cutOffMessage(String task) =>
      'The AI response was cut off before the $task was complete. Please try again.';

  /// google_generative_ai 0.4.7 cannot parse a candidate whose content has
  /// no parts, which is what a thinking model returns when its reasoning
  /// used up the whole output cap. That is a MAX_TOKENS cut-off.
  static bool _isThinkingExhausted(GenerativeAISdkException e) =>
      e.message.startsWith('Unhandled format for Content');

  /// Dropped connections, socket/DNS and TLS failures: worth another attempt
  /// when nothing was received yet. package:http's ClientException wraps
  /// e.g. "Connection closed before full header was received".
  static bool _isTransientNetworkError(Object e) =>
      e is SocketException ||
      e is HttpException ||
      e is TlsException ||
      e is http.ClientException;

  /// [deadline], or in proxy mode no later than [ApiProxy.maxStreamDuration]
  /// from now: the Edge Function ends a request at its wall clock.
  DateTime? _requestDeadline(DateTime? deadline) {
    if (!viaProxy) return deadline;
    final cap = DateTime.now().add(ApiProxy.maxStreamDuration);
    return deadline == null || cap.isBefore(deadline) ? cap : deadline;
  }

  /// A non-streaming response only starts once generation is done; through
  /// the proxy it must start within [ApiProxy.maxResponseStart].
  Duration _unstreamedTimeout(Duration timeout) =>
      viaProxy && timeout > ApiProxy.maxResponseStart
          ? ApiProxy.maxResponseStart
          : timeout;

  /// [timeout], shortened so it ends no later than [deadline].
  static Duration _capToDeadline(Duration timeout, DateTime? deadline) {
    if (deadline == null) return timeout;
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) return Duration.zero;
    return remaining < timeout ? remaining : timeout;
  }

  /// Throws [kPlanDeadlineMessage] once less than [margin] is left before
  /// [deadline].
  static void _throwIfPastDeadline(
    DateTime? deadline, {
    Duration margin = Duration.zero,
  }) {
    if (deadline == null) return;
    if (deadline.difference(DateTime.now()) <= margin) {
      throw GeminiException(kPlanDeadlineMessage, isTimeout: true);
    }
  }

  static Duration _firstChunkTimeout(int placeCount) =>
      Duration(seconds: 45 + placeCount.clamp(0, 45));

  /// Total time allowed for a non-streaming plan response of [tokenLimit].
  static Duration _planResponseTimeout(int tokenLimit) =>
      Duration(seconds: (30 + tokenLimit ~/ 150).clamp(60, 240));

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
      final dayName = _weekdayNames[travelDate.weekday - 1];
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
    // Opening hours are deliberately NOT sent (fetching them costs a paid
    // Place Details call per place); the model uses its own knowledge.
    prompt.writeln(
      '  - SCHEDULE AWARENESS: Opening hours are not provided. Use your knowledge of each selected place\'s typical opening hours for the scheduled day of the week, and schedule visits inside them. '
      'If you are unsure of a place\'s hours, schedule it during normal daytime hours and do not state specific hours as fact. '
      'If a place is likely closed on the day of travel, or during the only available time window, you MUST still include the place in the timeline, but add a clear warning to the "subtitle" or "tip" field that it may be closed at this time and hours should be checked locally.',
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
      'Selected places (place_id|name|lat|lng|category|rating|review_count|fame):',
    );
    prompt.writeln(
      '("fame" is given for places without a rating: must_visit = a famous '
      'landmark, treat it like a top-rated place; notable = well known; '
      'local = little known. An empty rating is not a bad rating.)',
    );
    for (final p in selectedPlaces) {
      final placeId = p['place_id'] ?? '';
      final name = p['name'] ?? '';
      final lat = p['lat'];
      final lng = p['lng'];
      final category = p['category'] ?? '';
      final rating = p['rating'] != null ? p['rating'].toString() : '';
      final reviews = p['review_count'] != null
          ? p['review_count'].toString()
          : '';
      final fame = p['fame']?.toString() ?? '';
      prompt.writeln(
          '$placeId|$name|$lat|$lng|$category|$rating|$reviews|$fame');
    }

    if (vehicle != null) {
      prompt.writeln(
        'Vehicle: ${vehicle['name']} (${vehicle['mileage_km_per_liter']} km/l)',
      );
    }
  }

  /// Lets plan application resolve each visit back to the place it was
  /// generated from (place_id, coordinates, photo) even when the model
  /// renames it. Ids it echoes are only trusted when they match a known place.
  static const _placeIdRule =
      'PLACE IDS (mandatory): every timeline event has a "place_id". For every '
      'attraction, viewpoint, hidden_gem, photo_op, hotel or meal/snack event '
      'that visits one of the provided places, copy that place\'s place_id '
      'EXACTLY as given (including ids that start with "existing_") and use '
      'that place\'s lat/lng. Never invent or alter a place_id. Use null for '
      'every other event (drives, fuel, rest breaks, depart/arrive, and meals '
      'or hotels at places that are not in the list).';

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
    prompt.writeln(_placeIdRule);
    prompt.writeln('Respond ONLY with valid JSON, no markdown fences.');
    prompt.writeln(
      'JSON schema: {"route_label":"string","route_summary":"string","total_distance_km":0,"total_driving_hours":0,"total_trip_hours":0,"fuel_cost_estimate":null,"total_cost_estimate":0,"recommended_days":1,"timeline":[{"day":1,"time":"HH:MM","end_time":"HH:MM","title":"string","subtitle":"string","type":"depart|drive|breakfast|lunch|dinner|snack|fuel|rest_break|attraction|viewpoint|hidden_gem|photo_op|hotel|arrive","duration_minutes":0,"distance_km":null,"cost_estimate":null,"place_id":null,"lat":null,"lng":null,"road_info":null,"tip":null,"is_hidden_gem":false}],"budget_breakdown":{"fuel":null,"food":0,"entry_fees":0,"tolls":0,"total":0},"pros_cons":{"pros":["str"],"cons":["str"]},"warnings":["str"],"pro_tips":["str"]}',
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
    required int currentDay,
  }) {
    String two(int v) => v.toString().padLeft(2, '0');
    final currentTimeStr = '${two(currentTime.hour)}:${two(currentTime.minute)}';
    final currentDateStr =
        '${_weekdayNames[currentTime.weekday - 1]} ${currentTime.year}-${two(currentTime.month)}-${two(currentTime.day)}';

    final prompt = StringBuffer()
      ..writeln('You are an elite, state-aware AI travel coordinator.')
      ..writeln(
        'The user is currently on an active trip and needs to adjust their itinerary dynamically.',
      )
      ..writeln()
      ..writeln('CURRENT STATE:')
      ..writeln('- Current Date: $currentDateStr')
      ..writeln('- Current Time: $currentTimeStr (local)')
      ..writeln(
        '- Current Trip Day: $currentDay (itinerary events carry a "day" number; today is day $currentDay)',
      )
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
        '2. Drop every event with "day" lower than $currentDay, and every day-$currentDay event whose "end_time" is at or before $currentTimeStr. Events on later days (day > $currentDay) are still in the future whatever their clock time — keep them.',
      )
      ..writeln(
        '3. Shift the upcoming day-$currentDay events forward so the very next event starts near $currentTimeStr. Keep the original "day" numbers (today stays day $currentDay); only re-time later days if today\'s changes spill over.',
      )
      ..writeln(
        '4. If the new times conflict with a remaining place\'s opening hours ("opening_hours" when provided, otherwise its typical hours), or if daylight runs out, drop the lowest-priority place (lowest review_count/rating; a place with no rating is not low priority by default, judge it by how well known it is) so the schedule remains realistic.',
      )
      ..writeln(
        '5. Ensure the sequence of places mostly respects the original logic, unless rerouting from the current location drastically saves time.',
      )
      ..writeln(
        '6. Keep the existing hotel/stay events intact unless they must be shifted later into the evening.',
      )
      ..writeln(
        '7. Every timeline event has a "place_id". Keep an existing event\'s place_id unchanged. An event that visits one of the REMAINING PLACES uses that place\'s place_id EXACTLY as given (including ids that start with "existing_") and its lat/lng. Never invent or alter a place_id; use null for drives, fuel, rest breaks and anything not in the lists.',
      )
      ..writeln()
      ..writeln(
        'Output ONLY valid JSON without markdown wrapping (no ```json).',
      );

    return prompt.toString();
  }

  /// Output-token cap for a full itinerary, sized from what the prompt asks
  /// for: ~2 events per place (the visit + its drive leg) and ~7 logistics
  /// events per day (depart, meals, rest/fuel, hotel/arrive) at ~130 tokens
  /// each (incl. the echoed place_id), ~1500 for the summary blocks (budget,
  /// pros/cons, warnings, tips), plus thinking headroom. Too small a cap
  /// silently cuts the JSON off.
  static int _planTokenLimit({required int placeCount, int? days}) {
    final d = (days ?? 1).clamp(1, 30);
    final visible = 1500 + 130 * (2 * placeCount + 7 * d);
    return (visible + _planThinkingHeadroom).clamp(8192, _maxPlanOutputTokens);
  }

  /// Streaming plan generation — yields raw text chunks as they arrive. Past
  /// [deadline] it throws an `isTimeout` [GeminiException].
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
    DateTime? deadline,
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

    final tokenLimit = _planTokenLimit(
      placeCount: selectedPlaces.length,
      days: durationDays,
    );
    debugPrint(
      '[Gemini] generatePlanStream: ${promptStr.length} chars, ${selectedPlaces.length} places, tokenLimit=$tokenLimit',
    );

    yield* _streamPlanJson(
      label: 'generatePlanStream',
      prompt: promptStr,
      tokenLimit: tokenLimit,
      firstChunkTimeout: _firstChunkTimeout(selectedPlaces.length),
      temperature: 0.8,
      deadline: deadline,
    );
  }

  /// Non-streaming plan generation — used for very large place counts and as
  /// the fallback when streaming did not produce a complete plan.
  ///
  /// [maxRetries] (capped at 2) bounds the retries of this call; a caller that
  /// already spent attempts on a stream passes a lower value. With
  /// [expandOutputBudget] the output cap starts doubled (the previous attempt
  /// was cut off at maxOutputTokens). No attempt runs past [deadline]; it
  /// then throws an `isTimeout` [GeminiException] ([kPlanDeadlineMessage]).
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
    int? maxRetries,
    bool expandOutputBudget = false,
    DateTime? deadline,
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

    var tokenLimit = _planTokenLimit(
      placeCount: selectedPlaces.length,
      days: durationDays,
    );
    if (expandOutputBudget) {
      tokenLimit = (tokenLimit * 2).clamp(8192, _maxPlanOutputTokens);
    }
    final retries = (maxRetries ?? _planRetryDelays.length).clamp(
      0,
      _planRetryDelays.length,
    );
    debugPrint(
      '[Gemini] generatePlan: ${promptStr.length} chars, ${selectedPlaces.length} places, tokenLimit=$tokenLimit',
    );

    final candidates = _planCandidates;
    var timedOut = false;

    for (var attempt = 0; ; attempt++) {
      final candidate = candidates[attempt % candidates.length];
      final canRetry = attempt < retries;
      _throwIfPastDeadline(deadline, margin: _minPlanAttemptTime);
      final requestDeadline = _requestDeadline(deadline);
      debugPrint('[Gemini] generatePlan using model=${candidate.id}');
      try {
        final stopwatch = Stopwatch()..start();
        // Future.timeout cannot abort the SDK's HTTP request — hence at most
        // one retry after a timeout.
        final response = await candidate.model
            .generateContent(
              [Content.text(promptStr)],
              generationConfig: GenerationConfig(
                responseMimeType: 'application/json',
                maxOutputTokens: tokenLimit,
                temperature: 0.8,
              ),
            )
            .timeout(
              _capToDeadline(
                _unstreamedTimeout(_planResponseTimeout(tokenLimit)),
                requestDeadline,
              ),
            );
        stopwatch.stop();
        debugPrint(
          '[Gemini] generatePlan model=${candidate.id}: response in ${stopwatch.elapsedMilliseconds}ms',
        );

        final finishReason = response.candidates.firstOrNull?.finishReason;
        if (finishReason == FinishReason.maxTokens && canRetry) {
          tokenLimit = (tokenLimit * 2).clamp(8192, _maxPlanOutputTokens);
          debugPrint(
            '[Gemini] generatePlan model=${candidate.id} hit MAX_TOKENS; retrying with tokenLimit=$tokenLimit',
          );
          continue;
        }
        _throwIfUnfinished(finishReason);

        final text = _extractResponseText(response);
        final decoded = jsonDecode(_extractJson(text));
        if (decoded is! Map) {
          throw const FormatException('Plan is not a JSON object');
        }
        final result = decoded.map((k, v) => MapEntry(k.toString(), v));
        final timeline = result['timeline'];
        debugPrint(
          '[Gemini] generatePlan model=${candidate.id}: OK, ${timeline is List ? timeline.length : 0} events',
        );
        return result;
      } on GeminiException {
        rethrow;
      } on ApiProxyException catch (e) {
        // Same as the stream: only an upstream failure is worth a retry.
        if (!e.isTransient || !canRetry) throw GeminiException.fromProxy(e);
        debugPrint(
          '[Gemini] generatePlan model=${candidate.id} proxy upstream error',
        );
      } on TimeoutException {
        _throwIfPastDeadline(deadline);
        if (timedOut || !canRetry) {
          throw GeminiException(
            'AI generation timed out. Please try again in a moment.',
            isTimeout: true,
          );
        }
        timedOut = true;
        debugPrint('[Gemini] generatePlan model=${candidate.id} timed out');
      } on GenerativeAIException catch (e) {
        if (!canRetry || !_isTransientPlanError(e.message)) {
          throw GeminiException(_friendlyPlanFailureMessage(e.message));
        }
        debugPrint(
          '[Gemini] generatePlan model=${candidate.id} transient error: ${e.message}',
        );
      } on GenerativeAISdkException catch (e) {
        if (!_isThinkingExhausted(e)) {
          throw GeminiException('Plan generation failed: ${e.message}');
        }
        // Thinking used up the whole cap: same as MAX_TOKENS above.
        if (!canRetry) {
          throw GeminiException(_cutOffMessage('plan'), isTruncated: true);
        }
        tokenLimit = (tokenLimit * 2).clamp(8192, _maxPlanOutputTokens);
        debugPrint(
          '[Gemini] generatePlan model=${candidate.id} returned no content (thinking used the cap); retrying with tokenLimit=$tokenLimit',
        );
        continue;
      } on FormatException {
        throw GeminiException(
          'AI returned an invalid plan format. Please try again.',
        );
      } catch (e) {
        final network = _isTransientNetworkError(e);
        if (!canRetry || !network) {
          throw GeminiException(
            network
                ? 'The connection to the AI was lost. Check your connection and try again.'
                : 'Plan generation failed: $e',
          );
        }
        debugPrint(
          '[Gemini] generatePlan model=${candidate.id} network error: $e',
        );
      }

      debugPrint(
        '[Gemini] generatePlan retrying in ${_planRetryDelays[attempt].inSeconds}s (attempt ${attempt + 2})',
      );
      await Future.delayed(_planRetryDelays[attempt]);
    }
  }

  /// Repairs ONLY the SCHEDULE of an itinerary timeline so the clock accounts
  /// for travel between places, and returns the re-timed timeline. The model
  /// stays authoritative over opening hours — a deterministic re-time cannot
  /// reconcile travel time against open/closed windows.
  ///
  /// Runs on the budget (Flash-Lite) model with JSON output, an output cap and
  /// a timeout, never retried. Only the timeline is sent and returned; the
  /// caller must validate the result and keep its original on any failure.
  Future<List<Map<String, dynamic>>> repairTimelineTimings(
    List<Map<String, dynamic>> timeline,
  ) async {
    final timelineJson = jsonEncode({'timeline': timeline});
    final prompt = StringBuffer()
      ..writeln(
        'You are fixing ONLY the SCHEDULE of an existing travel itinerary timeline.',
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
        '- Every place MUST remain WITHIN its typical opening hours after re-timing. If travel time would push a place past closing, shift that whole DAY to start earlier (keep the same day numbers/boundaries). NEVER move a place to a time it is closed.',
      )
      ..writeln('- Do not change the event schema or any non-timing fields.')
      ..writeln()
      ..writeln(
        'Return ONLY {"timeline":[...]} with the FULL corrected timeline, same event schema, no markdown.',
      )
      ..writeln('Timeline to fix:')
      ..writeln(timelineJson);

    // Output is about the size of the input (plus a few drive events).
    final tokenLimit = (timelineJson.length ~/ 3 + 2048 + _answerThinkingHeadroom)
        .clamp(4096, 32768);
    final response = await budget
        .generateContent(
          [Content.text(prompt.toString())],
          generationConfig: GenerationConfig(
            responseMimeType: 'application/json',
            maxOutputTokens: tokenLimit,
            temperature: 0.2,
          ),
        )
        .timeout(_repairTimeout);
    _throwIfUnfinished(
      response.candidates.firstOrNull?.finishReason,
      task: 'schedule',
    );
    final decoded = jsonDecode(_extractJson(_extractResponseText(response)));
    final repaired = decoded is Map ? decoded['timeline'] : decoded;
    if (repaired is! List) {
      throw const FormatException('Repair returned no timeline');
    }
    return repaired
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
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
      final response = await workhorse
          .generateContent(
            [Content.text(prompt.toString())],
            generationConfig: GenerationConfig(
              responseMimeType: 'application/json',
              // ~60 visible tokens per scored place.
              maxOutputTokens:
                  (600 + 60 * places.length + _answerThinkingHeadroom).clamp(
                    2048,
                    16384,
                  ),
            ),
          )
          .timeout(_assistTimeout);
      _throwIfUnfinished(
        response.candidates.firstOrNull?.finishReason,
        task: 'vibe match',
      );

      final text = _extractResponseText(response);
      final cleaned = _extractJson(text);
      final decoded = jsonDecode(cleaned);
      if (decoded is! List) {
        throw const FormatException('Expected a JSON array');
      }
      return decoded
          .whereType<Map>()
          .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
          .toList();
    } on ApiProxyException catch (e) {
      throw GeminiException.fromProxy(e);
    } on TimeoutException {
      throw GeminiException('Vibe matching timed out. Please try again.');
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
      final answer = await _generateShortAnswer(
        workhorse,
        prompt.toString(),
        visibleTokens: 1024,
      );
      return answer.text;
    } on ApiProxyException catch (e) {
      throw GeminiException.fromProxy(e);
    } on TimeoutException {
      throw GeminiException('Reroute suggestion timed out. Please try again.');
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
      final answer = await _generateShortAnswer(
        budget,
        prompt.toString(),
        visibleTokens: 1024,
      );
      if (answer.complete) _putCache(key, answer.text);
      return answer.text;
    } on ApiProxyException catch (e) {
      throw GeminiException.fromProxy(e);
    } on TimeoutException {
      throw GeminiException('Journal summary timed out. Please try again.');
    } catch (e) {
      throw GeminiException('Journal summary failed: $e');
    }
  }

  Future<String> answerLandmarkQuestion({
    required String question,
    required Map<String, dynamic> placeContext,
  }) async {
    // Location is part of the key: same-named places in different cities
    // (e.g. two "Jama Masjid"s) must not share answers.
    String? coord(Object? v) => v is num ? v.toStringAsFixed(4) : null;
    final lat = coord(placeContext['lat']);
    final lng = coord(placeContext['lng']);
    final key = _cacheKey(
      'qa',
      '${placeContext['name']}@$lat,$lng|${question.trim().toLowerCase()}',
    );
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
      final answer = await _generateShortAnswer(
        workhorse,
        prompt.toString(),
        visibleTokens: 768,
      );
      if (answer.complete) _putCache(key, answer.text);
      return answer.text;
    } on ApiProxyException catch (e) {
      throw GeminiException.fromProxy(e);
    } on TimeoutException {
      throw GeminiException('Landmark Q&A timed out. Please try again.');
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

    for (var attempt = 0; ; attempt++) {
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
        _throwIfUnfinished(
          response.candidates.firstOrNull?.finishReason,
          task: 'set of trip ideas',
        );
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
      } on ApiProxyException catch (e) {
        if (!e.isTransient || attempt >= _planRetryDelays.length) {
          throw GeminiException.fromProxy(e);
        }
        await Future.delayed(_planRetryDelays[attempt]);
      } on TimeoutException {
        // Not retried: the abandoned request is still billed, and the caller
        // gives up after 30 s anyway.
        throw GeminiException('Teaser generation timed out.', isTimeout: true);
      } on GenerativeAIException catch (e) {
        if (!_isTransientPlanError(e.message) ||
            attempt >= _planRetryDelays.length) {
          throw GeminiException(e.message);
        }
        await Future.delayed(_planRetryDelays[attempt]);
      } on FormatException catch (e) {
        throw GeminiException('Teaser parse failed: $e');
      }
    }
  }

  /// A short prose answer of about [visibleTokens]. A thinking model can
  /// spend the whole output cap on reasoning and return nothing (or a
  /// cut-off answer); that is retried once with four times the thinking
  /// room. `complete` is false when even the retry was cut off: such text
  /// may be shown but must not be cached. Throws instead of returning ''
  /// when the model produced nothing, so an empty answer is never shown.
  Future<({String text, bool complete})> _generateShortAnswer(
    GenerativeModel model,
    String prompt, {
    required int visibleTokens,
  }) async {
    for (var attempt = 0; ; attempt++) {
      final cap =
          visibleTokens + _answerThinkingHeadroom * (attempt == 0 ? 1 : 4);
      var text = '';
      FinishReason? finishReason;
      try {
        final response = await model
            .generateContent(
              [Content.text(prompt)],
              generationConfig: GenerationConfig(maxOutputTokens: cap),
            )
            .timeout(_assistTimeout);
        finishReason = response.candidates.firstOrNull?.finishReason;
        text = _extractResponseText(response).trim();
      } on GenerativeAISdkException catch (e) {
        if (!_isThinkingExhausted(e)) rethrow;
        finishReason = FinishReason.maxTokens;
      }
      final cutOff = finishReason == FinishReason.maxTokens;
      if (text.isNotEmpty && !cutOff) return (text: text, complete: true);
      if (attempt == 0) {
        debugPrint(
          '[Gemini] short answer hit its output cap ($cap tokens); retrying with more room',
        );
        continue;
      }
      if (text.isNotEmpty) return (text: text, complete: false);
      throw GeminiException('The AI returned an empty answer. Please try again.');
    }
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

  // The full input is the key (no hashCode), so two inputs can never collide.
  String _cacheKey(String prefix, String input) => '${prefix}_$input';

  /// Streaming errors carry only the server's message (no HTTP status), e.g.
  /// "The model is overloaded. Please try again later." — match those too.
  bool _isTransientPlanError(String message) {
    final m = message.toLowerCase();
    return m.contains('503') ||
        m.contains('unavailable') ||
        m.contains('high demand') ||
        m.contains('overloaded') ||
        m.contains('try again later') ||
        m.contains('exhausted') ||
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
