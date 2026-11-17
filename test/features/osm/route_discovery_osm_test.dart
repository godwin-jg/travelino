import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/api_proxy.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/data/route_discovery_service.dart';
import 'package:travelino/features/map/data/directions_service.dart';

import 'osm_fakes.dart';

// A straight 218 km road along latitude 12 from 76°E to 78°E. With the
// default 25 km radius the Google probes sit every ~54 km: at 76.5, 77.0,
// 77.5 and 78.0 (the destination).
const _origin = LatLng(12, 76);
const _destination = LatLng(12, 78);
const _probeLngs = [76.5, 77.0, 77.5, 78.0];
const _baseTypes = ['tourist_attraction', 'hindu_temple', 'museum', 'park'];

final _road = DirectionsResult(routes: [
  RouteInfo(
    polylinePoints: straightRoad(),
    distance: '218 km',
    duration: '3h 30m',
    summary: 'Direct',
  ),
]);

/// [count] OSM sights around longitude [lng], a couple of km off the road.
List<Map<String, dynamic>> _sightsNear(double lng, int count,
        {String prefix = 'sight'}) =>
    [
      for (var i = 0; i < count; i++)
        osmRow(
          'osm:n${(lng * 100).round()}$i',
          '$prefix ${lng.toStringAsFixed(1)} #$i',
          12.02 + i * 0.01,
          lng - 0.03 + i * 0.02,
          category: 'viewpoint',
          sitelinks: 1,
          importance: 0.2,
        ),
    ];

/// Which probe longitude a Google request was centred on.
double _probeOf(NearbyCall call) =>
    _probeLngs.reduce((a, b) => (call.lng - a).abs() < (call.lng - b).abs() ? a : b);

Future<RouteDiscoveryResult> _discoverRoad(
  FakeOsmRpc rpc,
  PlacesService places, {
  List<String> vibeTags = const [],
  void Function(DiscoveredPlace place)? onPlaceDiscovered,
  void Function(int done, int total)? onProbeProgress,
  bool Function()? isCancelled,
}) =>
    RouteDiscoveryService(
      FakeDirectionsService(_road),
      places,
      osm: rpc.service(),
    ).discoverAlongRoute(
      origin: _origin,
      destination: _destination,
      searchRadiusMeters: 25000,
      vibeTags: vibeTags,
      onPlaceDiscovered: onPlaceDiscovered,
      onProbeProgress: onProbeProgress,
      isCancelled: isCancelled,
    );

void main() {
  setUpAll(() {
    // The fakes' super constructors read the Maps key from dotenv.
    dotenv.testLoad(fileInput: 'GOOGLE_MAPS_API_KEY=test\n');
  });

  group('OSM first along a route', () {
    test('one along-route call with ~5 km points and the search radius',
        () async {
      final rpc = FakeOsmRpc.rows(const []);

      await _discoverRoad(rpc, RecordingPlacesService());

      final call = rpc.calls.single;
      expect(call.function, 'osm_places_along_route');
      expect(call.params['p_buffer_m'], 25000);
      final points = (call.params['p_points'] as List).cast<List>();
      expect(points.length, inInclusiveRange(38, 46));
      expect(points.length, lessThanOrEqualTo(300));
      // The first 10 km (the traveller's own area) are skipped.
      expect((points.first[1] as num).toDouble(), greaterThan(76.09));
      expect((points.last[1] as num).toDouble(), closeTo(78.0, 1e-6));
    });

    test('Google is searched only where OSM is thin (< 4 per stretch)',
        () async {
      final rpc = FakeOsmRpc.rows([
        ..._sightsNear(76.5, 4),
        ..._sightsNear(77.0, 5),
        ..._sightsNear(77.5, 1),
      ]);
      final places = RecordingPlacesService();

      final result = await _discoverRoad(rpc, places);

      // 77.5 (1 OSM place) and 78.0 (none) get every base type; 76.5 and
      // 77.0 get nothing from Google.
      expect(places.calls, hasLength(2 * _baseTypes.length));
      expect(places.calls.map(_probeOf).toSet(), {77.5, 78.0});
      for (final probe in [77.5, 78.0]) {
        expect(
          places.calls.where((c) => _probeOf(c) == probe).map((c) => c.category),
          unorderedEquals(_baseTypes),
        );
      }
      expect(result.places, hasLength(10));
      expect(result.places.every((p) => p.isOsm), isTrue);
      expect(result.places.every((p) => p.onRouteIndices.contains(0)), isTrue);
    });

    test('OSM rich everywhere: no Google request at all', () async {
      final rpc = FakeOsmRpc.rows([
        for (final lng in _probeLngs) ..._sightsNear(lng, 4),
      ]);
      final places = RecordingPlacesService();

      final result = await _discoverRoad(rpc, places);

      expect(places.calls, isEmpty);
      expect(result.places, hasLength(16));
      expect(result.notice, isNull);
    });

    test('vibe types OSM has nothing for still run at every probe', () async {
      final rpc = FakeOsmRpc.rows([
        ..._sightsNear(76.5, 4),
        ..._sightsNear(77.0, 4),
      ]);
      final places = RecordingPlacesService();

      await _discoverRoad(rpc, places, vibeTags: const ['Foodie']);

      final rich = places.calls.where((c) => _probeOf(c) <= 77.0);
      expect(rich.map((c) => c.category).toSet(), {'restaurant', 'cafe'});
      expect(rich, hasLength(4));
      // Thin stretches: the whole Foodie pipeline (6 types each).
      expect(places.calls.where((c) => _probeOf(c) > 77.0), hasLength(12));
    });

    test("a vibe counts only its own kinds: forts don't cover a Spiritual trip",
        () async {
      final rpc = FakeOsmRpc.rows([
        for (final row in _sightsNear(76.5, 4, prefix: 'fort'))
          {...row, 'kind': 'fort'},
        for (final row in _sightsNear(77.0, 4, prefix: 'temple'))
          {...row, 'category': 'temple', 'kind': 'temple'},
      ]);
      final places = RecordingPlacesService();

      final result =
          await _discoverRoad(rpc, places, vibeTags: const ['Spiritual']);

      // 76.5 has only forts: still searched (6 Spiritual types), like the
      // empty 77.5 and 78.0; the 4 temples at 77.0 cover that stretch.
      expect(places.calls.map(_probeOf).toSet(), {76.5, 77.5, 78.0});
      expect(places.calls, hasLength(3 * 6));
      // Every OSM place is still listed.
      expect(result.places, hasLength(8));
    });

    test('no OSM data (region not imported) runs the full Google pipeline',
        () async {
      final places = RecordingPlacesService();

      await _discoverRoad(FakeOsmRpc.rows(const []), places);

      expect(places.calls, hasLength(_probeLngs.length * _baseTypes.length));
    });

    test('a failed OSM call falls back to the full Google pipeline', () async {
      final places = RecordingPlacesService(
        (call) => [googlePlace('g-${call.lng}', 'Fort ${call.lng}', 12.05, call.lng)],
      );

      final result = await _discoverRoad(FakeOsmRpc.failing(), places);

      expect(places.calls, hasLength(_probeLngs.length * _baseTypes.length));
      expect(result.places.map((p) => p.placeId).toSet(),
          {for (final lng in _probeLngs) 'g-$lng'});
    });

    test('a Google result that is an OSM place is merged into it', () async {
      final rpc = FakeOsmRpc.rows([
        osmRow('osm:w1', 'ಬೆಟ್ಟದ ದೇವಸ್ಥಾನ', 12.03, 77.52,
            nameEn: 'Hill Temple',
            category: 'temple',
            sitelinks: 4,
            imageUrl:
                'https://upload.wikimedia.org/wikipedia/commons/a/ab/Hill.jpg',
            imageAuthor: 'A. Author',
            imageLicense: 'CC BY 4.0'),
      ]);
      final places = RecordingPlacesService((call) => [
            // Google's name for it, 30 m from the OSM point.
            googlePlace('ChIJhill', 'Hill Temple', 12.0302, 77.5202,
                rating: 4.7, reviews: 3200, photoRef: 'g-photo', openNow: true),
          ]);
      final discovered = <String>[];

      final result = await _discoverRoad(rpc, places,
          onPlaceDiscovered: (p) => discovered.add(p.placeId));

      expect(result.places.map((p) => p.placeId), ['osm:w1']);
      final temple = result.places.single;
      expect(temple.name, 'Hill Temple');
      expect(temple.localName, 'ಬೆಟ್ಟದ ದೇವಸ್ಥಾನ');
      expect(temple.rating, 4.7);
      expect(temple.userRatingsTotal, 3200);
      expect(temple.openNow, isTrue);
      // The OSM photo and credit win over Google's photo.
      expect(temple.photoUrl, endsWith('/Hill.jpg'));
      expect(temple.photoReference, isNull);
      expect(temple.photoCredit?.license, 'CC BY 4.0');
      // Reported once, as the OSM place.
      expect(discovered, ['osm:w1']);
    });

    test('a restaurant next to an OSM sight stays a separate place',
        () async {
      final rpc = FakeOsmRpc.rows([
        osmRow('osm:w1', 'Hill Temple', 12.03, 77.52, category: 'temple'),
      ]);
      final places = RecordingPlacesService((call) => [
            googlePlace('ChIJdosa', 'Temple Road Dosa', 12.0301, 77.5201,
                types: ['restaurant', 'food', 'point_of_interest']),
          ]);

      final result =
          await _discoverRoad(rpc, places, vibeTags: const ['Foodie']);

      expect(result.places.map((p) => p.placeId),
          unorderedEquals(['osm:w1', 'ChIJdosa']));
      expect(result.places.firstWhere((p) => p.isOsm).rating, isNull);
    });

    test('famous OSM sights are not buried below rated Google places',
        () async {
      final rpc = FakeOsmRpc.rows([
        osmRow('osm:w2', 'Grand Palace', 12.03, 77.98,
            kind: 'palace', sitelinks: 29, importance: 0.9),
      ]);
      final places = RecordingPlacesService((call) => [
            for (var i = 0; i < 5; i++)
              googlePlace('g$i-${call.lng}', 'Cafe Lookout $i', 12.04 + i * 0.01,
                  call.lng, rating: 4.4, reviews: 400 + i * 50),
          ]);

      final result = await _discoverRoad(rpc, places);

      expect(result.places.first.placeId, 'osm:w2');
      expect(result.places.first.isMustVisit, isTrue);
    });

    test('the traveller\'s own area (first 10 km) is skipped for OSM too',
        () async {
      final rpc = FakeOsmRpc.rows([
        osmRow('osm:n-home', 'Home Town Fort', 12.01, 76.03, kind: 'fort'),
        ..._sightsNear(77.0, 1),
      ]);

      final result = await _discoverRoad(rpc, RecordingPlacesService());

      expect(result.places.map((p) => p.placeId), isNot(contains('osm:n-home')));
      expect(result.places, hasLength(1));
    });

    test('every Google request failing still shows the OSM places', () async {
      final rpc = FakeOsmRpc.rows(_sightsNear(77.0, 2));
      final places = RecordingPlacesService(
        (_) => throw PlacesException('Nearby search failed: offline'),
      );

      final result = await _discoverRoad(rpc, places);

      expect(places.calls, isNotEmpty);
      expect(result.places, hasLength(2));
      expect(result.notice, isNull);
    });

    test('a quota refusal after OSM places: the places plus the notice',
        () async {
      const message = "You've reached today's limit for place searches.";
      final rpc = FakeOsmRpc.rows(_sightsNear(77.0, 2));
      final places = RecordingPlacesService(
        (_) => throw PlacesException(
          message,
          proxyError: ApiQuotaExceededException(
            bucket: 'places_nearby',
            scope: 'user',
            resetsAt: DateTime.utc(2026, 11, 18),
            message: message,
          ),
        ),
      );

      final result = await _discoverRoad(rpc, places);

      expect(result.places, hasLength(2));
      expect(result.notice, contains(message));
      // Stopped after the refusal (5 in flight at most), not all 16.
      expect(places.calls.length, lessThanOrEqualTo(5));
    });

    test('nothing from OSM and every Google request failing still throws',
        () async {
      final places = RecordingPlacesService(
        (_) => throw PlacesException('Nearby search failed: offline'),
      );

      await expectLater(
        _discoverRoad(FakeOsmRpc.rows(const []), places),
        throwsA(isA<PlaceSearchUnavailableException>()),
      );
    });

    test('cancelled during the OSM call: no Google request is made', () async {
      var cancelled = false;
      final rpc = FakeOsmRpc((_, _) {
        cancelled = true;
        return _sightsNear(77.0, 1);
      });
      final places = RecordingPlacesService();
      final discovered = <DiscoveredPlace>[];

      final result = await _discoverRoad(
        rpc,
        places,
        isCancelled: () => cancelled,
        onPlaceDiscovered: discovered.add,
      );

      expect(places.calls, isEmpty);
      expect(discovered, isEmpty);
      expect(result.routes, hasLength(1));
    });

    test('progress counts the OSM call as one step', () async {
      final progress = <(int, int)>[];

      await _discoverRoad(
        FakeOsmRpc.rows(_sightsNear(76.5, 4)),
        RecordingPlacesService(),
        onProbeProgress: (done, total) => progress.add((done, total)),
      );

      expect(progress.first, (0, 1));
      // 3 thin probes x 4 types after the OSM step.
      expect(progress[1], (1, 13));
      expect(progress.last, (13, 13));
    });
  });

  group('OSM first for a city stay', () {
    const city = LatLng(12.3, 76.65);

    Future<RouteDiscoveryResult> discoverCity(
      FakeOsmRpc rpc,
      PlacesService places,
    ) =>
        RouteDiscoveryService(
          FakeDirectionsService(const DirectionsResult(routes: [])),
          places,
          osm: rpc.service(),
        ).discoverAlongRoute(
          origin: city,
          destination: city,
          searchRadiusMeters: 25000,
        );

    List<Map<String, dynamic>> sights(int count) => [
          for (var i = 0; i < count; i++)
            osmRow('osm:n$i', 'City sight $i', 12.3 + i * 0.01, 76.65,
                category: 'museum', sitelinks: 2),
        ];

    test('8+ OSM places: no Google request', () async {
      final rpc = FakeOsmRpc.rows(sights(8));
      final places = RecordingPlacesService();

      final result = await discoverCity(rpc, places);

      expect(rpc.calls.single.function, 'osm_places_nearby');
      expect(rpc.calls.single.params['p_radius_m'], 25000);
      expect(places.calls, isEmpty);
      expect(result.places, hasLength(8));
      expect(result.routes.single.summary, 'City Stay');
    });

    test('fewer than 8: the Google pipeline too, merged', () async {
      final rpc = FakeOsmRpc.rows(sights(3));
      final places = RecordingPlacesService((call) => [
            googlePlace('g-${call.category}', 'Google ${call.category}', 12.25,
                76.6),
          ]);

      final result = await discoverCity(rpc, places);

      expect(places.calls.map((c) => c.category), unorderedEquals(_baseTypes));
      expect(result.places, hasLength(3 + _baseTypes.length));
    });
  });
}
