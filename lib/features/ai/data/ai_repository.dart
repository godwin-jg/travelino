import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

class AIRepository {
  AIRepository(this._gemini, this._client);

  final GeminiService _gemini;
  final SupabaseClient _client;

  Future<Map<String, dynamic>> generateTripPlan(
    Trip trip,
    List<Stop> stops,
    Vehicle? vehicle,
  ) async {
    final stopMaps = stops
        .map((s) => {
              'name': s.name,
              'lat': s.lat,
              'lng': s.lng,
              'category': s.category,
              'entry_fee': s.entryFee,
              'estimated_duration_minutes': s.estimatedDurationMinutes,
              'vibe_tags': s.vibeTags,
            })
        .toList();

    Map<String, dynamic>? vehicleMap;
    if (vehicle != null) {
      vehicleMap = {
        'name': vehicle.name,
        'type': vehicle.type,
        'mileage_km_per_liter': vehicle.mileageKmPerLiter,
        'fuel_tank_capacity_liters': vehicle.fuelTankCapacityLiters,
      };
    }

    final plan = await _gemini.generatePlan(
      startLocation: '${trip.startLocationName} (${trip.startLat}, ${trip.startLng})',
      endLocation: '${trip.endLocationName} (${trip.endLat}, ${trip.endLng})',
      stops: stopMaps,
      budget_: trip.budget,
      vehicle: vehicleMap,
      vibeTags: trip.vibeTags,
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

  Future<String> getRouteReroute(
    Map<String, dynamic> location,
    List<Stop> remainingStops,
    String reason,
  ) async {
    final stopMaps = remainingStops
        .map((s) => {
              'name': s.name,
              'lat': s.lat,
              'lng': s.lng,
            })
        .toList();

    return _gemini.suggestReroute(
      currentLocation: location,
      remainingStops: stopMaps,
      reason: reason,
    );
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
