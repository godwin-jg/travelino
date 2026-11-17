import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/shared/models/photo_credit.dart';

const _commons = 'https://upload.wikimedia.org/wikipedia/commons/thumb/a/a4/'
    'Mysore_Palace_Morning.jpg/960px-Mysore_Palace_Morning.jpg';

DiscoveredPlace osmPlace({
  int sitelinks = 0,
  double importance = 0.1,
  double? rating,
  int? reviews,
  String? imageUrl,
}) =>
    DiscoveredPlace(
      placeId: 'osm:w1',
      name: 'Some Sight',
      lat: 12.3,
      lng: 76.6,
      category: 'landmark',
      onRouteIndices: const [0],
      distanceFromRouteKm: 1,
      source: DiscoveredPlace.sourceOsm,
      sitelinks: sitelinks,
      importance: importance,
      rating: rating,
      userRatingsTotal: reviews,
      imageUrl: imageUrl,
    );

DiscoveredPlace googlePlace({double? rating, int? reviews, String? ref}) =>
    DiscoveredPlace(
      placeId: 'ChIJ1',
      name: 'Rated Place',
      lat: 12.3,
      lng: 76.6,
      category: 'attraction',
      rating: rating,
      userRatingsTotal: reviews,
      photoReference: ref,
      onRouteIndices: const [0],
      distanceFromRouteKm: 1,
    );

void main() {
  group('OSM must-visit / local', () {
    test('must-visit from 10 Wikipedia editions or importance 0.6', () {
      expect(osmPlace(sitelinks: 10).isMustVisit, isTrue);
      expect(osmPlace(sitelinks: 29).isMustVisit, isTrue);
      expect(osmPlace(importance: 0.6).isMustVisit, isTrue);
      expect(osmPlace(sitelinks: 9, importance: 0.59).isMustVisit, isFalse);
    });

    test('local while on at most 2 Wikipedias and not must-visit', () {
      expect(osmPlace(sitelinks: 0).isLocal, isTrue);
      expect(osmPlace(sitelinks: 2).isLocal, isTrue);
      expect(osmPlace(sitelinks: 3).isLocal, isFalse);
      // Rated high on import despite few sitelinks: must-visit, not local.
      expect(osmPlace(sitelinks: 1, importance: 0.7).isLocal, isFalse);
    });

    test('a merged Google review count decides like for Google places', () {
      // Few Wikipedias but popular on Google: not a hidden gem.
      expect(osmPlace(sitelinks: 1, rating: 4.5, reviews: 600).isLocal,
          isFalse);
      expect(osmPlace(sitelinks: 1, rating: 4.5, reviews: 600).isMustVisit,
          isTrue);
      expect(osmPlace(sitelinks: 1, rating: 4.5, reviews: 100).isLocal,
          isTrue);
    });

    test('Google places keep their rules', () {
      expect(googlePlace(rating: 4.0, reviews: 500).isMustVisit, isTrue);
      expect(googlePlace(rating: 3.9, reviews: 5000).isMustVisit, isFalse);
      expect(googlePlace().isLocal, isTrue);
      expect(googlePlace(rating: 4.5, reviews: 249).isLocal, isTrue);
      expect(googlePlace(rating: 4.5, reviews: 250).isLocal, isFalse);
    });

    test('must-visit and local never overlap for OSM places', () {
      for (final s in [0, 1, 2, 3, 9, 10, 40]) {
        for (final i in [0.0, 0.3, 0.59, 0.6, 1.0]) {
          final p = osmPlace(sitelinks: s, importance: i);
          expect(p.isMustVisit && p.isLocal, isFalse, reason: 's=$s i=$i');
        }
      }
    });
  });

  group('ranking equivalents', () {
    test('Google popularity is unchanged: rating x reviews', () {
      expect(googlePlace(rating: 4.5, reviews: 1000).popularityScore, 4500);
      expect(googlePlace().popularityScore, 0);
      expect(googlePlace(rating: 4.5, reviews: 1000).rankingRating, 4.5);
      expect(googlePlace(rating: 4.5, reviews: 1000).rankingReviewCount, 1000);
    });

    test('OSM thresholds line up with the Google ones', () {
      // 2 Wikipedias ~ fewer than 250 reviews (local on Google too).
      expect(osmPlace(sitelinks: 2).rankingReviewCount, lessThan(250));
      // 10 Wikipedias (must-visit) ~ thousands of reviews.
      expect(osmPlace(sitelinks: 10).rankingReviewCount, greaterThan(5000));
      // Mysore Palace (29) ~ a famous Google landmark.
      expect(osmPlace(sitelinks: 29).rankingReviewCount,
          inInclusiveRange(50000, 200000));
      expect(osmPlace(sitelinks: 29).rankingRating, inInclusiveRange(4.4, 4.6));
      expect(osmPlace().rankingRating, inInclusiveRange(4.0, 4.1));
    });

    test('a famous OSM place outranks ordinary rated Google places', () {
      final famous = osmPlace(sitelinks: 29).popularityScore;
      expect(famous, greaterThan(googlePlace(rating: 4.6, reviews: 20000).popularityScore));
      expect(osmPlace(sitelinks: 2).popularityScore,
          lessThan(googlePlace(rating: 4.3, reviews: 300).popularityScore));
    });

    test('a merged Google count counts when it is higher', () {
      final merged = osmPlace(sitelinks: 2, rating: 4.7, reviews: 50000);
      expect(merged.rankingRating, 4.7);
      expect(merged.rankingReviewCount, 50000);
    });
  });

  group('photos', () {
    test('an OSM photo is used as is, with its credit', () {
      final p = osmPlace(imageUrl: _commons);
      expect(p.photoUrl, _commons);
      // No stored author: the credit still links the file page.
      expect(p.photoCredit?.pageUrl,
          'https://commons.wikimedia.org/wiki/File:Mysore_Palace_Morning.jpg');
    });

    test('a Google photo is the canonical key-less Place Photo URL', () {
      final url = googlePlace(ref: 'abc').photoUrl!;
      expect(url, startsWith('https://maps.googleapis.com/maps/api/place/photo'));
      expect(Uri.parse(url).queryParameters,
          {'maxwidth': '800', 'photo_reference': 'abc'});
      expect(googlePlace().photoUrl, isNull);
    });
  });

  group('serialization stays backward compatible', () {
    test('a Google place writes exactly the old keys', () {
      final json = googlePlace(rating: 4.5, reviews: 10, ref: 'r').toJson();
      expect(json.keys.toSet(), {
        'placeId',
        'name',
        'lat',
        'lng',
        'category',
        'rating',
        'userRatingsTotal',
        'photoReference',
        'onRouteIndices',
        'distanceFromRouteKm',
        'isSelected',
        'openNow',
        'priceLevel',
        'openingHoursText',
      });
    });

    test('JSON written before the OSM fields reads as a Google place', () {
      final p = DiscoveredPlace.fromJson({
        'placeId': 'ChIJold',
        'name': 'Old',
        'lat': 1,
        'lng': 2,
        'onRouteIndices': [0],
      });
      expect(p.isOsm, isFalse);
      expect(p.source, DiscoveredPlace.sourceGoogle);
      expect(p.imageUrl, isNull);
    });

    test('an OSM place round-trips with every field', () {
      final original = DiscoveredPlace(
        placeId: 'osm:r5',
        name: 'Hawa Mahal',
        localName: 'हवा महल',
        lat: 26.92,
        lng: 75.82,
        category: 'landmark',
        kind: 'palace',
        onRouteIndices: const [0, 2],
        distanceFromRouteKm: 3.5,
        isSelected: true,
        source: DiscoveredPlace.sourceOsm,
        imageUrl: _commons,
        imageCredit: const PhotoCredit(
          author: 'A. Author',
          license: 'CC BY-SA 4.0',
          licenseUrl: 'https://creativecommons.org/licenses/by-sa/4.0',
          pageUrl: 'https://commons.wikimedia.org/wiki/File:X.jpg',
        ),
        description: 'palace in Jaipur, India',
        importance: 0.8,
        sitelinks: 31,
        wikipedia: 'en:Hawa Mahal',
      );

      final copy = DiscoveredPlace.fromJson(original.toJson());

      expect(copy.isOsm, isTrue);
      expect(copy.placeId, 'osm:r5');
      expect(copy.localName, 'हवा महल');
      expect(copy.kind, 'palace');
      expect(copy.imageUrl, _commons);
      expect(copy.imageCredit, original.imageCredit);
      expect(copy.description, 'palace in Jaipur, India');
      expect(copy.importance, 0.8);
      expect(copy.sitelinks, 31);
      expect(copy.wikipedia, 'en:Hawa Mahal');
      expect(copy.isSelected, isTrue);
      expect(copy.onRouteIndices, [0, 2]);
      // copyWith keeps the OSM fields too.
      final toggled = copy.copyWith(isSelected: false);
      expect(toggled.isOsm, isTrue);
      expect(toggled.imageCredit, original.imageCredit);
      expect(toggled.localName, 'हवा महल');
    });

    test('the prompt gets the osm: id and no rating', () {
      final json = osmPlace(sitelinks: 12).toPromptJson();
      expect(json['place_id'], 'osm:w1');
      expect(json['name'], 'Some Sight');
      expect(json['rating'], isNull);
      expect(json['review_count'], isNull);
      // Without a rating the model is told how well known the place is.
      expect(json['fame'], 'must_visit');
      expect(osmPlace(sitelinks: 0).toPromptJson()['fame'], isNot('must_visit'));
    });
  });

  test('a stop made from an OSM place stores its osm: id and Commons photo',
      () {
    final ref = PlanPlaceRef.fromDiscoveredPlace(osmPlace(imageUrl: _commons));
    expect(ref.placeId, 'osm:w1');
    expect(ref.photoUrl, _commons);
    expect(ref.rating, isNull);
    final json = ref.toJson();
    expect(json['place_id'], 'osm:w1');
    expect(json['photo_url'], _commons);
  });
}
