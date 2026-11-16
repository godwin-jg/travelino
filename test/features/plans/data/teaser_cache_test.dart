import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/features/plans/data/teaser_cache.dart';

void main() {
  group('TeaserCache.cityKey', () {
    test('normalizes Latin names', () {
      expect(TeaserCache.cityKey('Mysuru'), 'mysuru');
      expect(TeaserCache.cityKey('  New York  '), 'new_york');
      expect(TeaserCache.cityKey('Paris, France'), 'paris_france');
      expect(TeaserCache.cityKey('São Paulo'), 'são_paulo');
      expect(TeaserCache.cityKey('--Goa--'), 'goa');
      expect(TeaserCache.cityKey('NEW   YORK'), TeaserCache.cityKey('new york'));
    });

    test('keeps Indic and Thai combining marks', () {
      expect(TeaserCache.cityKey('मुंबई'), 'मुंबई');
      expect(TeaserCache.cityKey('เชียงใหม่'), 'เชียงใหม่');
      expect(TeaserCache.cityKey(' मुंबई, महाराष्ट्र '), 'मुंबई_महाराष्ट्र');
    });

    test('non-Latin names get distinct keys', () {
      final keys = ['東京', 'Москва', 'मुंबई', 'เชียงใหม่', 'Mumbai']
          .map(TeaserCache.cityKey)
          .toList();

      expect(keys, ['東京', 'москва', 'मुंबई', 'เชียงใหม่', 'mumbai']);
      expect(keys.toSet(), hasLength(keys.length));
    });

    test('keeps digits', () {
      expect(TeaserCache.cityKey('District 9'), 'district_9');
    });
  });
}
