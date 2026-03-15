import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/stop.dart';

class NavigationRepository {
  NavigationRepository(this._client, this._placesService);

  final SupabaseClient _client;
  final PlacesService _placesService;
  static const _table = 'stops';

  Future<Stop?> getNextStop(
    String tripId,
    double currentLat,
    double currentLng,
  ) async {
    final response = await _client
        .from(_table)
        .select()
        .eq('trip_id', tripId)
        .eq('is_selected', true)
        .order('order_index');

    final stops = (response as List)
        .map((e) => Stop.fromJson(e as Map<String, dynamic>))
        .toList();

    if (stops.isEmpty) return null;

    for (final stop in stops) {
      final visited = await _isStopVisited(stop.id);
      if (!visited) return stop;
    }

    return null;
  }

  Future<List<Stop>> getRemainingStops(String tripId, int currentIndex) async {
    final response = await _client
        .from(_table)
        .select()
        .eq('trip_id', tripId)
        .eq('is_selected', true)
        .gte('order_index', currentIndex)
        .order('order_index');

    return (response as List)
        .map((e) => Stop.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> markStopVisited(String stopId) async {
    await _client.from('stop_visits').upsert(
      {
        'stop_id': stopId,
        'visited_at': DateTime.now().toIso8601String(),
      },
      onConflict: 'stop_id',
    );
  }

  Future<Stop> addQuickStop(
    String tripId,
    String category,
    double lat,
    double lng,
  ) async {
    final results = await _placesService.searchNearby(
      lat: lat,
      lng: lng,
      radius: 5000,
      category: category,
    );

    if (results.isEmpty) {
      throw NavigationException('No $category found within 5 km');
    }

    final place = results.first;
    final geometry = place['geometry'] as Map<String, dynamic>;
    final location = geometry['location'] as Map<String, dynamic>;

    final maxIndex = await _getMaxOrderIndex(tripId);

    final data = <String, dynamic>{
      'trip_id': tripId,
      'place_id': place['place_id'] as String?,
      'name': place['name'] as String? ?? category,
      'lat': (location['lat'] as num).toDouble(),
      'lng': (location['lng'] as num).toDouble(),
      'category': category,
      'entry_fee': 0.0,
      'vibe_tags': <String>[],
      'is_hidden_gem': false,
      'is_selected': true,
      'order_index': maxIndex + 1,
      'photo_urls': <String>[],
    };

    final response =
        await _client.from(_table).insert(data).select().single();
    return Stop.fromJson(response);
  }

  Future<Stop> addQuickStopFromPlace(
    String tripId,
    Map<String, dynamic> place,
  ) async {
    final geometry = place['geometry'] as Map<String, dynamic>?;
    final location = geometry?['location'] as Map<String, dynamic>?;
    if (location == null) {
      throw NavigationException('Place has no location data');
    }

    final maxIndex = await _getMaxOrderIndex(tripId);

    final data = <String, dynamic>{
      'trip_id': tripId,
      'place_id': place['place_id'] as String?,
      'name': place['name'] as String? ?? 'Quick Stop',
      'lat': (location['lat'] as num).toDouble(),
      'lng': (location['lng'] as num).toDouble(),
      'category': place['types']?.first as String? ?? 'other',
      'entry_fee': 0.0,
      'vibe_tags': <String>[],
      'is_hidden_gem': false,
      'is_selected': true,
      'order_index': maxIndex + 1,
      'photo_urls': <String>[],
    };

    final response =
        await _client.from(_table).insert(data).select().single();
    return Stop.fromJson(response);
  }

  Future<bool> _isStopVisited(String stopId) async {
    final response = await _client
        .from('stop_visits')
        .select('id')
        .eq('stop_id', stopId)
        .maybeSingle();
    return response != null;
  }

  Future<int> _getMaxOrderIndex(String tripId) async {
    final response = await _client
        .from(_table)
        .select('order_index')
        .eq('trip_id', tripId)
        .order('order_index', ascending: false)
        .limit(1)
        .maybeSingle();

    if (response == null) return -1;
    return response['order_index'] as int? ?? -1;
  }
}

class NavigationException implements Exception {
  NavigationException(this.message);
  final String message;

  @override
  String toString() => 'NavigationException: $message';
}

final navigationRepositoryProvider = Provider<NavigationRepository>((ref) {
  return NavigationRepository(
    ref.watch(supabaseClientProvider),
    ref.watch(placesServiceProvider),
  );
});
