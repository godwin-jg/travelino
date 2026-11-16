import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';

const _teaser = PlanTeaser(
  title: 'Royal Mysuru: 2 Days of Palaces',
  emoji: '🏰',
  summary: 'Palaces, silk and sandalwood.',
  vibeTags: ['heritage', 'food'],
  highlights: ['Mysore Palace', 'Devaraja Market'],
  durationDays: 2,
  cityName: 'Mysuru',
  cityLat: 12.2958,
  cityLng: 76.6394,
  vibeCategory: 'culture',
  imageUrl: 'https://images.unsplash.com/photo-1?w=1080',
  imageCreditName: 'Jane Doe',
  imageCreditUrl:
      'https://unsplash.com/@jane?utm_source=travelino&utm_medium=referral',
  imageUnsplashUrl:
      'https://unsplash.com/?utm_source=travelino&utm_medium=referral',
  currency: 'INR',
);

PlanTeaser _withLinks(Object? creditUrl, Object? unsplashUrl) =>
    PlanTeaser.fromJson({
      ..._teaser.toJson(),
      'image_credit_url': creditUrl,
      'image_unsplash_url': unsplashUrl,
    });

void main() {
  group('PlanTeaser JSON', () {
    test('toJson/fromJson round-trips every shared field', () {
      final restored = PlanTeaser.fromJson(_teaser.toJson());

      expect(restored, _teaser);
      expect(restored.imageCreditUrl, _teaser.imageCreditUrl);
      expect(restored.imageUnsplashUrl, _teaser.imageUnsplashUrl);
      expect(restored.highlights, _teaser.highlights);
      expect(restored.currency, 'INR');
    });

    test('hubIsUserLocation is device-local and never serialized', () {
      final local = PlanTeaser(
        title: _teaser.title,
        emoji: _teaser.emoji,
        summary: _teaser.summary,
        vibeTags: _teaser.vibeTags,
        durationDays: _teaser.durationDays,
        cityName: _teaser.cityName,
        cityLat: _teaser.cityLat,
        cityLng: _teaser.cityLng,
        vibeCategory: _teaser.vibeCategory,
        hubIsUserLocation: true,
      );
      final json = local.toJson();

      expect(json.keys.where((k) => k.contains('hub')), isEmpty);
      expect(PlanTeaser.fromJson(json).hubIsUserLocation, isFalse);
    });

    test('keeps https links on unsplash.com and its subdomains', () {
      final teaser = _withLinks(
        'https://unsplash.com/@jane?utm_source=travelino',
        'https://images.unsplash.com/photo-1',
      );

      expect(teaser.imageCreditUrl,
          'https://unsplash.com/@jane?utm_source=travelino');
      expect(teaser.imageUnsplashUrl, 'https://images.unsplash.com/photo-1');
    });

    test('drops credit links that are not https on unsplash.com', () {
      for (final url in [
        'https://evil.example/unsplash.com',
        'https://unsplash.com.evil.example/@jane',
        'https://notunsplash.com/@jane',
        'http://unsplash.com/@jane',
        'javascript:alert(1)',
        'unsplash.com/@jane',
        '   ',
        '',
        42,
        null,
      ]) {
        final teaser = _withLinks(url, url);

        expect(teaser.imageCreditUrl, isNull, reason: '$url');
        expect(teaser.imageUnsplashUrl, isNull, reason: '$url');
      }
    });

    test('a dropped link is left out of toJson', () {
      final json = _withLinks('https://evil.example/', null).toJson();

      expect(json.containsKey('image_credit_url'), isFalse);
      expect(json.containsKey('image_unsplash_url'), isFalse);
      expect(json['image_credit_name'], 'Jane Doe');
    });

    test('parses loosely typed numbers and fills defaults', () {
      final teaser = PlanTeaser.fromJson({
        'title': 'Quick Goa',
        'duration_days': '3',
        'city_lat': 15,
        'city_lng': 74,
        'vibe_tags': ['beach', 7],
        'highlights': ['  Baga Beach ', '', '   '],
        'image_url': '  ',
      });

      expect(teaser.durationDays, 3);
      expect(teaser.cityLat, 15.0);
      expect(teaser.cityLng, 74.0);
      expect(teaser.vibeTags, ['beach', '7']);
      expect(teaser.highlights, ['Baga Beach']);
      expect(teaser.imageUrl, isNull);
      expect(teaser.emoji, '✨');
      expect(teaser.vibeCategory, 'general');
      expect(PlanTeaser.fromJson({'duration_days': 2.0}).durationDays, 2);
      expect(PlanTeaser.fromJson(const {}).durationDays, 2);
    });
  });
}
