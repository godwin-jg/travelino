import 'dart:convert';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:travelino/core/services/api_proxy.dart';
import 'package:travelino/core/services/app_image_cache.dart';

import '../../support/api_proxy_fakes.dart';

const _imageUrl = 'https://lh3.googleusercontent.com/places/abc=s800';

/// What the image host answers: FIFE's `max-age=86400`, valid for 24 h.
class _FakeResponse implements FileServiceResponse {
  _FakeResponse({this.statusCode = 200})
      : validTill = DateTime.now().add(const Duration(seconds: 86400));

  @override
  final int statusCode;
  @override
  final DateTime validTill;
  @override
  Stream<List<int>> get content => Stream.value(const [1, 2, 3]);
  @override
  int? get contentLength => 3;
  @override
  String? get eTag => '"v1"';
  @override
  String get fileExtension => '.jpg';
}

class _RecordingDelegate extends FileService {
  _RecordingDelegate({this.statusCode = 200});

  final int statusCode;
  final requested = <String>[];
  final sentHeaders = <Map<String, String>?>[];
  late _FakeResponse last;

  @override
  Future<FileServiceResponse> get(String url,
      {Map<String, String>? headers}) async {
    requested.add(url);
    sentHeaders.add(headers);
    return last = _FakeResponse(statusCode: statusCode);
  }
}

/// Fake proxy: records requests, answers `{"url": ...}` or [status].
class _FakeProxy {
  _FakeProxy({this.status = 200, Object? body})
      : body = body ?? {'url': _imageUrl};

  final int status;
  final Object body;
  final requests = <http.Request>[];

  late final client = MockClient((request) async {
    requests.add(request);
    return http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json', 'cache-control': 'no-store'},
      request: request,
    );
  });
}

void main() {
  setUp(useProxyMode);
  tearDown(resetApiProxyOverrides);

  group('KeyInjectingFileService in proxy mode', () {
    test('two steps: proxy with auth, then the image without it', () async {
      final proxy = _FakeProxy();
      final delegate = _RecordingDelegate();
      final service = KeyInjectingFileService(
        delegate: delegate,
        proxyClient: proxy.client,
      );

      final response = await service.get(
        PlacePhotoUrls.build('ref123'),
        headers: {'If-None-Match': '"v0"'},
      );

      // Step 1: the proxy's photo route, with the user's auth.
      final step1 = proxy.requests.single;
      expect(step1.method, 'GET');
      expect(step1.url.toString(), startsWith('$testProxyBase/maps/place/photo'));
      expect(step1.url.queryParameters, {
        'maxwidth': '${PlacePhotoUrls.canonicalWidth}',
        'photo_reference': 'ref123',
      });
      expect(step1.headers['Authorization'], 'Bearer $testAccessToken');
      expect(step1.headers['apikey'], testAnonKey);

      // Step 2: the image bytes from Google's host, never with our auth.
      expect(delegate.requested.single, _imageUrl);
      final sent = delegate.sentHeaders.single!;
      expect(sent, {'If-None-Match': '"v0"'});
      expect(sent.keys.map((k) => k.toLowerCase()),
          isNot(contains('authorization')));
      expect(sent.keys, isNot(contains('apikey')));

      expect(response.statusCode, 200);
      expect(await response.content.toList(), [
        [1, 2, 3],
      ]);
      expect(response.eTag, '"v1"');
      expect(response.fileExtension, '.jpg');
    });

    test('keeps the 30-day validity', () async {
      final delegate = _RecordingDelegate();
      final service = KeyInjectingFileService(
        delegate: delegate,
        proxyClient: _FakeProxy().client,
      );

      final before = DateTime.now();
      final response = await service.get(PlacePhotoUrls.build('ref123'));
      final after = DateTime.now();

      const horizon = AppImageCacheManager.placePhotoMaxAge;
      expect(horizon, const Duration(days: 30));
      expect(response.validTill.isBefore(before.add(horizon)), isFalse);
      expect(response.validTill.isAfter(after.add(horizon)), isFalse);
      expect(response.validTill.isAfter(delegate.last.validTill), isTrue);
    });

    test('a 304 from the image host stays a 304', () async {
      final service = KeyInjectingFileService(
        delegate: _RecordingDelegate(statusCode: 304),
        proxyClient: _FakeProxy().client,
      );

      final response = await service.get(PlacePhotoUrls.build('ref123'));
      expect(response.statusCode, 304);
    });

    test('legacy URL forms resolve to the one canonical proxy request',
        () async {
      const base = 'https://maps.googleapis.com/maps/api/place/photo';
      final proxy = _FakeProxy();
      final service = KeyInjectingFileService(
        delegate: _RecordingDelegate(),
        proxyClient: proxy.client,
      );

      for (final url in [
        '$base?maxwidth=400&photo_reference=ref123&key=OLDKEY',
        '$base?maxheight=300&photo_reference=ref123',
        '$base?photoreference=ref123&maxwidth=1600',
        PlacePhotoUrls.build('ref123'),
      ]) {
        await service.get(url);
      }

      final urls = proxy.requests.map((r) => r.url.toString()).toSet();
      expect(urls, {
        KeyInjectingFileService.proxyPhotoUri(PlacePhotoUrls.build('ref123'))
            .toString(),
      });
      expect(urls.single, isNot(contains('OLDKEY')));
      expect(urls.single, isNot(contains('MAPSKEY')));
    });

    test('a proxy error is returned as its status; no image request',
        () async {
      for (final status in [404, 429, 401]) {
        final delegate = _RecordingDelegate();
        final service = KeyInjectingFileService(
          delegate: delegate,
          proxyClient: _FakeProxy(status: status, body: quotaBody()).client,
        );

        final response = await service.get(PlacePhotoUrls.build('gone'));
        expect(response.statusCode, status);
        expect(await response.content.toList(), isEmpty);
        expect(delegate.requested, isEmpty);
      }
    });

    test('a reply without an https url is a 502', () async {
      for (final body in <Object>[
        {'nope': true},
        {'url': 'http://lh3.googleusercontent.com/x'},
        'not json',
      ]) {
        final delegate = _RecordingDelegate();
        final service = KeyInjectingFileService(
          delegate: delegate,
          proxyClient: _FakeProxy(body: body).client,
        );

        final response = await service.get(PlacePhotoUrls.build('ref123'));
        expect(response.statusCode, 502, reason: '$body');
        expect(delegate.requested, isEmpty);
      }
    });

    test('signed out: throws, nothing sent', () async {
      useSignedOut();
      final proxy = _FakeProxy();
      final delegate = _RecordingDelegate();
      final service = KeyInjectingFileService(
        delegate: delegate,
        proxyClient: proxy.client,
      );

      await expectLater(
        service.get(PlacePhotoUrls.build('ref123')),
        throwsA(isA<ApiAuthException>()),
      );
      expect(proxy.requests, isEmpty);
      expect(delegate.requested, isEmpty);
    });

    test('other URLs go straight to the delegate, untouched', () async {
      final proxy = _FakeProxy();
      final delegate = _RecordingDelegate();
      final service = KeyInjectingFileService(
        delegate: delegate,
        proxyClient: proxy.client,
      );
      const url = 'https://images.unsplash.com/photo-1?w=1080';

      final response = await service.get(url);

      expect(proxy.requests, isEmpty);
      expect(delegate.requested.single, url);
      expect(identical(response, delegate.last), isTrue);
    });
  });

  group('KeyInjectingFileService in direct mode', () {
    setUp(useDirectMode);

    test('unchanged: one request with the .env key, no proxy', () async {
      final proxy = _FakeProxy();
      final delegate = _RecordingDelegate();
      final service = KeyInjectingFileService(
        delegate: delegate,
        proxyClient: proxy.client,
      );

      await service.get(PlacePhotoUrls.build('ref123'));

      expect(proxy.requests, isEmpty);
      final uri = Uri.parse(delegate.requested.single);
      expect(uri.host, 'maps.googleapis.com');
      expect(uri.queryParameters['key'], 'MAPSKEY');
    });
  });
}
