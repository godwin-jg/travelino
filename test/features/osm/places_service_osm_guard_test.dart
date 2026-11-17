import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/places_service.dart';

import '../../support/api_proxy_fakes.dart';

void main() {
  setUp(PlacesService.clearAllCaches);
  tearDown(resetApiProxyOverrides);

  group('PlacesService never sends a non-Google id to Google', () {
    test('Place Details for an osm: id: empty, without any request', () async {
      useProxyMode();
      final adapter = FakeDioAdapter(
        (_) => fail('no request may be made for an OSM place'),
      );
      final service = PlacesService(dio: fakeDio(adapter));

      for (final id in [
        'osm:n123',
        'osm:w656323590',
        'osm:r5422792',
        'existing_7c9e6679-7425-40de-944b-e07fc1f90ae7',
        '7c9e6679-7425-40de-944b-e07fc1f90ae7',
        '',
        '   ',
        'not a google id',
      ]) {
        final details = await service.getPlaceDetails(
          placeId: id,
          fields: PlaceFields.photos,
        );
        expect(details, isEmpty, reason: id);
      }
      expect(adapter.requests, isEmpty);
    });

    test('a Google place id is still looked up', () async {
      useProxyMode();
      final adapter = FakeDioAdapter(
        (_) => jsonBody({
          'status': 'OK',
          'result': {'name': 'Mysore Palace'},
        }),
      );
      final service = PlacesService(dio: fakeDio(adapter));

      final details = await service.getPlaceDetails(
        placeId: 'ChIJ5Sjx3ap6rzsRVMZtR6tUjD0',
        fields: PlaceFields.photos,
      );

      expect(details['name'], 'Mysore Palace');
      expect(adapter.requests.single.uri.queryParameters['place_id'],
          'ChIJ5Sjx3ap6rzsRVMZtR6tUjD0');
    });

    test('isGooglePlaceId', () {
      expect(PlacesService.isGooglePlaceId('ChIJN1t_tDeuEmsRUsoyG83frY4'), isTrue);
      expect(PlacesService.isGooglePlaceId('GhIJQWDl0CIeQUARxks3icF8U8A'), isTrue);
      expect(PlacesService.isGooglePlaceId('osm:n123'), isFalse);
      expect(PlacesService.isGooglePlaceId('existing_abc'), isFalse);
      expect(PlacesService.isGooglePlaceId(
              '7C9E6679-7425-40DE-944B-E07FC1F90AE7'),
          isFalse);
      expect(PlacesService.isGooglePlaceId(null), isFalse);
      expect(PlacesService.isGooglePlaceId('https://example.com/x'), isFalse);
    });

    test('Place Photo: no URL for an osm: id or a URL', () {
      useProxyMode();
      final service = PlacesService(dio: fakeDio(FakeDioAdapter(
        (_) => fail('no request'),
      )));

      expect(service.getPlacePhotoUrl(photoReference: 'osm:n123'), isEmpty);
      expect(
        service.getPlacePhotoUrl(
          photoReference:
              'https://upload.wikimedia.org/wikipedia/commons/a/ab/X.jpg',
        ),
        isEmpty,
      );
      expect(service.getPlacePhotoUrl(photoReference: ''), isEmpty);
      expect(
        service.getPlacePhotoUrl(photoReference: 'AUc7tXabc_-123'),
        startsWith('https://maps.googleapis.com/maps/api/place/photo'),
      );
    });
  });
}
