import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/unsplash_service.dart';

void main() {
  setUpAll(() async {
    try {
      await dotenv.load(fileName: '.env');
    } catch (e) {
      fail('Failed to load .env file: $e');
    }
  });

  group('UnsplashService Live Test', () {
    test('fetches a random photo URL for a given query', () async {
      final service = UnsplashService();
      
      // Ensure the key is loaded
      final key = dotenv.env['UNSPLASH_ACCESS_KEY'];
      expect(key, isNotNull, reason: 'UNSPLASH_ACCESS_KEY must be defined in .env');
      expect(key, isNotEmpty, reason: 'UNSPLASH_ACCESS_KEY must not be empty');

      final url = await service.getRandomPhotoUrl(query: 'Paris');
      print('Fetched URL: $url');
      
      expect(url, isNotNull, reason: 'Should return a valid URL when access key is correct');
      expect(url, startsWith('https://images.unsplash.com/'), reason: 'Should return a URL pointing to Unsplash images');
    });
  });
}
