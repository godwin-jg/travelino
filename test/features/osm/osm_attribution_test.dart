import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/shared/models/photo_credit.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';

void main() {
  group('PhotoCredit', () {
    test('text: "Photo: <author>, <license> · Wikimedia Commons"', () {
      expect(
        const PhotoCredit(author: 'Vedamurthy J', license: 'CC BY-SA 3.0').text,
        'Photo: Vedamurthy J, CC BY-SA 3.0 · Wikimedia Commons',
      );
      expect(const PhotoCredit(license: 'Public domain').text,
          'Photo: Public domain · Wikimedia Commons');
      expect(const PhotoCredit(pageUrl: 'https://x').text,
          'Photo: Wikimedia Commons');
    });

    test('links the file page, else the licence', () {
      expect(
        const PhotoCredit(pageUrl: 'https://p', licenseUrl: 'https://l')
            .linkUrl,
        'https://p',
      );
      expect(const PhotoCredit(licenseUrl: 'https://l').linkUrl, 'https://l');
      expect(const PhotoCredit(author: 'A').linkUrl, isNull);
    });

    test('JSON round trip; empty credits read as none', () {
      const credit = PhotoCredit(
        author: 'A',
        license: 'CC BY 4.0',
        licenseUrl: 'https://creativecommons.org/licenses/by/4.0',
        pageUrl: 'https://commons.wikimedia.org/wiki/File:A.jpg',
      );
      expect(PhotoCredit.fromJson(credit.toJson()), credit);
      expect(PhotoCredit.fromJson({'author': '  '}), isNull);
      expect(PhotoCredit.fromJson('nope'), isNull);
    });
  });

  group('CommonsUrls', () {
    test('the file page of a thumbnail (both thumbnail hosts)', () {
      for (final host in ['upload.wikimedia.org', 'thumb.wikimedia.org']) {
        expect(
          CommonsUrls.filePageFor(
            'https://$host/wikipedia/commons/thumb/5/54/'
            'Beautiful_Exterior_view_of_St._Philomena%E2%80%99s_Cathedral%2C_Mysuru.jpg/'
            '960px-Beautiful_Exterior_view_of_St._Philomena%E2%80%99s_Cathedral%2C_Mysuru.jpg'
            '?utm_source=commons.wikimedia.org',
          ),
          'https://commons.wikimedia.org/wiki/File:'
          'Beautiful_Exterior_view_of_St._Philomena%E2%80%99s_Cathedral%2C_Mysuru.jpg',
        );
      }
    });

    test('the file page of an original', () {
      expect(
        CommonsUrls.filePageFor('https://upload.wikimedia.org/wikipedia/'
            'commons/d/d1/Mahishasura_statue_%282007%29_1.jpg'),
        'https://commons.wikimedia.org/wiki/File:Mahishasura_statue_(2007)_1.jpg',
      );
    });

    test('anything else is not a Commons image', () {
      expect(CommonsUrls.isCommonsImage(null), isFalse);
      expect(
        CommonsUrls.isCommonsImage('https://maps.googleapis.com/maps/api/'
            'place/photo?maxwidth=800&photo_reference=x'),
        isFalse,
      );
      expect(CommonsUrls.isCommonsImage('https://images.unsplash.com/x.jpg'),
          isFalse);
      expect(
        CommonsUrls.isCommonsImage(
            'https://upload.wikimedia.org/wikipedia/en/a/ab/Not_commons.jpg'),
        isFalse,
      );
    });
  });

  group('OsmLinks', () {
    test('Wikipedia articles from OSM tag values', () {
      expect(OsmLinks.wikipediaUri('en:Mysore Palace').toString(),
          'https://en.wikipedia.org/wiki/Mysore_Palace');
      expect(OsmLinks.wikipediaUri("en:St. Philomena's Cathedral, Mysore")
              .toString(),
          "https://en.wikipedia.org/wiki/St._Philomena's_Cathedral,_Mysore");
      expect(OsmLinks.wikipediaUri('de:Schloss Neuschwanstein')?.host,
          'de.wikipedia.org');
      expect(OsmLinks.wikipediaUri('Hawa Mahal').toString(),
          'https://en.wikipedia.org/wiki/Hawa_Mahal');
      expect(
        OsmLinks.wikipediaUri('http://en.wikipedia.org/wiki/Hampi').toString(),
        'https://en.wikipedia.org/wiki/Hampi',
      );
      expect(OsmLinks.wikipediaUri(null), isNull);
      expect(OsmLinks.wikipediaUri('  '), isNull);
    });

    test('a plain Google Maps link by coordinates', () {
      final uri = OsmLinks.googleMapsUri(lat: 12.3052, lng: 76.656);
      expect(uri.host, 'www.google.com');
      expect(uri.path, '/maps/search/');
      expect(uri.queryParameters, {'api': '1', 'query': '12.3052,76.656'});
    });
  });

  group('widgets', () {
    testWidgets('OsmAttribution shows the ODbL credit', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: OsmAttribution()),
      ));

      expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
      expect(OsmAttribution.copyrightUrl,
          'https://www.openstreetmap.org/copyright');
    });

    testWidgets('PhotoCreditLabel shows the credit text', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: PhotoCreditLabel(
            credit: PhotoCredit(author: 'A. Author', license: 'CC BY 4.0'),
            onPhoto: true,
          ),
        ),
      ));

      expect(find.text('Photo: A. Author, CC BY 4.0 · Wikimedia Commons'),
          findsOneWidget);
    });

    test('PhotoCreditLabel.forImageUrl: only for Commons images', () {
      expect(
        PhotoCreditLabel.forImageUrl(
            'https://upload.wikimedia.org/wikipedia/commons/a/ab/X.jpg'),
        isNotNull,
      );
      expect(
        PhotoCreditLabel.forImageUrl('https://maps.googleapis.com/maps/api/'
            'place/photo?maxwidth=800&photo_reference=x'),
        isNull,
      );
    });
  });
}
