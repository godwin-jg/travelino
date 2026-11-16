import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/trip_cache_service.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';

final _now = DateTime.utc(2026, 1, 1);

Stop _stop(String id, String tripId, {int orderIndex = 0}) => Stop(
      id: id,
      tripId: tripId,
      name: 'Stop $id',
      lat: 12.0,
      lng: 77.0,
      entryFee: 0,
      vibeTags: const [],
      isHiddenGem: false,
      isSelected: true,
      orderIndex: orderIndex,
      photoUrls: const [],
      createdAt: _now,
      updatedAt: _now,
    );

Trip _trip(String id) => Trip(
      id: id,
      userId: 'user-1',
      startLocationName: 'Start',
      startLat: 12.0,
      startLng: 77.0,
      endLocationName: 'End',
      endLat: 13.0,
      endLng: 78.0,
      budgetSpent: 0,
      status: 'planned',
      vibeTags: const [],
      stayPreference: 'any',
      createdAt: _now,
      updatedAt: _now,
    );

void main() {
  group('TripCacheService stops', () {
    late TripCacheService cache;

    setUp(() => cache = TripCacheService());

    test('getCachedStops returns null for a trip that was never cached', () {
      expect(cache.getCachedStops('trip-a'), isNull);
    });

    test('cacheStops/getCachedStops round-trips the list in order', () {
      final stops = [
        _stop('s1', 'trip-a', orderIndex: 0),
        _stop('s2', 'trip-a', orderIndex: 1),
        _stop('s3', 'trip-a', orderIndex: 2),
      ];

      cache.cacheStops('trip-a', stops);

      expect(cache.getCachedStops('trip-a'), stops);
    });

    test('an empty list is cached as empty, not as missing', () {
      cache.cacheStops('trip-a', const []);

      expect(cache.getCachedStops('trip-a'), isEmpty);
    });

    test('stops are isolated per trip', () {
      final a = [_stop('a1', 'trip-a'), _stop('a2', 'trip-a')];
      final b = [_stop('b1', 'trip-b')];

      cache.cacheStops('trip-a', a);
      cache.cacheStops('trip-b', b);

      expect(cache.getCachedStops('trip-a'), a);
      expect(cache.getCachedStops('trip-b'), b);
      expect(cache.getCachedStops('trip-c'), isNull);
    });

    test('stops belonging to another trip are never returned', () {
      cache.cacheStops('trip-a', [
        _stop('a1', 'trip-a'),
        _stop('b1', 'trip-b'),
      ]);

      expect(cache.getCachedStops('trip-a')!.map((s) => s.id), ['a1']);
      expect(cache.getCachedStops('trip-b'), isNull);
    });

    test('re-caching a trip replaces its previous stops', () {
      cache.cacheStops('trip-a', [_stop('a1', 'trip-a')]);
      cache.cacheStops('trip-a', [_stop('a2', 'trip-a')]);

      expect(cache.getCachedStops('trip-a')!.map((s) => s.id), ['a2']);
    });

    test('the cached list is a snapshot, not the caller\'s list', () {
      final stops = [_stop('a1', 'trip-a')];
      cache.cacheStops('trip-a', stops);
      stops.add(_stop('a2', 'trip-a'));

      final cached = cache.getCachedStops('trip-a')!;
      expect(cached.map((s) => s.id), ['a1']);
      expect(() => cached.add(_stop('a3', 'trip-a')), throwsUnsupportedError);
    });

    test('keeps only the most recently cached trips', () {
      for (var i = 0; i < 6; i++) {
        cache.cacheStops('trip-$i', [_stop('s$i', 'trip-$i')]);
      }

      expect(cache.getCachedStops('trip-0'), isNull);
      for (var i = 1; i < 6; i++) {
        expect(cache.getCachedStops('trip-$i'), isNotNull, reason: 'trip-$i');
      }
    });

    test('re-caching a trip makes it the most recent', () {
      for (var i = 0; i < 5; i++) {
        cache.cacheStops('trip-$i', [_stop('s$i', 'trip-$i')]);
      }
      cache.cacheStops('trip-0', [_stop('s0', 'trip-0')]);
      cache.cacheStops('trip-5', [_stop('s5', 'trip-5')]);

      expect(cache.getCachedStops('trip-0'), isNotNull);
      expect(cache.getCachedStops('trip-1'), isNull);
    });

    test('clear() drops stops and trips', () {
      cache.cacheTrip(_trip('trip-a'));
      cache.cacheStops('trip-a', [_stop('a1', 'trip-a')]);

      cache.clear();

      expect(cache.getCachedTrip('trip-a'), isNull);
      expect(cache.getCachedStops('trip-a'), isNull);
    });
  });

  group('TripCacheService trips', () {
    test('cacheTrip/getCachedTrip round-trips and is keyed by id', () {
      final cache = TripCacheService();
      final a = _trip('trip-a');
      final b = _trip('trip-b');

      cache.cacheTrip(a);
      cache.cacheTrip(b);

      expect(cache.getCachedTrip('trip-a'), a);
      expect(cache.getCachedTrip('trip-b'), b);
      expect(cache.getCachedTrip('trip-c'), isNull);
    });

    test('trips and stops are cached independently', () {
      final cache = TripCacheService();

      cache.cacheTrip(_trip('trip-a'));
      expect(cache.getCachedStops('trip-a'), isNull);

      cache.cacheStops('trip-b', [_stop('b1', 'trip-b')]);
      expect(cache.getCachedTrip('trip-b'), isNull);
    });
  });
}
