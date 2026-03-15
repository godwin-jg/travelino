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

class GeminiService {
  GeminiService({
    required this.expert,
    required this.workhorse,
    required this.budget,
  });

  factory GeminiService.fromEnv() {
    final apiKey = dotenv.env['GEMINI_API_KEY']!;
    return GeminiService(
      expert: GenerativeModel(
        model: dotenv.env['MODEL_EXPERT']!,
        apiKey: apiKey,
      ),
      workhorse: GenerativeModel(
        model: dotenv.env['MODEL_WORKHORSE']!,
        apiKey: apiKey,
      ),
      budget: GenerativeModel(
        model: dotenv.env['MODEL_BUDGET']!,
        apiKey: apiKey,
      ),
    );
  }

  final GenerativeModel expert;
  final GenerativeModel workhorse;
  final GenerativeModel budget;

  // Cache for repeatable queries (landmark QA, journal summaries)
  static final _responseCache = <String, _GeminiCacheEntry>{};
  static const _cacheTtl = Duration(hours: 4);
  static const _maxCacheEntries = 100;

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
  }) async {
    final isDayTrip = stayPreference == 'without' || durationDays == 1;
    final hasVehicle = vehicle != null && vehicle['mileage_km_per_liter'] != null;

    // Only send essential place data to reduce prompt size
    final trimmedPlaces = selectedPlaces.map((p) => {
      'name': p['name'],
      'lat': p['lat'],
      'lng': p['lng'],
    }).toList();

    // Only send essential route data
    final trimmedRoute = {
      'summary': route['summary'],
      'distance_km': route['distance_km'],
      'duration_minutes': route['duration_minutes'],
    };

    final prompt = StringBuffer()
      ..writeln('You are an Indian road-trip planner. Create a timeline for this trip.')
      ..writeln()
      ..writeln('CRITICAL RULES:')
      ..writeln('1. Include EVERY selected place below as an "attraction" or "viewpoint" event. Do NOT skip any.')
      ..writeln('2. Do NOT add any extra attraction/viewpoint/hidden_gem stops beyond the ${trimmedPlaces.length} selected places. Only add drive, meal, fuel, rest_break, depart, and arrive events.')
      ..writeln('3. Visit places in GEOGRAPHIC ORDER along the route (nearest to start first, progressing toward destination). No backtracking or circular loops.')
      ..writeln('4. Use realistic Indian road speeds: NH 60-80 km/h, state roads 40-55 km/h, ghat roads 20-35 km/h.')
      ..writeln('5. Start early (05:00-07:00), no driving after 22:00.');

    if (hasVehicle) {
      prompt.writeln('6. FUEL: Vehicle does ${vehicle['mileage_km_per_liter']} km/l. Add fuel stops. Set fuel_cost_estimate.');
    } else {
      prompt.writeln('6. FUEL: No vehicle — set fuel_cost_estimate to null, no fuel events.');
    }

    if (isDayTrip) {
      prompt.writeln('7. DAY TRIP: No hotel/stay events.');
    } else {
      prompt.writeln('7. MULTI-DAY: $durationDays days. Add hotel events at end of each day.');
    }

    if (vibeTags.isNotEmpty) {
      prompt.writeln('8. VIBE: ${vibeTags.join(", ")}');
    }
    if (budgetAmount != null) {
      prompt.writeln('9. BUDGET: Stay under ₹${budgetAmount.toStringAsFixed(0)}.');
    }

    prompt
      ..writeln()
      ..writeln('Route: ${jsonEncode(trimmedRoute)}')
      ..writeln('Start: $startLocation')
      ..writeln('End: $endLocation')
      ..writeln('Selected places: ${jsonEncode(trimmedPlaces)}');

    if (vehicle != null) {
      prompt.writeln('Vehicle: ${vehicle['name']} (${vehicle['mileage_km_per_liter']} km/l)');
    }

    prompt.writeln();
    prompt.writeln('JSON schema: {"route_label":"string","route_summary":"string","total_distance_km":0,"total_driving_hours":0,"total_trip_hours":0,"fuel_cost_estimate":null,"total_cost_estimate":0,"recommended_days":1,"timeline":[{"day":1,"time":"HH:MM","end_time":"HH:MM","title":"string","subtitle":"string","type":"depart|drive|breakfast|lunch|dinner|fuel|rest_break|attraction|viewpoint|hotel|arrive","duration_minutes":0,"distance_km":null,"cost_estimate":null,"lat":null,"lng":null,"road_info":null,"tip":null,"is_hidden_gem":false}],"budget_breakdown":{"fuel":null,"food":0,"entry_fees":0,"tolls":0,"total":0},"warnings":[],"pro_tips":[]}');

    final promptStr = prompt.toString();
    debugPrint('[Gemini] generatePlan: ${promptStr.length} chars, ${trimmedPlaces.length} places');

    try {
      final stopwatch = Stopwatch()..start();
      final response = await workhorse
          .generateContent(
            [Content.text(promptStr)],
            generationConfig: GenerationConfig(
              responseMimeType: 'application/json',
              maxOutputTokens: 8192,
            ),
          )
          .timeout(const Duration(seconds: 60));
      stopwatch.stop();
      debugPrint('[Gemini] generatePlan: response in ${stopwatch.elapsedMilliseconds}ms');

      final text = _extractResponseText(response);
      final cleaned = _extractJson(text);
      final result = jsonDecode(cleaned) as Map<String, dynamic>;
      debugPrint('[Gemini] generatePlan: OK, ${(result['timeline'] as List?)?.length ?? 0} events');
      return result;
    } on TimeoutException {
      debugPrint('[Gemini] generatePlan: TIMED OUT after 60s');
      throw GeminiException('Plan generation timed out. Please try again.');
    } on GenerativeAIException catch (e) {
      debugPrint('[Gemini] generatePlan: AI error: ${e.message}');
      throw GeminiException('AI generation failed: ${e.message}');
    } on FormatException catch (e) {
      debugPrint('[Gemini] generatePlan: JSON parse error: $e');
      throw GeminiException('Failed to parse AI response as JSON');
    } catch (e) {
      debugPrint('[Gemini] generatePlan: error: $e');
      throw GeminiException('Plan generation failed: $e');
    }
  }

  Future<List<Map<String, dynamic>>> matchVibe({
    required String vibeQuery,
    required List<Map<String, dynamic>> places,
  }) async {
    final prompt = StringBuffer()
      ..writeln('You are a travel vibe matcher. Given a user\'s mood/vibe description and a list of places, score each place on how well it matches the vibe.')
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
      ..writeln('Sort by score descending. Respond ONLY with a valid JSON array.');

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
      ..writeln('You are an adaptive travel route advisor. The traveler needs a reroute.')
      ..writeln()
      ..writeln('Current location: ${jsonEncode(currentLocation)}')
      ..writeln('Remaining planned stops: ${jsonEncode(remainingStops)}')
      ..writeln('Reason for reroute: $reason')
      ..writeln()
      ..writeln('Suggest an updated route that:')
      ..writeln('1. Accounts for the reason (road closure, weather, detour interest, etc.)')
      ..writeln('2. Minimizes extra travel time')
      ..writeln('3. Preserves as many original stops as possible')
      ..writeln()
      ..writeln('Provide a clear, actionable reroute plan with estimated time impact.');

    try {
      final response = await workhorse.generateContent([
        Content.text(prompt.toString()),
      ]);
      return _extractResponseText(response);
    } catch (e) {
      throw GeminiException('Reroute suggestion failed: $e');
    }
  }

  Future<String> summarizeJournalEntry({
    required String rawData,
  }) async {
    final key = _cacheKey('journal', rawData);
    final cached = _getCache(key);
    if (cached != null) return cached;

    final prompt = StringBuffer()
      ..writeln('You are a travel journal editor. Clean up and summarize the following raw travel data into a concise, engaging journal entry.')
      ..writeln()
      ..writeln('Keep it personal and warm. Include key details like places visited, distances covered, and memorable moments. Write in first person.')
      ..writeln()
      ..writeln('Raw data:')
      ..writeln(rawData)
      ..writeln()
      ..writeln('Write a 2-4 paragraph summary. No headers or bullet points — just flowing prose.');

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
      ..writeln('You are a knowledgeable travel guide AI. Answer the traveler\'s question about this place.')
      ..writeln()
      ..writeln('Place context: ${jsonEncode(placeContext)}')
      ..writeln()
      ..writeln('Question: $question')
      ..writeln()
      ..writeln('Provide a helpful, accurate, and concise answer. If you\'re unsure, say so rather than guessing.');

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
    final fenceMatch = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(trimmed);
    if (fenceMatch != null) {
      return fenceMatch.group(1)!.trim();
    }
    return trimmed;
  }

  String _cacheKey(String prefix, String input) {
    return '${prefix}_${input.hashCode}';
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
    _responseCache[key] = _GeminiCacheEntry(value, DateTime.now().add(_cacheTtl));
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
