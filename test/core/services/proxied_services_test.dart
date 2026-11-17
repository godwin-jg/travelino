import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:travelino/core/services/geocoding_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/unsplash_service.dart';
import 'package:travelino/features/map/data/directions_service.dart';

import '../../support/api_proxy_fakes.dart';

const _quotaMessage =
    "You've reached today's limit for place searches. It resets at midnight UTC.";

const _unsplashPhoto = {
  'urls': {'regular': 'https://images.unsplash.com/photo-1?w=1080'},
  'user': {
    'name': 'Jane Doe',
    'links': {'html': 'https://unsplash.com/@jane'},
  },
  'links': {
    'html': 'https://unsplash.com/photos/1',
    'download_location': 'https://api.unsplash.com/photos/1/download?ixid=x',
  },
};

void main() {
  setUp(() {
    PlacesService.clearAllCaches();
    DirectionsService.clearCache();
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(resetApiProxyOverrides);

  group('PlacesService', () {
    test('proxy mode: proxy route, auth headers, no key', () async {
      useProxyMode();
      final adapter = FakeDioAdapter(
        (_) => jsonBody({'status': 'OK', 'result': {'name': 'Fort'}}),
      );
      final service = PlacesService(dio: fakeDio(adapter));

      final result = await service.getPlaceDetails(
        placeId: 'p-proxy',
        fields: PlaceFields.photos,
        sessionToken: 'tok',
      );

      expect(result['name'], 'Fort');
      final request = adapter.requests.single;
      expect(request.uri.toString(),
          startsWith('$testProxyBase/maps/place/details/json'));
      expect(request.uri.queryParameters, {
        'place_id': 'p-proxy',
        'fields': PlaceFields.photos,
        'sessiontoken': 'tok',
      });
      expect(request.headers['Authorization'], 'Bearer $testAccessToken');
    });

    test('proxy mode: nearby radius is capped at 50 km', () async {
      useProxyMode();
      final adapter =
          FakeDioAdapter((_) => jsonBody({'status': 'OK', 'results': []}));
      final service = PlacesService(dio: fakeDio(adapter));

      await service.searchNearby(lat: 1.5, lng: 2.5, radius: 80000);

      final query = adapter.requests.single.uri.queryParameters;
      expect(adapter.lastUri.path,
          '/functions/v1/api-proxy/maps/place/nearbysearch/json');
      expect(double.parse(query['radius']!), 50000);
      expect(query.containsKey('key'), isFalse);
    });

    test('direct mode: Google with the .env key', () async {
      useDirectMode();
      final adapter = FakeDioAdapter(
        (_) => jsonBody({'status': 'OK', 'predictions': []}),
      );
      final service = PlacesService(dio: fakeDio(adapter));

      await service.autocomplete(query: 'direct-mode');

      final uri = adapter.lastUri;
      expect(uri.host, 'maps.googleapis.com');
      expect(uri.path, '/maps/api/place/autocomplete/json');
      expect(uri.queryParameters['key'], 'MAPSKEY');
      expect(adapter.requests.single.headers.containsKey('Authorization'),
          isFalse);
    });

    test('quota 429 → PlacesException with the proxy message', () async {
      useProxyMode();
      final adapter = FakeDioAdapter((_) => jsonBody(quotaBody(), 429));
      final service = PlacesService(dio: fakeDio(adapter));

      await expectLater(
        service.searchNearby(lat: 3.5, lng: 4.5, radius: 1000),
        throwsA(
          isA<PlacesException>()
              .having((e) => e.message, 'message', _quotaMessage)
              .having((e) => e.isQuotaExceeded, 'isQuotaExceeded', isTrue),
        ),
      );
      await expectLater(
        service.autocomplete(query: 'quota'),
        throwsA(isA<PlacesException>()
            .having((e) => e.message, 'message', _quotaMessage)),
      );
    });

    test('other failures keep the old message', () async {
      useProxyMode();
      final adapter = FakeDioAdapter((_) => jsonBody({'oops': 1}, 500));
      final service = PlacesService(dio: fakeDio(adapter));

      await expectLater(
        service.getPlaceDetails(placeId: 'p-500'),
        throwsA(isA<PlacesException>()
            .having((e) => e.message, 'message', startsWith('Place details failed:'))
            .having((e) => e.isQuotaExceeded, 'isQuotaExceeded', isFalse)),
      );
    });
  });

  group('GeocodingService', () {
    test('proxy mode: geocode route without a key; quota → null', () async {
      useProxyMode();
      final adapter = FakeDioAdapter(
        (_) => jsonBody(quotaBody(bucket: 'geocode'), 429),
      );
      final service = GeocodingService(dio: fakeDio(adapter));

      expect(await service.cityForCoordinates(10.01, 20.02), isNull);
      final uri = adapter.lastUri;
      expect(uri.toString(), startsWith('$testProxyBase/maps/geocode/json'));
      expect(uri.queryParameters, {'latlng': '10.01,20.02'});

      // A quota refusal is not cached: the next call tries again.
      expect(await service.cityForCoordinates(10.01, 20.02), isNull);
      expect(adapter.requests, hasLength(2));
    });
  });

  group('DirectionsService', () {
    test('proxy mode: directions route without a key', () async {
      useProxyMode();
      final adapter = FakeDioAdapter(
        (_) => jsonBody({'status': 'OK', 'routes': []}),
      );
      final service = DirectionsService(dio: fakeDio(adapter));

      final result = await service.getDirections(
        origin: const LatLng(1, 1),
        destination: const LatLng(2, 2),
      );

      expect(result.hasRoutes, isFalse);
      final uri = adapter.lastUri;
      expect(uri.toString(), startsWith('$testProxyBase/maps/directions/json'));
      expect(uri.queryParameters.containsKey('key'), isFalse);
      expect(uri.queryParameters.containsKey('departure_time'), isFalse);
    });

    test('quota 429 → Exception with the proxy message', () async {
      useProxyMode();
      final adapter = FakeDioAdapter(
        (_) => jsonBody(
          quotaBody(
            bucket: 'distance_matrix',
            message: "You've reached today's limit for travel times.",
          ),
          429,
        ),
      );
      final service = DirectionsService(dio: fakeDio(adapter));

      await expectLater(
        service.getTravelEstimates(
          origin: const LatLng(5, 5),
          destinations: const [LatLng(6, 6)],
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString().replaceFirst('Exception: ', ''),
            'message',
            "You've reached today's limit for travel times.",
          ),
        ),
      );
      expect(adapter.lastUri.path,
          '/functions/v1/api-proxy/maps/distancematrix/json');
    });

    test('non-proxy errors are rethrown unchanged', () async {
      useProxyMode();
      final adapter = FakeDioAdapter((_) => jsonBody({'x': 1}, 500));
      final service = DirectionsService(dio: fakeDio(adapter));

      await expectLater(
        service.getDirections(
          origin: const LatLng(7, 7),
          destination: const LatLng(8, 8),
        ),
        throwsA(isA<DioException>()),
      );
    });
  });

  group('UnsplashService', () {
    test('proxy mode: proxy route, no client_id, no download call', () async {
      useProxyMode();
      final adapter = FakeDioAdapter((_) => jsonBody(_unsplashPhoto));
      final service = UnsplashService(dio: fakeDio(adapter));

      final photo = await service.getRandomPhoto(query: 'Proxy Goa');

      expect(photo, isNotNull);
      expect(photo!.url, 'https://images.unsplash.com/photo-1?w=1080');
      expect(photo.photographerName, 'Jane Doe');
      expect(photo.photographerUrl,
          'https://unsplash.com/@jane?utm_source=travelino&utm_medium=referral');
      final request = adapter.requests.single;
      expect(request.uri.toString(),
          startsWith('$testProxyBase/unsplash/random'));
      expect(request.uri.queryParameters, {'query': 'proxy goa'});
      expect(request.headers['Authorization'], 'Bearer $testAccessToken');

      // Cached on device: no second request.
      await service.getRandomPhoto(query: 'proxy goa');
      expect(adapter.requests, hasLength(1));
    });

    test('direct mode: Unsplash with client_id and the download call',
        () async {
      useDirectMode();
      final adapter = FakeDioAdapter((_) => jsonBody(_unsplashPhoto));
      final service = UnsplashService(dio: fakeDio(adapter));

      final photo = await service.getRandomPhoto(query: 'direct hampi');
      // The download call is fire-and-forget.
      for (var i = 0; i < 100 && adapter.requests.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      expect(photo, isNotNull);
      expect(adapter.requests, hasLength(2));
      final search = adapter.requests.first.uri;
      expect(search.host, 'api.unsplash.com');
      expect(search.queryParameters, {
        'query': 'direct hampi',
        'orientation': 'landscape',
        'client_id': 'UNSPLASHKEY',
      });
      final download = adapter.requests.last.uri;
      expect(download.path, '/photos/1/download');
      expect(download.queryParameters['client_id'], 'UNSPLASHKEY');
    });

    test('proxy mode: a quota refusal returns null', () async {
      useProxyMode();
      final adapter = FakeDioAdapter(
        (_) => jsonBody(quotaBody(bucket: 'unsplash', scope: 'global'), 429),
      );
      final service = UnsplashService(dio: fakeDio(adapter));

      expect(await service.getRandomPhoto(query: 'quota city'), isNull);
    });
  });
}
