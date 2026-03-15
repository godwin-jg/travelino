import 'dart:convert';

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

  Future<Map<String, dynamic>> generatePlan({
    required String startLocation,
    required String endLocation,
    required List<Map<String, dynamic>> stops,
    double? budget_,
    Map<String, dynamic>? vehicle,
    List<String> vibeTags = const [],
    String stayPreference = 'without',
  }) async {
    final prompt = StringBuffer()
      ..writeln('You are an elite Indian road-trip planner who has personally driven every major route in India.')
      ..writeln()
      ..writeln('CRITICAL RULES — violating any rule makes the plan useless:')
      ..writeln('1. TIMELINE: Every event gets a realistic clock time (HH:MM, 24h). Account for:')
      ..writeln('   - Actual Indian road speeds: NH ~60-80 km/h, state roads ~40-55 km/h, ghat/hill roads ~20-35 km/h')
      ..writeln('   - Morning departures preferred (05:00-07:00) to avoid afternoon heat and traffic')
      ..writeln('   - Mandatory 15-20 min break every 2-3 hours of driving')
      ..writeln('   - Meal stops: breakfast (07:30-09:00), lunch (12:30-14:00), dinner (19:30-21:00)')
      ..writeln('   - Never plan driving after 22:00 on Indian highways (safety)')
      ..writeln('2. FUEL: Calculate fuel stops based on vehicle tank capacity and mileage. Place them BEFORE the tank runs dry.')
      ..writeln('3. BUDGET: If a budget is given, track cumulative spend (fuel + entry fees + estimated meals) and warn if it exceeds budget.')
      ..writeln('4. HIDDEN GEMS: For every 200 km of driving, suggest at least one off-the-beaten-path stop (local temple, viewpoint, chai stall, etc.) that most planners would miss.')
      ..writeln('5. SAFETY: Add warnings for known accident-prone stretches, night driving, ghat sections, and toll plazas.');

    if (vibeTags.isNotEmpty) {
      prompt.writeln('6. VIBE: The traveler wants a "${vibeTags.join(", ")}" vibe — tailor stop choices and pacing accordingly.');
    }

    prompt
      ..writeln()
      ..writeln('Respond ONLY with valid JSON matching this EXACT schema:')
      ..writeln('{')
      ..writeln('  "route_summary": "2-3 sentence overview of the route and what makes it special",')
      ..writeln('  "total_distance_km": number,')
      ..writeln('  "total_driving_hours": number,')
      ..writeln('  "total_trip_hours": number,')
      ..writeln('  "fuel_cost_estimate": number,')
      ..writeln('  "total_cost_estimate": number,')
      ..writeln('  "timeline": [')
      ..writeln('    {')
      ..writeln('      "time": "HH:MM",')
      ..writeln('      "end_time": "HH:MM",')
      ..writeln('      "title": "short title",')
      ..writeln('      "subtitle": "1-line description or address",')
      ..writeln('      "type": "depart|drive|breakfast|lunch|dinner|snack|fuel|rest_break|attraction|viewpoint|hidden_gem|photo_op|hotel|arrive",')
      ..writeln('      "duration_minutes": number,')
      ..writeln('      "distance_km": number or null,')
      ..writeln('      "cost_estimate": number or null,')
      ..writeln('      "lat": number or null,')
      ..writeln('      "lng": number or null,')
      ..writeln('      "road_info": "e.g. NH44, smooth highway" or null,')
      ..writeln('      "tip": "practical insider tip" or null,')
      ..writeln('      "is_hidden_gem": boolean')
      ..writeln('    }')
      ..writeln('  ],')
      ..writeln('  "budget_breakdown": {')
      ..writeln('    "fuel": number,')
      ..writeln('    "food": number,')
      ..writeln('    "entry_fees": number,')
      ..writeln('    "tolls": number,')
      ..writeln('    "total": number')
      ..writeln('  },')
      ..writeln('  "warnings": ["actionable safety/timing warnings"],')
      ..writeln('  "pro_tips": ["3-5 insider tips for this specific route"]')
      ..writeln('}')
      ..writeln()
      ..writeln('Trip details:')
      ..writeln('- Start: $startLocation')
      ..writeln('- End: $endLocation');

    if (stops.isNotEmpty) {
      prompt.writeln('- Must-visit stops (include these in timeline): ${jsonEncode(stops)}');
    }

    if (budget_ != null) {
      prompt.writeln('- Budget: ₹${budget_.toStringAsFixed(0)} (track spending and warn if exceeding)');
    }
    if (vehicle != null) {
      prompt.writeln('- Vehicle: ${jsonEncode(vehicle)}');
    }
    if (stayPreference != 'without') {
      prompt.writeln('- Stay preference: $stayPreference (include overnight stop if multi-day)');
    }

    prompt
      ..writeln()
      ..writeln('IMPORTANT: The timeline must be a minute-by-minute realistic schedule that someone can actually follow while driving.')
      ..writeln('Include ALL events — departures, every drive segment, every break, every stop, meals, fuel, arrival.')
      ..writeln('A good plan for a 500km trip typically has 12-20 timeline events.')
      ..writeln()
      ..writeln('Respond ONLY with valid JSON. No markdown, no explanation, no code fences.');

    try {
      final response = await expert.generateContent([
        Content.text(prompt.toString()),
      ]);

      final text = _extractResponseText(response);
      final cleaned = _extractJson(text);
      return jsonDecode(cleaned) as Map<String, dynamic>;
    } on GenerativeAIException catch (e) {
      throw GeminiException('AI generation failed: ${e.message}');
    } on FormatException {
      throw GeminiException('Failed to parse AI response as JSON');
    } catch (e) {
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
      return _extractResponseText(response);
    } catch (e) {
      throw GeminiException('Journal summary failed: $e');
    }
  }

  Future<String> answerLandmarkQuestion({
    required String question,
    required Map<String, dynamic> placeContext,
  }) async {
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
      return _extractResponseText(response);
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
}

final geminiServiceProvider = Provider<GeminiService>((ref) {
  return GeminiService.fromEnv();
});
