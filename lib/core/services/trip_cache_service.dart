import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';

/// Lightweight in-memory cache for the most recently viewed trips and their
/// stops. Falls back to this data when network requests fail.
///
/// Trips and stops are each keyed by trip id, so a lookup can only ever
/// return data for the trip that was asked for.
class TripCacheService {
  /// How many recently viewed trips to keep.
  static const _capacity = 5;

  // Insertion-ordered: the first key is the least recently cached.
  final Map<String, Trip> _trips = {};
  final Map<String, List<Stop>> _stops = {};

  // Explicit type arguments: without them `T` is inferred from the value
  // (e.g. `List<dynamic>` from `List.unmodifiable`), and the covariant map
  // write then throws at runtime.
  void cacheTrip(Trip trip) => _put<Trip>(_trips, trip.id, trip);

  void cacheStops(String tripId, List<Stop> stops) => _put<List<Stop>>(
        _stops,
        tripId,
        List<Stop>.unmodifiable(stops.where((s) => s.tripId == tripId)),
      );

  Trip? getCachedTrip(String tripId) => _trips[tripId];
  List<Stop>? getCachedStops(String tripId) => _stops[tripId];

  void clear() {
    _trips.clear();
    _stops.clear();
  }

  static void _put<T>(Map<String, T> map, String key, T value) {
    map.remove(key);
    map[key] = value;
    while (map.length > _capacity) {
      map.remove(map.keys.first);
    }
  }
}

final tripCacheServiceProvider = Provider<TripCacheService>((ref) {
  ref.keepAlive();
  return TripCacheService();
});
