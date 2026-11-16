import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/app_image_cache.dart';

void main() {
  group('PlacePhotoUrls', () {
    const photoBase = 'https://maps.googleapis.com/maps/api/place/photo';

    test('build() is key-less and always uses the canonical width', () {
      for (final width in [1, 200, 400, 401, 800, 1024, 4000]) {
        final uri = Uri.parse(PlacePhotoUrls.build('ref123', maxWidth: width));

        expect(uri.queryParameters.containsKey('key'), isFalse);
        expect(uri.queryParameters['maxwidth'],
            '${PlacePhotoUrls.canonicalWidth}',
            reason: 'maxWidth $width');
        expect(uri.queryParameters['photo_reference'], 'ref123');
      }
    });

    test('build() gives one URL per photo whatever size is asked for', () {
      final url = PlacePhotoUrls.build('ref123');

      expect(PlacePhotoUrls.isPlacePhoto(url), isTrue);
      expect(PlacePhotoUrls.build('ref123', maxWidth: PlacePhotoUrls.small),
          url);
      expect(PlacePhotoUrls.build('ref123', maxWidth: PlacePhotoUrls.large),
          url);
    });

    test('build() encodes references with reserved characters', () {
      const ref = 'a+b/c=d&e';
      final uri = Uri.parse(PlacePhotoUrls.build(ref));

      expect(uri.queryParameters['photo_reference'], ref);
      expect(uri.queryParameters.length, 2);
    });

    test('isPlacePhoto() only matches the Place Photo endpoint', () {
      expect(PlacePhotoUrls.isPlacePhoto('$photoBase?photo_reference=r'),
          isTrue);
      expect(
        PlacePhotoUrls.isPlacePhoto(
            'https://maps.googleapis.com/maps/api/place/details/json?key=k'),
        isFalse,
      );
      expect(
        PlacePhotoUrls.isPlacePhoto('https://images.unsplash.com/photo-1'),
        isFalse,
      );
      expect(PlacePhotoUrls.isPlacePhoto('not a url'), isFalse);
    });

    test('stripKey() removes the key and normalizes the width', () {
      final stripped = PlacePhotoUrls.stripKey(
          '$photoBase?maxwidth=400&photo_reference=ref123&key=SECRET');
      final uri = Uri.parse(stripped);

      expect(stripped, isNot(contains('SECRET')));
      expect(uri.queryParameters, {
        'maxwidth': '${PlacePhotoUrls.canonicalWidth}',
        'photo_reference': 'ref123',
      });
      expect(PlacePhotoUrls.isPlacePhoto(stripped), isTrue);
    });

    test('stripKey() removes a key in any position', () {
      final stripped = PlacePhotoUrls.stripKey(
          '$photoBase?key=SECRET&maxwidth=1024&photo_reference=ref123');

      expect(Uri.parse(stripped).queryParameters, {
        'maxwidth': '${PlacePhotoUrls.canonicalWidth}',
        'photo_reference': 'ref123',
      });
    });

    test('canonicalize() maps legacy sizes of one photo to one URL', () {
      final urls = [
        '$photoBase?maxwidth=100&photo_reference=ref123',
        '$photoBase?maxwidth=1600&photo_reference=ref123&key=OLD',
        '$photoBase?maxheight=300&photo_reference=ref123',
        '$photoBase?photoreference=ref123&maxwidth=400',
      ].map(PlacePhotoUrls.canonicalize).toSet();

      expect(urls, {PlacePhotoUrls.build('ref123')});
    });

    test('stripKey() leaves key-less and non-photo URLs unchanged', () {
      final keyless = PlacePhotoUrls.build('ref123');
      expect(PlacePhotoUrls.stripKey(keyless), keyless);

      const other = 'https://example.com/img.jpg?key=not-ours&w=10';
      expect(PlacePhotoUrls.stripKey(other), other);
    });

    test('withKey() adds the key to a key-less Place Photo URL', () {
      final url = PlacePhotoUrls.build('ref123', maxWidth: 1024);
      final uri = Uri.parse(PlacePhotoUrls.withKey(url, 'NEW'));

      expect(uri.queryParameters, {
        'maxwidth': '${PlacePhotoUrls.canonicalWidth}',
        'photo_reference': 'ref123',
        'key': 'NEW',
      });
    });

    test('withKey() replaces a stale key', () {
      final keyed = PlacePhotoUrls.withKey(
          '$photoBase?maxwidth=400&photo_reference=ref123&key=OLD', 'NEW');
      final uri = Uri.parse(keyed);

      expect(keyed, isNot(contains('OLD')));
      expect(uri.queryParameters['key'], 'NEW');
      expect(uri.queryParametersAll['key'], ['NEW']);
      expect(uri.queryParameters['photo_reference'], 'ref123');
    });

    test('withKey() leaves non-photo URLs untouched', () {
      for (final url in [
        'https://images.unsplash.com/photo-1?w=1080',
        'https://maps.googleapis.com/maps/api/place/details/json?place_id=x',
        'https://example.com/maps/api/place/photo?photo_reference=r',
      ]) {
        expect(PlacePhotoUrls.withKey(url, 'NEW'), url);
      }
    });

    test('withKey() with an empty key returns the URL unchanged', () {
      final url = PlacePhotoUrls.build('ref123');
      expect(PlacePhotoUrls.withKey(url, ''), url);
    });

    test('stripKey(withKey(url)) gives back the stored key-less URL', () {
      final url = PlacePhotoUrls.build('ref123', maxWidth: 1024);
      expect(PlacePhotoUrls.stripKey(PlacePhotoUrls.withKey(url, 'K')), url);
    });
  });
}
