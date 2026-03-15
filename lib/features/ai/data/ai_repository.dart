import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

class AIRepository {
  AIRepository(this._gemini, this._client);

  final GeminiService _gemini;
  final SupabaseClient _client;

  Map<String, dynamic>? _buildVehicleMap(Vehicle? vehicle) {
    if (vehicle == null) return null;
    return {
      'name': vehicle.name,
      'type': vehicle.type,
      'mileage_km_per_liter': vehicle.mileageKmPerLiter,
      'fuel_tank_capacity_liters': vehicle.fuelTankCapacityLiters,
    };
  }

  /// Streaming plan generation with incremental JSON parsing.
  /// Yields partial plan maps as they become parseable.
  /// Falls back to non-streaming on failure.
  Stream<Map<String, dynamic>> generatePlanStream({
    required Trip trip,
    required List<Stop> stops,
    Vehicle? vehicle,
    required RouteOption route,
    required List<DiscoveredPlace> selectedPlaces,
    List<String> vibeTags = const [],
  }) async* {
    final vehicleMap = _buildVehicleMap(vehicle);
    final placesJson = selectedPlaces.map((p) => p.toPromptJson()).toList();
    final routeJson = route.toPromptJson();
    final vTags = vibeTags.isNotEmpty ? vibeTags : trip.vibeTags;
    final start = '${trip.startLocationName} (${trip.startLat}, ${trip.startLng})';
    final end = '${trip.endLocationName} (${trip.endLat}, ${trip.endLng})';

    final buffer = StringBuffer();
    Map<String, dynamic>? finalPlan;

    try {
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
      );

      await for (final chunk in rawStream) {
        buffer.write(chunk);

        // Try parsing the accumulated buffer as JSON
        final raw = buffer.toString().trim();
        final cleaned = _extractJson(raw);
        try {
          final parsed = jsonDecode(cleaned) as Map<String, dynamic>;
          finalPlan = parsed;
          yield parsed;
        } on FormatException {
          // JSON not complete yet — continue accumulating
        }
      }

      // Final parse after stream completes
      if (finalPlan == null) {
        final raw = buffer.toString().trim();
        final cleaned = _extractJson(raw);
        finalPlan = jsonDecode(cleaned) as Map<String, dynamic>;
        yield finalPlan;
      }

      debugPrint('[AIRepo] Stream complete: ${(finalPlan['timeline'] as List?)?.length ?? 0} events');

      // Save to Supabase
      await _client.from('trips').update({
        'ai_itinerary': finalPlan,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', trip.id);
    } catch (e) {
      debugPrint('[AIRepo] Stream failed: $e — falling back to non-streaming');

      // Fallback to non-streaming
      final plan = await _gemini.generatePlan(
        startLocation: start,
        endLocation: end,
        selectedPlaces: placesJson,
        route: routeJson,
        durationDays: trip.durationDays,
        budgetAmount: trip.budget,
        vehicle: vehicleMap,
        vibeTags: vTags,
        stayPreference: trip.stayPreference,
      );

      await _client.from('trips').update({
        'ai_itinerary': plan,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', trip.id);

      yield plan;
    }
  }

  String _extractJson(String text) {
    if (text.startsWith('{') || text.startsWith('[')) return text;
    final fenceMatch = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(text);
    if (fenceMatch != null) return fenceMatch.group(1)!.trim();
    return text;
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
      startLocation: '${trip.startLocationName} (${trip.startLat}, ${trip.startLng})',
      endLocation: '${trip.endLocationName} (${trip.endLat}, ${trip.endLng})',
      selectedPlaces: selectedPlaces.map((p) => p.toPromptJson()).toList(),
      route: route.toPromptJson(),
      durationDays: trip.durationDays,
      budgetAmount: trip.budget,
      vehicle: vehicleMap,
      vibeTags: vibeTags.isNotEmpty ? vibeTags : trip.vibeTags,
      stayPreference: trip.stayPreference,
    );

    await _client.from('trips').update({
      'ai_itinerary': plan,
      'updated_at': DateTime.now().toIso8601String(),
    }).eq('id', trip.id);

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
