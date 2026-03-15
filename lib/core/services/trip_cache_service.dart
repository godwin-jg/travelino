import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';

/// Lightweight in-memory cache for the most recently viewed trip.
/// Falls back to this data when network requests fail.
class TripCacheService {
  Trip? _cachedTrip;
  List<Stop>? _cachedStops;

  void cacheTrip(Trip trip) => _cachedTrip = trip;
  void cacheStops(String tripId, List<Stop> stops) {
    if (_cachedTrip?.id == tripId) _cachedStops = stops;
  }

  Trip? getCachedTrip(String tripId) =>
      _cachedTrip?.id == tripId ? _cachedTrip : null;
  List<Stop>? getCachedStops(String tripId) =>
      _cachedTrip?.id == tripId ? _cachedStops : null;

  void clear() {
    _cachedTrip = null;
    _cachedStops = null;
  }
}

final tripCacheServiceProvider = Provider<TripCacheService>((ref) {
  ref.keepAlive();
  return TripCacheService();
});
