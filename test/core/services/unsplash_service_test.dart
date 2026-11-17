// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/unsplash_service.dart';

import '../../support/live_tests.dart';

void main() {
  group('UnsplashPhoto', () {
    const photo = UnsplashPhoto(
      url: 'https://images.unsplash.com/photo-1?w=1080',
      photographerName: 'Jane Doe',
      photographerUrl:
          'https://unsplash.com/@jane?utm_source=travelino&utm_medium=referral',
      unsplashUrl: UnsplashService.unsplashHomeUrl,
    );

    test('toJson/fromJson round-trips every field', () {
      final restored = UnsplashPhoto.fromJson(photo.toJson());

      expect(restored, isNotNull);
      expect(restored!.url, photo.url);
      expect(restored.photographerName, photo.photographerName);
      expect(restored.photographerUrl, photo.photographerUrl);
      expect(restored.unsplashUrl, photo.unsplashUrl);
      expect(restored.attributionText, 'Photo by Jane Doe on Unsplash');
    });

    test('fromJson returns null without a url', () {
      expect(UnsplashPhoto.fromJson({'photographerName': 'Jane Doe'}), isNull);
    });

    test('fromJson falls back to generic attribution fields', () {
      final restored = UnsplashPhoto.fromJson({'url': photo.url});

      expect(restored, isNotNull);
      expect(restored!.photographerName, 'Unsplash');
      expect(restored.photographerUrl, UnsplashService.unsplashHomeUrl);
      expect(restored.unsplashUrl, UnsplashService.unsplashHomeUrl);
    });
  });

  group('UnsplashService Live Test', () {
    setUpAll(() {
      // Calls Unsplash directly with the .env.direct key (debug-only direct
      // mode); the proxy path needs a signed-in Supabase session.
      loadLiveEnv(directMode: true);
    });

    test('fetches a random photo URL for a given query', () async {
      final service = UnsplashService();

      // Ensure the key is loaded (fails with a clear message otherwise).
      requireLiveEnv('UNSPLASH_ACCESS_KEY');

      final url = await service.getRandomPhotoUrl(query: 'Paris');
      print('Fetched URL: $url');

      expect(url, isNotNull, reason: 'Should return a valid URL when access key is correct');
      expect(url, startsWith('https://images.unsplash.com/'), reason: 'Should return a URL pointing to Unsplash images');
    });
  }, skip: skipUnlessLive);
}
