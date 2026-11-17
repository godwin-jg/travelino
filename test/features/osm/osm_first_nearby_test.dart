import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/explore/presentation/providers/explore_providers.dart';
import 'package:travelino/features/map/data/hidden_gem_service.dart';
import 'package:travelino/features/map/presentation/providers/discovery_providers.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';

import 'osm_fakes.dart';

const _lat = 12.30;
const _lng = 76.65;

List<Map<String, dynamic>> _sights(
  int count, {
  String category = 'museum',
  String? kind,
  int sitelinks = 1,
}) =>
    [
      for (var i = 0; i < count; i++)
        osmRow('osm:n$i', '$category sight $i', _lat + i * 0.01, _lng,
            category: category, kind: kind, sitelinks: sitelinks),
    ];

void main() {
  setUpAll(() {
    dotenv.testLoad(fileInput: 'GOOGLE_MAPS_API_KEY=test\n');
  });

  group('Explore: OSM first, Google below 8 places', () {
    test('8 or more OSM places: Google is not called', () async {
      final rpc = FakeOsmRpc.rows(_sights(8));
      final places = RecordingPlacesService();

      final result = await exploreNearbyPlaces(
        places: places,
        osm: rpc.service(),
        lat: _lat,
        lng: _lng,
      );

      expect(places.calls, isEmpty);
      expect(result, hasLength(8));
      expect(result.every(OsmPlaceMaps.isOsm), isTrue);
      final call = rpc.calls.single;
      expect(call.function, 'osm_places_nearby');
      expect(call.params['p_radius_m'], 30000);
      // "All" asks every category.
      expect(call.params.containsKey('p_categories'), isFalse);
    });

    test('fewer than 8: Google too, merged and deduplicated', () async {
      final rpc = FakeOsmRpc.rows([
        osmRow('osm:w1', 'Mysore Palace', 12.3052, 76.6560,
            kind: 'palace', sitelinks: 29),
        ..._sights(2),
      ]);
      final places = RecordingPlacesService((_) => [
            googlePlace('g-palace', 'Mysore Palace', 12.3053, 76.6561,
                rating: 4.6, reviews: 120000),
            googlePlace('g-zoo', 'Mysore Zoo', 12.3007, 76.6675,
                rating: 4.4, reviews: 60000),
          ]);

      final result = await exploreNearbyPlaces(
        places: places,
        osm: rpc.service(),
        lat: _lat,
        lng: _lng,
      );

      expect(places.calls.single.types, ['tourist_attraction']);
      expect(places.calls.single.radius, 30000);
      final ids = result.map((p) => p['place_id']).toList();
      // The palace once, as the OSM entry with Google's rating.
      expect(ids, containsAll(['osm:w1', 'g-zoo', 'osm:n0', 'osm:n1']));
      expect(ids, isNot(contains('g-palace')));
      expect(result.first['place_id'], 'osm:w1');
      expect(result.first['rating'], 4.6);
    });

    test('Foodie goes straight to Google (no food in the OSM table)',
        () async {
      final rpc = FakeOsmRpc.rows(_sights(20));
      final places = RecordingPlacesService(
        (_) => [googlePlace('g-dosa', 'Dosa Corner', 12.3, 76.65)],
      );

      final result = await exploreNearbyPlaces(
        places: places,
        osm: rpc.service(),
        lat: _lat,
        lng: _lng,
        vibe: 'Foodie',
      );

      expect(rpc.calls, isEmpty);
      expect(places.calls.single.types, ['restaurant', 'cafe']);
      expect(result.single['place_id'], 'g-dosa');
    });

    test('a vibe filters by category on the server', () async {
      final rpc = FakeOsmRpc.rows(_sights(8, category: 'temple'));

      await exploreNearbyPlaces(
        places: RecordingPlacesService(),
        osm: rpc.service(),
        lat: _lat,
        lng: _lng,
        vibe: 'Spiritual',
      );

      expect(rpc.calls.single.params['p_categories'], ['temple']);
    });

    test('Heritage asks for museums and heritage kinds (forts are filed '
        "under 'viewpoint')", () async {
      final rpc = FakeOsmRpc.rows([
        ..._sights(5, category: 'viewpoint', kind: 'fort'),
        ..._sights(3, category: 'museum', kind: 'museum')
            .map((r) => {...r, 'id': '${r['id']}m'}),
        // The fake returns every row; the device filter still applies.
        osmRow('osm:z', 'City Zoo', 12.2, 76.6, category: 'park', kind: 'zoo'),
      ]);
      final places = RecordingPlacesService();

      final result = await exploreNearbyPlaces(
        places: places,
        osm: rpc.service(),
        lat: _lat,
        lng: _lng,
        vibe: 'Heritage',
      );

      final params = rpc.calls.single.params;
      // The RPC matches category or kind: both go in p_categories.
      expect(params['p_categories'], containsAll(['museum', 'fort', 'palace']));
      expect(params['p_limit'], 60);
      expect(result.map((p) => p['place_id']), isNot(contains('osm:z')));
      expect(result, hasLength(8));
      expect(result.where((p) => OsmPlaceMaps.displayLabel(p) == 'Heritage'),
          hasLength(5));
      expect(places.calls, isEmpty);
    });

    test('Scenic keeps real viewpoints, not every viewpoint-filed row',
        () async {
      final rpc = FakeOsmRpc.rows([
        ..._sights(8, category: 'viewpoint', kind: 'viewpoint'),
        osmRow('osm:fort', 'Hill Fort', 12.2, 76.6,
            category: 'viewpoint', kind: 'fort'),
      ]);

      final result = await exploreNearbyPlaces(
        places: RecordingPlacesService(),
        osm: rpc.service(),
        lat: _lat,
        lng: _lng,
        vibe: 'Scenic',
      );

      final params = rpc.calls.single.params;
      expect(params['p_categories'], containsAll(['viewpoint', 'beach']));
      // 'viewpoint' also pulls in forts etc.: more rows, filtered here.
      expect(params['p_limit'], OsmPlacesService.maxLimit);
      expect(result.map((p) => p['place_id']), isNot(contains('osm:fort')));
      expect(result, hasLength(8));
    });

    test('OSM down: the Google list exactly as before', () async {
      final google = [
        googlePlace('g1', 'One', 12.3, 76.6),
        googlePlace('g2', 'Two', 12.4, 76.7, rating: 4.9, reviews: 90000),
      ];
      final places = RecordingPlacesService((_) => google);

      final result = await exploreNearbyPlaces(
        places: places,
        osm: FakeOsmRpc.failing().service(),
        lat: _lat,
        lng: _lng,
      );

      expect(identical(result, google), isTrue);
    });

    test('Google down: the few OSM places rather than an error', () async {
      final places = RecordingPlacesService(
        (_) => throw PlacesException('Nearby search failed: offline'),
      );

      final result = await exploreNearbyPlaces(
        places: places,
        osm: FakeOsmRpc.rows(_sights(3)).service(),
        lat: _lat,
        lng: _lng,
      );

      expect(result, hasLength(3));
    });

    test('Google down and no OSM places: the error is surfaced', () async {
      final places = RecordingPlacesService(
        (_) => throw PlacesException('Nearby search failed: offline'),
      );

      await expectLater(
        exploreNearbyPlaces(
          places: places,
          osm: FakeOsmRpc.rows(const []).service(),
          lat: _lat,
          lng: _lng,
        ),
        throwsA(isA<PlacesException>()),
      );
    });
  });

  group('Trip map nearby sheet: OSM first per category chip', () {
    test('a sight category asks OSM for that category', () async {
      final rpc = FakeOsmRpc.rows(_sights(8, category: 'temple'));
      final places = RecordingPlacesService();

      final result = await nearbyPlacesFor(
        places: places,
        osm: rpc.service(),
        query: nearbyQueryFor(lat: _lat, lng: _lng, category: 'temple'),
      );

      expect(rpc.calls.single.params['p_categories'], ['temple']);
      expect(rpc.calls.single.params['p_radius_m'], 50000);
      expect(places.calls, isEmpty);
      expect(result, hasLength(8));
    });

    test('food, fuel, lodging...: Google only', () async {
      final rpc = FakeOsmRpc.rows(_sights(20));
      final places = RecordingPlacesService();

      for (final category in ['restaurant', 'petrol_station', 'hotel']) {
        await nearbyPlacesFor(
          places: places,
          osm: rpc.service(),
          query: nearbyQueryFor(lat: _lat, lng: _lng, category: category),
        );
      }

      expect(rpc.calls, isEmpty);
      expect(places.calls.map((c) => c.category),
          ['restaurant', 'petrol_station', 'hotel']);
    });

    test('thin OSM: Google for the same chip', () async {
      final places = RecordingPlacesService(
        (_) => [googlePlace('g1', 'Lake View', 12.2, 76.6)],
      );

      final result = await nearbyPlacesFor(
        places: places,
        osm: FakeOsmRpc.rows(_sights(2, category: 'viewpoint')).service(),
        query: nearbyQueryFor(lat: _lat, lng: _lng, category: 'viewpoint'),
      );

      expect(places.calls.single.category, 'viewpoint');
      expect(places.calls.single.radius, 50000);
      expect(result, hasLength(3));
    });
  });

  group('Tourist / Local / All modes with OSM places', () {
    final service = HiddenGemService();
    Map<String, dynamic> osmEntry(String id, int sitelinks) =>
        OsmPlace.fromRow(osmRow(id, 'Sight $id', 12.3, 76.6,
                sitelinks: sitelinks))!
            .toPlaceMap();

    final famous = osmEntry('osm:famous', 25);
    final gem = osmEntry('osm:gem', 0);
    final popular =
        googlePlace('g-popular', 'Popular', 12.3, 76.6, rating: 4.5, reviews: 9000);
    final hidden =
        googlePlace('g-hidden', 'Hidden', 12.3, 76.6, rating: 4.8, reviews: 40);
    final all = [gem, popular, famous, hidden];

    test('Tourist keeps famous places, most popular first', () {
      final result = filterNearbyPlaces(all, DiscoveryMode.tourist, service);
      expect(result.map((p) => p['place_id']), ['osm:famous', 'g-popular']);
    });

    test('Local keeps hidden gems of both sources', () {
      final result = filterNearbyPlaces(all, DiscoveryMode.local, service);
      expect(result.map((p) => p['place_id']),
          unorderedEquals(['osm:gem', 'g-hidden']));
    });

    test('All keeps everything', () {
      final result = filterNearbyPlaces(all, DiscoveryMode.all, service);
      expect(result, hasLength(4));
    });

    test('Google-only lists are filtered exactly as before', () {
      final result = filterNearbyPlaces(
        [hidden, popular],
        DiscoveryMode.tourist,
        service,
      );
      expect(result.map((p) => p['place_id']), ['g-popular']);
    });
  });
}
