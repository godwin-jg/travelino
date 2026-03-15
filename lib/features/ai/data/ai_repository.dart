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

  Future<List<Map<String, dynamic>>> generateMultiRoutePlan({
    required Trip trip,
    required List<Stop> stops,
    Vehicle? vehicle,
    required List<RouteOption> routeOptions,
    required List<DiscoveredPlace> selectedPlaces,
  }) async {
    Map<String, dynamic>? vehicleMap;
    if (vehicle != null) {
      vehicleMap = {
        'name': vehicle.name,
        'type': vehicle.type,
        'mileage_km_per_liter': vehicle.mileageKmPerLiter,
        'fuel_tank_capacity_liters': vehicle.fuelTankCapacityLiters,
      };
    }

    final plans = await _gemini.generateMultiRoutePlan(
      startLocation: '${trip.startLocationName} (${trip.startLat}, ${trip.startLng})',
      endLocation: '${trip.endLocationName} (${trip.endLat}, ${trip.endLng})',
      selectedPlaces: selectedPlaces.map((p) => p.toPromptJson()).toList(),
      routeOptions: routeOptions.map((r) => r.toPromptJson()).toList(),
      budget_: trip.budget,
      vehicle: vehicleMap,
      vibeTags: trip.vibeTags,
      stayPreference: trip.stayPreference,
    );

    // Persist the first (primary) plan as ai_itinerary for backward compat
    if (plans.isNotEmpty) {
      await _client.from('trips').update({
        'ai_itinerary': plans.first,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', trip.id);
    }

    return plans;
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
