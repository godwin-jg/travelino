import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';

import '../../features/osm/osm_fakes.dart';

void main() {
  group('OsmPlacesService.nearby: RPC mapping', () {
    test('calls osm_places_nearby with the contract parameters', () async {
      final rpc = FakeOsmRpc.rows(const []);

      await rpc.service().nearby(
            lat: 12.3456,
            lng: 76.6543,
            radiusMeters: 30000.4,
            categories: const ['Temple', 'museum', 'temple'],
            limit: 60,
          );

      final call = rpc.calls.single;
      expect(call.function, 'osm_places_nearby');
      expect(call.params, {
        // Snapped to the 0.01° cache cell.
        'p_lat': 12.35,
        'p_lng': 76.65,
        'p_radius_m': 30000,
        // Sorted, de-duplicated, lower-case.
        'p_categories': ['museum', 'temple'],
        'p_limit': 60,
      });
      expect(call.params['p_radius_m'], isA<int>());
    });

    test('omits p_categories for every category, clamps radius and limit',
        () async {
      final rpc = FakeOsmRpc.rows(const []);

      await rpc.service().nearby(
            lat: -33.8688,
            lng: -151.2093,
            radiusMeters: 80000,
            limit: 1000,
          );

      final params = rpc.calls.single.params;
      expect(params.containsKey('p_categories'), isFalse);
      expect(params['p_radius_m'], OsmPlacesService.maxNearbyRadiusMeters);
      expect(params['p_limit'], OsmPlacesService.maxLimit);
      // Southern / western hemispheres snap the same way.
      expect(params['p_lat'], -33.87);
      expect(params['p_lng'], -151.21);
    });

    test('an empty category list asks nothing', () async {
      final rpc = FakeOsmRpc.rows(const []);

      final result = await rpc.service().nearby(
            lat: 12,
            lng: 76,
            radiusMeters: 5000,
            categories: const [],
          );

      expect(result, isEmpty);
      expect(rpc.calls, isEmpty);
    });

    test('maps rows to OSM DiscoveredPlaces', () async {
      final rpc = FakeOsmRpc.rows([
        {
          ...osmRow(
            'osm:w656323590',
            'ಮೈಸೂರು ಅರಮನೆ',
            12.3052544,
            76.6560736,
            nameEn: 'Mysore Palace',
            category: 'other',
            kind: 'palace',
            sitelinks: 29,
            importance: 0.93,
            description: 'palace in Mysore, India',
            imageUrl: 'https://upload.wikimedia.org/wikipedia/commons/thumb/a/a4/'
                'Mysore_Palace_Morning.jpg/960px-Mysore_Palace_Morning.jpg',
            imageAuthor: 'Muhammad Mahdi Karim',
            imageLicense: 'CC BY-SA 4.0',
            wikipedia: 'en:Mysore Palace',
            distanceM: 1234.5,
          ),
          'unknown_column': 'ignored',
        },
      ]);

      final places = await rpc.service().nearby(
            lat: 12.3,
            lng: 76.65,
            radiusMeters: 25000,
          );

      final p = places.single;
      expect(p.placeId, 'osm:w656323590');
      expect(p.source, DiscoveredPlace.sourceOsm);
      expect(p.isOsm, isTrue);
      // English name as the title, the local one as the secondary line.
      expect(p.name, 'Mysore Palace');
      expect(p.localName, 'ಮೈಸೂರು ಅರಮನೆ');
      expect(p.lat, 12.3052544);
      expect(p.lng, 76.6560736);
      expect(p.category, 'landmark');
      expect(p.displayCategory, 'Heritage & Landmarks');
      expect(p.kind, 'palace');
      expect(p.sitelinks, 29);
      expect(p.importance, closeTo(0.93, 1e-9));
      expect(p.description, 'palace in Mysore, India');
      expect(p.wikipedia, 'en:Mysore Palace');
      expect(p.imageUrl, contains('Mysore_Palace_Morning.jpg'));
      expect(p.imageCredit?.author, 'Muhammad Mahdi Karim');
      expect(p.imageCredit?.license, 'CC BY-SA 4.0');
      expect(p.imageCredit?.pageUrl, startsWith('https://commons.wikimedia.org/'));
      expect(p.imageCredit?.text,
          'Photo: Muhammad Mahdi Karim, CC BY-SA 4.0 · Wikimedia Commons');
      expect(p.distanceFromRouteKm, closeTo(1.2345, 1e-9));
      // No Google data at all.
      expect(p.rating, isNull);
      expect(p.userRatingsTotal, isNull);
      expect(p.photoReference, isNull);
      // The Commons photo is used as is: no Place Photo URL, no Google cost.
      expect(p.photoUrl, p.imageUrl);
    });

    test('parses leniently and skips malformed rows', () async {
      final rpc = FakeOsmRpc((_, _) => <Object?>[
        // Numbers as strings, an id without the prefix, a same English name.
        {
          'id': 'n42',
          'name': 'Hampi',
          'name_en': 'Hampi',
          'lat': '15.335',
          'lng': '76.46',
          'category': 'WATERFALL',
          'sitelinks': '7',
          'importance': 3.5,
          'image_url': 'http://insecure.example/x.jpg',
        },
        {'id': 'osm:n1', 'name': 'No position'},
        {'name': 'No id', 'lat': 1, 'lng': 2},
        {'id': 'osm:n2', 'lat': 1, 'lng': 2},
        {'id': 'osm:n3', 'name': 'Off the globe', 'lat': 95, 'lng': 2},
        'not a row',
        {
          'id': 'osm:n4',
          'name': 'Unknown category',
          'lat': 1,
          'lng': 2,
          'category': 'casino',
        },
      ]);

      final places = await rpc.service().nearby(
            lat: 15,
            lng: 76,
            radiusMeters: 50000,
          );

      expect(places.map((p) => p.placeId), ['osm:n42', 'osm:n4']);
      final hampi = places.first;
      expect(hampi.lat, 15.335);
      expect(hampi.sitelinks, 7);
      // Clamped to 0..1.
      expect(hampi.importance, 1.0);
      // Same name in both: no secondary line.
      expect(hampi.localName, isNull);
      expect(hampi.category, 'nature');
      // Only https photos are shown.
      expect(hampi.imageUrl, isNull);
      expect(places.last.category, 'attraction');
    });

    test('a failed call throws OsmPlacesException', () async {
      final rpc = FakeOsmRpc.failing();

      await expectLater(
        rpc.service().nearby(lat: 1, lng: 2, radiusMeters: 1000),
        throwsA(isA<OsmPlacesException>()),
      );
    });

    test('an unexpected response throws, null means no rows', () async {
      final notRows = FakeOsmRpc((_, _) => {'error': 'x'});
      await expectLater(
        notRows.service().nearby(lat: 1, lng: 2, radiusMeters: 1000),
        throwsA(isA<OsmPlacesException>()),
      );

      final empty = FakeOsmRpc((_, _) => null);
      expect(
        await empty.service().nearby(lat: 1, lng: 2, radiusMeters: 1000),
        isEmpty,
      );
    });

    test('a call that hangs times out as an OsmPlacesException', () async {
      final service = OsmPlacesService(
        rpc: (_, _) => Completer<Object?>().future,
        timeout: const Duration(milliseconds: 20),
      );

      await expectLater(
        service.nearby(lat: 1, lng: 2, radiusMeters: 1000),
        throwsA(isA<OsmPlacesException>()),
      );
    });
  });

  group('OsmPlacesService.alongRoute: RPC mapping', () {
    test('sends the sampled points as [[lat, lng], ...]', () async {
      final rpc = FakeOsmRpc.rows([
        osmRow('osm:n1', 'Viewpoint', 12.1, 76.5,
            category: 'viewpoint', distanceM: 800, routeIndex: 3),
      ]);

      final places = await rpc.service().alongRoute(
        points: const [
          LatLng(12.123456789, 76.987654321),
          LatLng(12.2, 77.0),
        ],
        bufferMeters: 25000,
        categories: const ['viewpoint'],
      );

      final call = rpc.calls.single;
      expect(call.function, 'osm_places_along_route');
      expect(call.params, {
        'p_points': [
          [12.12346, 76.98765],
          [12.2, 77.0],
        ],
        'p_buffer_m': 25000,
        'p_categories': ['viewpoint'],
        'p_limit': 150,
      });
      expect(places.single.placeId, 'osm:n1');
      expect(places.single.distanceFromRouteKm, closeTo(0.8, 1e-9));
    });

    test('at most 300 points (first and last kept), buffer clamped',
        () async {
      final rpc = FakeOsmRpc.rows(const []);
      final points = [
        for (var i = 0; i < 500; i++) LatLng(10 + i * 0.01, 76),
      ];

      await rpc.service().alongRoute(points: points, bufferMeters: 90000);

      final params = rpc.calls.single.params;
      final sent = params['p_points'] as List;
      expect(sent, hasLength(OsmPlacesService.maxRoutePoints));
      expect(sent.first, [10.0, 76.0]);
      expect(sent.last, [14.99, 76.0]);
      expect(params['p_buffer_m'], OsmPlacesService.maxRouteBufferMeters);
      expect(params.containsKey('p_categories'), isFalse);
    });

    test('no points, no call', () async {
      final rpc = FakeOsmRpc.rows(const []);

      final places =
          await rpc.service().alongRoute(points: const [], bufferMeters: 1000);

      expect(places, isEmpty);
      expect(rpc.calls, isEmpty);
    });
  });

  group('OsmPlacesService cache', () {
    test('the same cell, radius and categories reuse one call', () async {
      final rpc = FakeOsmRpc.rows([osmRow('osm:n1', 'A', 12.3, 76.6)]);
      final service = rpc.service();

      final first =
          await service.nearby(lat: 12.3001, lng: 76.6001, radiusMeters: 30000);
      // A few hundred metres away: the same 0.01° cell.
      final second =
          await service.nearby(lat: 12.3021, lng: 76.6031, radiusMeters: 30000);

      expect(rpc.calls, hasLength(1));
      expect(second.single.placeId, first.single.placeId);
    });

    test('another cell, radius or category set is a new call', () async {
      final rpc = FakeOsmRpc.rows(const []);
      final service = rpc.service();

      await service.nearby(lat: 12.3, lng: 76.6, radiusMeters: 30000);
      await service.nearby(lat: 12.4, lng: 76.6, radiusMeters: 30000);
      await service.nearby(lat: 12.3, lng: 76.6, radiusMeters: 20000);
      await service.nearby(
        lat: 12.3,
        lng: 76.6,
        radiusMeters: 30000,
        categories: const ['temple'],
      );
      // The same category in another case: cached.
      await service.nearby(
        lat: 12.3,
        lng: 76.6,
        radiusMeters: 30000,
        categories: const ['TEMPLE'],
      );

      expect(rpc.calls, hasLength(4));
    });

    test('concurrent identical calls share one request', () async {
      final gate = Completer<Object?>();
      final rpc = FakeOsmRpc((_, _) => gate.future);
      final service = rpc.service();

      final a = service.nearby(lat: 1, lng: 2, radiusMeters: 1000);
      final b = service.nearby(lat: 1, lng: 2, radiusMeters: 1000);
      gate.complete([osmRow('osm:n1', 'A', 1, 2)]);

      expect((await a).single.placeId, 'osm:n1');
      expect((await b).single.placeId, 'osm:n1');
      expect(rpc.calls, hasLength(1));
    });

    test('a failure is not cached', () async {
      var fail = true;
      final rpc = FakeOsmRpc((_, _) {
        if (fail) throw StateError('offline');
        return [osmRow('osm:n1', 'A', 1, 2)];
      });
      final service = rpc.service();

      await expectLater(
        service.nearby(lat: 1, lng: 2, radiusMeters: 1000),
        throwsA(isA<OsmPlacesException>()),
      );
      fail = false;
      final places = await service.nearby(lat: 1, lng: 2, radiusMeters: 1000);

      expect(places, hasLength(1));
      expect(rpc.calls, hasLength(2));
    });

    test('entries expire after an hour', () async {
      var now = DateTime(2026, 11, 17, 12);
      final rpc = FakeOsmRpc.rows(const []);
      final service = rpc.service(clock: () => now);

      await service.nearby(lat: 1, lng: 2, radiusMeters: 1000);
      now = now.add(const Duration(minutes: 59));
      await service.nearby(lat: 1, lng: 2, radiusMeters: 1000);
      now = now.add(const Duration(minutes: 2));
      await service.nearby(lat: 1, lng: 2, radiusMeters: 1000);

      expect(rpc.calls, hasLength(2));
    });

    test('along-route results are cached per points, buffer and categories',
        () async {
      final rpc = FakeOsmRpc.rows(const []);
      final service = rpc.service();
      const route = [LatLng(12, 76), LatLng(12, 76.5)];

      await service.alongRoute(points: route, bufferMeters: 25000);
      await service.alongRoute(points: route, bufferMeters: 25000);
      await service.alongRoute(points: route, bufferMeters: 20000);
      await service.alongRoute(
        points: const [LatLng(12, 76), LatLng(12, 76.6)],
        bufferMeters: 25000,
      );

      expect(rpc.calls, hasLength(3));
    });
  });

  group('categories as the import files them', () {
    // tool/osm_import.py puts forts, palaces, lakes and generic attractions
    // under 'viewpoint' and always sets the kind: the kind decides.
    test('the kind decides the discovery category', () {
      String of(String category, String? kind) =>
          OsmCategories.discoveryCategory(category, kind);
      expect(of('viewpoint', 'palace'), 'landmark');
      expect(of('viewpoint', 'fort'), 'landmark');
      expect(of('viewpoint', 'lake'), 'nature');
      expect(of('viewpoint', 'viewpoint'), 'nature');
      expect(of('viewpoint', 'attraction'), 'attraction');
      expect(of('temple', 'mosque'), 'temple');
      expect(of('park', 'zoo'), 'attraction');
      expect(of('museum', 'aquarium'), 'attraction');
      expect(of('museum', 'gallery'), 'museum');
      expect(of('park', 'national_park'), 'park');
      expect(of('mountain', 'cave'), 'nature');
      expect(of('other', 'hot_spring'), 'nature');
      // Unknown kind: by category.
      expect(of('temple', null), 'temple');
      expect(of('waterfall', 'something_new'), 'nature');
      expect(of('other', null), 'attraction');
    });

    test('labels and stop categories', () {
      expect(OsmCategories.displayLabel('viewpoint', 'palace'), 'Heritage');
      expect(OsmCategories.displayLabel('park', 'garden'), 'Park');
      expect(OsmCategories.kindLabel('archaeological_site'),
          'Archaeological site');
      // Every table category is a valid stops.category.
      for (final c in OsmCategories.sightCategories) {
        expect(OsmCategories.stopCategory(c), c);
      }
      expect(OsmCategories.stopCategory('cafe'), 'other');
    });

    test('a filter sends categories and kinds; the RPC matches either', () {
      const heritage = OsmCategoryFilter(
        categories: {'museum'},
        kinds: {'fort', 'palace'},
      );
      expect(heritage.rpcCategories, ['fort', 'museum', 'palace']);
      expect(heritage.filtersOnDevice, isFalse);
      // A kind named like a category ('viewpoint') also pulls in that
      // category on the server: filtered on the device.
      const scenic = OsmCategoryFilter(
        categories: {'beach'},
        kinds: {'viewpoint', 'lake'},
      );
      expect(scenic.filtersOnDevice, isTrue);
      final fort = OsmPlace.fromRow(
          osmRow('osm:w1', 'Fort', 1, 2, category: 'viewpoint', kind: 'fort'))!;
      final view = OsmPlace.fromRow(osmRow('osm:n2', 'Sunset Point', 1, 2,
          category: 'viewpoint', kind: 'viewpoint'))!;
      expect(scenic.accepts(fort), isFalse);
      expect(scenic.accepts(view), isTrue);
      expect(OsmCategoryFilter.all.rpcCategories, isNull);
      expect(OsmCategoryFilter.all.accepts(fort), isTrue);
    });

    test('trip vibes: the union of their filters, else everything', () {
      final temple = OsmPlace.fromRow(osmRow('osm:n1', 'Temple', 1, 2,
          category: 'temple', kind: 'temple'))!;
      final fort = OsmPlace.fromRow(
          osmRow('osm:w2', 'Fort', 1, 2, category: 'viewpoint', kind: 'fort'))!;
      final lake = OsmPlace.fromRow(
          osmRow('osm:w3', 'Lake', 1, 2, category: 'viewpoint', kind: 'lake'))!;

      final spiritual = OsmCategoryFilter.forVibes(['Spiritual', 'Offbeat']);
      expect(spiritual.accepts(temple), isTrue);
      expect(spiritual.accepts(fort), isFalse);

      final both = OsmCategoryFilter.forVibes(['spiritual', 'SCENIC']);
      expect(both.accepts(temple), isTrue);
      expect(both.accepts(lake), isTrue);
      expect(both.accepts(fort), isFalse);

      // Vibes without OSM rows of their own want everything.
      expect(OsmCategoryFilter.forVibes(['Offbeat', 'Foodie']).isAll, isTrue);
      expect(OsmCategoryFilter.forVibes(const []).isAll, isTrue);
    });
  });

  group('OsmPlace.toPlaceMap', () {
    test('a Nearby-shaped map with the OSM fields', () {
      final place = OsmPlace.fromRow(osmRow(
        'osm:n7',
        'जंतर मंतर',
        26.9247,
        75.8246,
        nameEn: 'Jantar Mantar',
        category: 'museum',
        kind: 'museum',
        sitelinks: 40,
        imageUrl: 'https://upload.wikimedia.org/wikipedia/commons/a/ab/J.jpg',
        imageLicense: 'CC BY 4.0',
        wikipedia: 'en:Jantar Mantar, Jaipur',
      ))!;

      final map = place.toPlaceMap();

      expect(map['place_id'], 'osm:n7');
      expect(map['name'], 'Jantar Mantar');
      expect(map['local_name'], 'जंतर मंतर');
      expect(map['geometry'], {
        'location': {'lat': 26.9247, 'lng': 75.8246},
      });
      expect(OsmPlaceMaps.isOsm(map), isTrue);
      expect(OsmPlaceMaps.stopCategory(map), 'museum');
      expect(OsmPlaceMaps.displayLabel(map), 'Museum');
      expect(OsmPlaceMaps.imageUrl(map), endsWith('/J.jpg'));
      expect(OsmPlaceMaps.imageCredit(map)?.license, 'CC BY 4.0');
      // No Google keys: nothing reads it as a Google result.
      expect(map.containsKey('photos'), isFalse);
      expect(map.containsKey('rating'), isFalse);

      final back = OsmPlaceMaps.toDiscoveredPlace(map);
      expect(back.placeId, 'osm:n7');
      expect(back.isOsm, isTrue);
      expect(back.localName, 'जंतर मंतर');
      expect(back.sitelinks, 40);
      expect(back.isMustVisit, isTrue);
    });
  });
}
