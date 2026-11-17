import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/features/billing/data/affiliate_partners.dart';
import 'package:travelino/features/billing/presentation/widgets/affiliate_links.dart';

AffiliatePartner partner(
  String id, {
  Set<AffiliateKind> kinds = const {AffiliateKind.stay},
  String template = 'https://www.example.com/search?ss={query}&aid={aid}',
  String? aid = 'AID 1',
  Set<String>? countries,
  int priority = 0,
  String? disclosure,
}) =>
    AffiliatePartner(
      partner: id,
      kinds: kinds,
      urlTemplate: template,
      affiliateId: aid,
      countries: countries,
      priority: priority,
      disclosure: disclosure,
    );

void main() {
  group('AffiliateLinks.build', () {
    test('percent-encodes every value (no injection into the URL)', () {
      final uri = AffiliateLinks.build(
        'https://www.booking.com/searchresults.html?ss={query}&aid={aid}&label=travelino',
        {'query': 'Café & Bar #1 / 50%+ off?=', 'aid': '12&x=y'},
      )!;
      expect(uri.host, 'www.booking.com');
      expect(uri.queryParameters['ss'], 'Café & Bar #1 / 50%+ off?=');
      expect(uri.queryParameters['aid'], '12&x=y');
      expect(uri.queryParameters['label'], 'travelino');
      expect(uri.queryParameters.keys, unorderedEquals(['ss', 'aid', 'label']));
      expect(uri.fragment, isEmpty);
      expect(uri.toString(), isNot(contains(' ')));
    });

    test('non-Latin names survive', () {
      final uri = AffiliateLinks.build(
        'https://www.klook.com/search/result/?query={query}',
        {'query': 'उदयपुर सिटी पैलेस'},
      )!;
      expect(uri.queryParameters['query'], 'उदयपुर सिटी पैलेस');
    });

    test('a parameter whose whole value is an empty placeholder is dropped', () {
      final uri = AffiliateLinks.build(
        'https://www.agoda.com/search?textToSearch={query}&checkIn={checkin}'
        '&checkOut={checkout}&adults={adults}&cid={aid}',
        {'query': 'Udaipur', 'checkin': null, 'checkout': '', 'aid': '42'},
      )!;
      expect(uri.queryParameters, {'textToSearch': 'Udaipur', 'cid': '42'});
    });

    test('placeholders in the path and inside values; unknown ones become empty',
        () {
      final uri = AffiliateLinks.build(
        'https://www.example.com/s/{query}/?q={query}%20tickets&x=a{nope}b#top',
        {'query': 'Rome Colosseum'},
      )!;
      expect(uri.path, '/s/Rome%20Colosseum/');
      expect(uri.queryParameters['q'], 'Rome Colosseum tickets');
      expect(uri.queryParameters['x'], 'ab');
      expect(uri.fragment, 'top');
    });

    test('only https URLs with a host are accepted', () {
      expect(AffiliateLinks.build('http://www.example.com/?q={query}', {'query': 'x'}),
          isNull);
      expect(AffiliateLinks.build('javascript:alert({query})', {'query': '1'}), isNull);
      expect(AffiliateLinks.build('https:///nohost', {}), isNull);
      expect(AffiliateLinks.build('{query}', {'query': 'https://evil.example'}), isNull);
    });

    test('values for a target: coordinates, dates, the affiliate id', () {
      final values = AffiliateLinks.valuesFor(
        partner('booking', aid: '304142'),
        AffiliateLinkTarget(
          query: '  Lake Pichola ',
          lat: 24.5723456789,
          lng: 73.6789,
          checkIn: DateTime(2026, 12, 31),
          nights: 1,
          adults: 2,
        ),
      );
      expect(values, {
        'query': 'Lake Pichola',
        'lat': '24.57235',
        'lng': '73.67890',
        'checkin': '2026-12-31',
        'checkout': '2027-01-01',
        'adults': '2',
        'aid': '304142',
      });
      final noDates = AffiliateLinks.valuesFor(
        partner('booking', aid: null),
        const AffiliateLinkTarget(query: 'Rome'),
      );
      expect(noDates['checkin'], isNull);
      expect(noDates['aid'], isNull);
    });
  });

  group('choosing partners', () {
    final booking = partner('booking', priority: 10);
    final agoda = partner('agoda', priority: 20, countries: {'IN', 'TH'});
    final klook = partner(
      'klook',
      kinds: {AffiliateKind.activity, AffiliateKind.stay},
      priority: 5,
      countries: {'TH'},
    );
    final gyg = partner('getyourguide', kinds: {AffiliateKind.activity}, priority: 1);
    final all = [booking, agoda, klook, gyg];

    test('destination country known: global partners plus that country\'s', () {
      expect(
        AffiliateLinks.select(all, kind: AffiliateKind.stay, countryCode: 'th')
            .map((p) => p.partner),
        ['klook', 'booking', 'agoda'],
      );
      expect(
        AffiliateLinks.select(all, kind: AffiliateKind.stay, countryCode: 'IN')
            .map((p) => p.partner),
        ['booking', 'agoda'],
      );
      expect(
        AffiliateLinks.select(all, kind: AffiliateKind.activity, countryCode: 'FR')
            .map((p) => p.partner),
        ['getyourguide'],
      );
    });

    test('country unknown: only global partners', () {
      expect(
        AffiliateLinks.select(all, kind: AffiliateKind.stay, countryCode: null)
            .map((p) => p.partner),
        ['booking'],
      );
    });

    test('an empty country list means everywhere', () {
      expect(partner('x', countries: {}).availableIn(null), isTrue);
    });
  });

  group('AffiliatePartner.tryParse', () {
    test('reads a row', () {
      final p = AffiliatePartner.tryParse({
        'partner': 'booking',
        'enabled': true,
        'kinds': ['stay'],
        'url_template': 'https://www.booking.com/searchresults.html?ss={query}&aid={aid}',
        'affiliate_id': '304142',
        'countries': null,
        'priority': 10,
        'disclosure': 'We may earn a commission from Booking.com.',
      })!;
      expect(p.kinds, {AffiliateKind.stay});
      expect(p.isGlobal, isTrue);
      expect(p.priority, 10);
      expect(p.displayName, 'Booking.com');
      expect(p.disclosureText, 'We may earn a commission from Booking.com.');
    });

    test('defaults, Postgres array text, and rows that cannot make links', () {
      final p = AffiliatePartner.tryParse({
        'partner': 'getyourguide',
        'kinds': '{activity,stay}',
        'url_template': 'https://www.getyourguide.com/s/?q={query}&partner_id={aid}',
        'countries': ['us', 'GB '],
        'priority': '3',
      })!;
      expect(p.kinds, {AffiliateKind.activity, AffiliateKind.stay});
      expect(p.countries, {'US', 'GB'});
      expect(p.priority, 3);
      expect(p.displayName, 'GetYourGuide');
      expect(p.disclosureText, AffiliatePartner.defaultDisclosure);

      expect(AffiliatePartner.tryParse({'partner': 'x', 'kinds': ['stay']}), isNull);
      expect(
        AffiliatePartner.tryParse({
          'partner': 'x',
          'kinds': ['flights'],
          'url_template': 'https://x.example/{query}',
        }),
        isNull,
      );
      expect(
        AffiliatePartner.tryParse({
          'partner': 'x',
          'enabled': false,
          'kinds': ['stay'],
          'url_template': 'https://x.example/{query}',
        }),
        isNull,
      );
    });

    test('the repository skips unusable rows', () async {
      final repo = AffiliateRepository(() async => [
            {'partner': 'booking', 'kinds': ['stay'], 'url_template': 'https://b.example/?q={query}'},
            {'partner': ''},
            'not a row',
          ]);
      expect((await repo.enabledPartners()).map((p) => p.partner), ['booking']);
    });
  });

  group('stay search text', () {
    test('drops "overnight in", "check in at" and friends', () {
      expect(stayQueryFromTitle('Overnight in Udaipur'), 'Udaipur');
      expect(stayQueryFromTitle('Overnight stay at Munnar'), 'Munnar');
      expect(stayQueryFromTitle('Check-in: Taj Lake Palace'), 'Taj Lake Palace');
      expect(stayQueryFromTitle('Check in at Hotel Sunrise'), 'Hotel Sunrise');
      expect(stayQueryFromTitle('Stay in Lisbon'), 'Lisbon');
      expect(stayQueryFromTitle('Hotel near Old Town'), 'Old Town');
    });

    test('keeps names that only look like a prefix', () {
      expect(stayQueryFromTitle('Hotel Lake Pichola'), 'Hotel Lake Pichola');
      expect(stayQueryFromTitle('Staybridge Suites'), 'Staybridge Suites');
      expect(stayQueryFromTitle('  The Leela  '), 'The Leela');
    });
  });
}
