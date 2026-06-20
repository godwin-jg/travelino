import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/trip.dart';

class TripDetailRepository {
  TripDetailRepository(this._client);

  final SupabaseClient _client;
  static const _table = 'trips';

  Future<Trip?> getTrip(String id) async {
    final response =
        await _client.from(_table).select().eq('id', id).maybeSingle();
    if (response == null) return null;
    return Trip.fromJson(response);
  }

  Future<Trip> updateTrip(Trip trip) async {
    final data = trip.toJson()
      ..remove('created_at')
      ..['updated_at'] = DateTime.now().toIso8601String();

    final response =
        await _client.from(_table).update(data).eq('id', trip.id).select().single();
    return Trip.fromJson(response);
  }

  Future<void> updateBudgetSpent(String tripId, double amount) async {
    await _client.from(_table).update({
      'budget_spent': amount,
      'updated_at': DateTime.now().toIso8601String(),
    }).eq('id', tripId);
  }

  Future<void> updateCurrency(String tripId, String currency) async {
    await _client.from(_table).update({
      'currency': currency,
      'updated_at': DateTime.now().toIso8601String(),
    }).eq('id', tripId);
  }

  /// Links a trip to the plan template it was promoted into, so the template's
  /// completion_count bumps (via the trips completion trigger) when the trip is
  /// later marked complete.
  Future<void> setTripTemplate(String tripId, String templateId) async {
    await _client.from(_table).update({
      'template_id': templateId,
      'updated_at': DateTime.now().toIso8601String(),
    }).eq('id', tripId);
  }

  Future<void> updateTripStatus(String id, String status) async {
    final updates = <String, dynamic>{
      'status': status,
      'updated_at': DateTime.now().toIso8601String(),
    };
    if (status == 'active') {
      updates['started_at'] = DateTime.now().toIso8601String();
    } else if (status == 'completed') {
      updates['completed_at'] = DateTime.now().toIso8601String();
    }
    await _client.from(_table).update(updates).eq('id', id);
  }

  Future<void> updateCustomNarrative(String tripId, String? narrative) async {
    final trip = await getTrip(tripId);
    if (trip == null) return;

    final existingItinerary = trip.aiItinerary ?? {};
    final updatedItinerary = {...existingItinerary};
    if (narrative == null) {
      updatedItinerary.remove('custom_narrative');
    } else {
      updatedItinerary['custom_narrative'] = narrative;
    }

    await _client.from(_table).update({
      'ai_itinerary': updatedItinerary,
      'updated_at': DateTime.now().toIso8601String(),
    }).eq('id', tripId);
  }


}

final tripDetailRepositoryProvider = Provider<TripDetailRepository>((ref) {
  return TripDetailRepository(ref.watch(supabaseClientProvider));
});
