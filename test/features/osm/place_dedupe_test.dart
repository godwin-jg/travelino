import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/features/ai/data/place_dedupe.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/shared/models/photo_credit.dart';

import 'osm_fakes.dart';

/// Degrees of latitude per metre (north-south offsets).
const _degPerMeter = 1 / 111195.0;

DiscoveredPlace _osm(
  String id,
  String name,
  double lat,
  double lng, {
  String? localName,
  String category = 'landmark',
  String? kind,
  String? wikipedia,
  String? imageUrl,
  int sitelinks = 3,
}) =>
    DiscoveredPlace(
      placeId: id,
      name: name,
      localName: localName,
      lat: lat,
      lng: lng,
      category: category,
      kind: kind,
      wikipedia: wikipedia,
      imageUrl: imageUrl,
      imageCredit: imageUrl == null
          ? null
          : const PhotoCredit(author: 'A. Author', license: 'CC BY-SA 4.0'),
      sitelinks: sitelinks,
      importance: 0.3,
      onRouteIndices: const [0],
      distanceFromRouteKm: 2,
      source: DiscoveredPlace.sourceOsm,
    );

DiscoveredPlace _google(
  String id,
  String name,
  double lat,
  double lng, {
  double rating = 4.6,
  int reviews = 90000,
  String? photoRef = 'google-photo',
  List<String>? hours,
}) =>
    DiscoveredPlace(
      placeId: id,
      name: name,
      lat: lat,
      lng: lng,
      category: 'attraction',
      rating: rating,
      userRatingsTotal: reviews,
      photoReference: photoRef,
      openNow: true,
      priceLevel: 1,
      openingHoursText: hours,
      onRouteIndices: const [1],
      distanceFromRouteKm: 1.5,
    );

bool _same(DiscoveredPlace osm, DiscoveredPlace google) =>
    PlaceDedupe.sameOsmAndGoogle(DedupeKey.of(osm), DedupeKey.of(google));

void main() {
  group('PlaceDedupe.normalizeName', () {
    test('case, punctuation and spacing do not matter', () {
      expect(PlaceDedupe.normalizeName('  Mysore   Palace! '), 'mysore palace');
      expect(PlaceDedupe.normalizeName("St. Philomena's Church"),
          'st philomena s church');
    });

    test('keeps every script and its combining marks', () {
      expect(PlaceDedupe.normalizeName('ಮೈಸೂರು ಅರಮನೆ'), 'ಮೈಸೂರು ಅರಮನೆ');
      expect(PlaceDedupe.normalizeName('हवा महल'), 'हवा महल');
      expect(PlaceDedupe.normalizeName('Château de Versailles'),
          'château de versailles');
      expect(PlaceDedupe.normalizeName('東京タワー'), '東京タワー');
    });
  });

  group('OSM vs Google', () {
    const lat = 12.3052;
    const lng = 76.6560;

    test('same name within 150 m: one place', () {
      final osm = _osm('osm:w1', 'Mysore Palace', lat, lng);
      expect(
        _same(osm, _google('g1', 'MYSORE PALACE', lat + 140 * _degPerMeter, lng)),
        isTrue,
      );
      expect(
        _same(osm, _google('g1', 'Mysore Palace', lat + 170 * _degPerMeter, lng)),
        isFalse,
      );
    });

    test('an OSM area (park, fort...) matches a same-name pin up to 1 km', () {
      final park = _osm('osm:w2', 'Brindavan Gardens', 12.4281, 76.5738,
          category: 'park', kind: 'garden');
      expect(
        _same(park,
            _google('g2', 'Brindavan Gardens', 12.4281 + 800 * _degPerMeter, 76.5738)),
        isTrue,
      );
      expect(
        _same(park,
            _google('g2', 'Brindavan Gardens', 12.4281 + 1200 * _degPerMeter, 76.5738)),
        isFalse,
      );
    });

    test('within 40 m any names match', () {
      final osm = _osm('osm:n3', 'Amba Vilas', lat, lng);
      expect(
        _same(osm, _google('g3', 'Mysore Palace', lat + 35 * _degPerMeter, lng)),
        isTrue,
      );
      expect(
        _same(osm, _google('g3', 'Mysore Palace', lat + 60 * _degPerMeter, lng)),
        isFalse,
      );
    });

    test('the English and the local OSM names both count', () {
      final osm = _osm('osm:w4', 'Mysore Palace', lat, lng,
          localName: 'ಮೈಸೂರು ಅರಮನೆ');
      expect(
        _same(osm, _google('g4', 'ಮೈಸೂರು ಅರಮನೆ', lat + 100 * _degPerMeter, lng)),
        isTrue,
      );
      expect(
        _same(osm, _google('g4', 'Mysore Palace', lat + 100 * _degPerMeter, lng)),
        isTrue,
      );
    });

    test('a multi-word name contained in the other matches; one word does not',
        () {
      final temple = _osm('osm:r5', 'Sri Chamundeshwari Temple', 12.2724, 76.6707,
          category: 'temple');
      expect(
        _same(temple,
            _google('g5', 'Chamundeshwari Temple', 12.2724 + 120 * _degPerMeter, 76.6707)),
        isTrue,
      );
      final shiva = _osm('osm:n6', 'Old Shiva Temple', 12.1, 76.1,
          category: 'temple');
      expect(
        _same(shiva, _google('g6', 'Temple', 12.1 + 120 * _degPerMeter, 76.1)),
        isFalse,
      );
    });
  });

  group('food, lodging, shops and stops need an equal name', () {
    const lat = 12.3052;
    const lng = 76.6560;
    final palace = _osm('osm:w1', 'Mysore Palace', lat, lng);

    test('isNonSight', () {
      expect(PlaceDedupe.isNonSight(['restaurant', 'food', 'establishment']),
          isTrue);
      expect(PlaceDedupe.isNonSight(['lodging']), isTrue);
      expect(PlaceDedupe.isNonSight(['cafe', 'tourist_attraction']), isFalse);
      expect(PlaceDedupe.isNonSight(['museum', 'point_of_interest']), isFalse);
      expect(PlaceDedupe.isNonSight(const []), isFalse);
    });

    test('a cafe 20 m from the palace centre is not the palace', () {
      final cafe = DedupeKey.of(
        _google('g-cafe', 'Palace Cafe', lat + 20 * _degPerMeter, lng),
        exactNameOnly: true,
      );
      expect(PlaceDedupe.sameOsmAndGoogle(DedupeKey.of(palace), cafe), isFalse);
    });

    test('"Mysore Palace Restaurant" is not the palace either', () {
      final restaurant = DedupeKey.of(
        _google('g-r', 'Mysore Palace Restaurant', lat + 50 * _degPerMeter, lng),
        exactNameOnly: true,
      );
      expect(PlaceDedupe.sameOsmAndGoogle(DedupeKey.of(palace), restaurant),
          isFalse);
      // Only an equal name within the same-name distance matches.
      final same = DedupeKey.of(
        _google('g-s', 'Mysore Palace', lat + 50 * _degPerMeter, lng),
        exactNameOnly: true,
      );
      expect(PlaceDedupe.sameOsmAndGoogle(DedupeKey.of(palace), same), isTrue);
    });

    test('mergePlaceMaps keeps a hotel next to a sight apart', () {
      final sight = OsmPlace.fromRow(osmRow(
              'osm:w1', 'Mysore Palace', lat, lng,
              kind: 'palace', sitelinks: 29))!
          .toPlaceMap();
      final merged = mergePlaceMaps(osm: [
        sight,
      ], google: [
        googlePlace('g-hotel', 'Palace View Hotel', lat + 15 * _degPerMeter,
            lng, types: ['lodging', 'point_of_interest']),
      ]);
      expect(merged.map((p) => p['place_id']),
          unorderedEquals(['osm:w1', 'g-hotel']));
      expect(merged.firstWhere((p) => p['place_id'] == 'osm:w1')['rating'],
          isNull);
    });
  });

  group('OSM vs OSM', () {
    test('the same Wikipedia article is one place, however far apart', () {
      final node = DedupeKey(
        names: const ['Ranganathittu Bird Sanctuary'],
        lat: 12.4238,
        lng: 76.6553,
        wikipedia: 'en:Ranganathittu Bird Sanctuary',
      );
      final relation = DedupeKey(
        names: const ['Ranganathittu Bird Sanctuary (protected area)'],
        lat: 12.3974,
        lng: 76.6890,
        wikipedia: 'https://en.wikipedia.org/wiki/Ranganathittu_Bird_Sanctuary',
      );
      expect(PlaceDedupe.sameOsmPlaces(node, relation), isTrue);
    });

    test('different names 30 m apart stay two places (a shrine in a fort)',
        () {
      const fort = DedupeKey(names: ['Chitradurga Fort'], lat: 14.2, lng: 76.4);
      final shrine = DedupeKey(
        names: const ['Hidimbeshwara Temple'],
        lat: 14.2 + 30 * _degPerMeter,
        lng: 76.4,
      );
      expect(PlaceDedupe.sameOsmPlaces(fort, shrine), isFalse);
    });

    test('dedupeOsm keeps the first (most important) row of a group', () {
      final rows = [
        _osm('osm:w151380454', 'Brindavan Gardens', 12.4281, 76.5738,
            wikipedia: 'en:Brindavan Gardens'),
        _osm('osm:w151380456', 'Brindavan Gardens', 12.4209, 76.5744,
            wikipedia: 'en:Brindavan Gardens'),
        _osm('osm:n9', 'KRS Dam', 12.4244, 76.5722),
      ];

      final kept = PlaceDedupe.dedupeOsm(rows, DedupeKey.of);

      expect(kept.map((p) => p.placeId), ['osm:w151380454', 'osm:n9']);
    });
  });

  group('merging a Google match into the OSM place', () {
    test('keeps the OSM id, names, photo and credit; takes rating and hours',
        () {
      final osm = _osm('osm:w1', 'Mysore Palace', 12.3052, 76.6560,
          localName: 'ಮೈಸೂರು ಅರಮನೆ',
          imageUrl: 'https://upload.wikimedia.org/wikipedia/commons/a/a4/M.jpg');
      final google = _google('ChIJpalace', 'Mysore Palace', 12.3053, 76.6561,
          hours: const ['Monday: 10:00 AM – 5:30 PM']);

      final merged = PlaceDedupe.mergeGoogleIntoOsm(osm, google);

      expect(merged.placeId, 'osm:w1');
      expect(merged.isOsm, isTrue);
      expect(merged.name, 'Mysore Palace');
      expect(merged.localName, 'ಮೈಸೂರು ಅರಮನೆ');
      expect(merged.lat, 12.3052);
      expect(merged.imageUrl, osm.imageUrl);
      expect(merged.imageCredit, osm.imageCredit);
      // Google's photo is not used: the OSM one is preferred.
      expect(merged.photoReference, isNull);
      expect(merged.photoUrl, osm.imageUrl);
      expect(merged.rating, 4.6);
      expect(merged.userRatingsTotal, 90000);
      expect(merged.openNow, isTrue);
      expect(merged.priceLevel, 1);
      expect(merged.openingHoursText, ['Monday: 10:00 AM – 5:30 PM']);
      expect(merged.onRouteIndices, [0, 1]);
      expect(merged.distanceFromRouteKm, 1.5);
    });

    test("an OSM place without a photo gets Google's", () {
      final osm = _osm('osm:w1', 'Mysore Palace', 12.3052, 76.6560);

      final merged = PlaceDedupe.mergeGoogleIntoOsm(
        osm,
        _google('ChIJpalace', 'Mysore Palace', 12.3052, 76.6560),
      );

      expect(merged.photoReference, 'google-photo');
      expect(merged.photoUrl, contains('photo_reference=google-photo'));
      expect(merged.photoCredit, isNull);
    });

    test('the Google match with more reviews wins', () {
      final osm = _osm('osm:w1', 'Mysore Palace', 12.3052, 76.6560);
      final once = PlaceDedupe.mergeGoogleIntoOsm(
        osm,
        _google('a', 'Mysore Palace', 12.3052, 76.6560, rating: 4.1, reviews: 50),
      );
      final twice = PlaceDedupe.mergeGoogleIntoOsm(
        once,
        _google('b', 'Mysore Palace', 12.3052, 76.6560, rating: 4.7, reviews: 9000),
      );
      final thrice = PlaceDedupe.mergeGoogleIntoOsm(
        twice,
        _google('c', 'Mysore Palace', 12.3052, 76.6560, rating: 3.9, reviews: 10),
      );

      expect(thrice.rating, 4.7);
      expect(thrice.userRatingsTotal, 9000);
    });

    test('merge: OSM places (deduplicated) first, unmatched Google after', () {
      final merged = PlaceDedupe.merge(
        osm: [
          _osm('osm:w1', 'Mysore Palace', 12.3052, 76.6560),
          _osm('osm:n2', 'St. Philomena\'s Church', 12.3210, 76.6583),
        ],
        google: [
          _google('g-palace', 'Mysore Palace', 12.3054, 76.6561),
          _google('g-zoo', 'Mysore Zoo', 12.3007, 76.6675),
        ],
      );

      expect(merged.map((p) => p.placeId), ['osm:w1', 'osm:n2', 'g-zoo']);
      expect(merged.first.rating, 4.6);
    });
  });

  group('mergePlaceMaps (Explore / nearby lists)', () {
    test('dedupes, merges Google data in and ranks by popularity', () {
      final palace = OsmPlace.fromRow(osmRow(
        'osm:w1',
        'Mysore Palace',
        12.3052,
        76.6560,
        kind: 'palace',
        sitelinks: 29,
        imageUrl: 'https://upload.wikimedia.org/wikipedia/commons/a/a4/M.jpg',
      ))!
          .toPlaceMap();
      final shrine = OsmPlace.fromRow(osmRow(
        'osm:n2',
        'Small Shrine',
        12.31,
        76.66,
        category: 'temple',
      ))!
          .toPlaceMap();

      final merged = mergePlaceMaps(
        osm: [shrine, palace],
        google: [
          googlePlace('g-palace', 'Mysore Palace', 12.3053, 76.6561,
              rating: 4.6, reviews: 120000, photoRef: 'g-photo', openNow: true),
          googlePlace('g-cafe', 'Corner Cafe', 12.32, 76.67,
              rating: 4.4, reviews: 800, types: ['cafe']),
        ],
      );

      expect(merged.map((p) => p['place_id']),
          ['osm:w1', 'g-cafe', 'osm:n2']);
      final top = merged.first;
      expect(OsmPlaceMaps.isOsm(top), isTrue);
      expect(top['rating'], 4.6);
      expect(top['user_ratings_total'], 120000);
      expect((top['opening_hours'] as Map)['open_now'], isTrue);
      // The Commons photo stays; Google's photos are not copied over.
      expect(top.containsKey('photos'), isFalse);
      expect(OsmPlaceMaps.imageUrl(top), endsWith('/M.jpg'));
    });
  });
}
