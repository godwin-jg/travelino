import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:travelino/core/services/api_proxy.dart';

import '../../support/api_proxy_fakes.dart';

DioException badResponse(String url, int status, Object? data) {
  final options = RequestOptions(path: url);
  return DioException(
    requestOptions: options,
    type: DioExceptionType.badResponse,
    response: Response(
      requestOptions: options,
      statusCode: status,
      data: data,
    ),
  );
}

void main() {
  tearDown(resetApiProxyOverrides);

  group('ApiProxy mode and URLs', () {
    test('proxy mode unless a debug build sets API_MODE=direct', () {
      useProxyMode();
      expect(ApiProxy.enabled, isTrue);

      useDirectMode();
      expect(ApiProxy.enabled, isFalse);

      ApiProxy.debugDirectSettings = const {'API_MODE': 'proxy'};
      expect(ApiProxy.enabled, isTrue);

      // No dart-defines at all (a plain `flutter run`): proxy mode.
      ApiProxy.debugDirectSettings = null;
      expect(ApiProxy.enabled, isTrue);
    });

    test('direct mode is never read from the bundled .env', () {
      dotenv.testLoad(
        fileInput: 'API_MODE=direct\n'
            'SUPABASE_URL=$testSupabaseUrl\n'
            'GOOGLE_MAPS_API_KEY=MAPSKEY\n'
            'GEMINI_API_KEY=GEMINIKEY\n',
      );
      ApiProxy.debugDirectSettings = const {};

      expect(ApiProxy.enabled, isTrue);
      expect(ApiProxy.directKey('GOOGLE_MAPS_API_KEY'), '');
      expect(ApiProxy.directSetting('GEMINI_API_KEY'), '');
    });

    test('checkBundledEnv: a release build bundling a key fails loudly', () {
      const leaky = {
        'SUPABASE_URL': testSupabaseUrl,
        'SUPABASE_ANON_KEY': testAnonKey,
        'GEMINI_API_KEY': 'AIzaSECRET',
        'UNSPLASH_SECRET_KEY': ' s3cret ',
        // Empty or blank lines are fine (the template ships them empty).
        'GOOGLE_MAPS_API_KEY': '',
        'UNSPLASH_ACCESS_KEY': '  ',
      };

      expect(
        ApiProxy.bundledSecretsIn(leaky),
        unorderedEquals(['GEMINI_API_KEY', 'UNSPLASH_SECRET_KEY']),
      );
      expect(
        () => ApiProxy.checkBundledEnv(leaky, release: true),
        throwsA(
          isA<StateError>()
              .having((e) => e.message, 'message', contains('GEMINI_API_KEY'))
              .having((e) => e.message, 'message',
                  isNot(contains('AIzaSECRET')))
              .having((e) => e.message, 'message', isNot(contains('s3cret'))),
        ),
      );
      // Debug builds only warn.
      expect(() => ApiProxy.checkBundledEnv(leaky, release: false),
          returnsNormally);
    });

    test('checkBundledEnv: public settings only pass in release', () {
      const clean = {
        'SUPABASE_URL': testSupabaseUrl,
        'SUPABASE_ANON_KEY': testAnonKey,
        'POSTHOG_API_KEY': 'phc_public',
        'AI_PROXY_MAX_STREAM_SECONDS': '140',
        'GEMINI_API_KEY': '',
      };
      expect(ApiProxy.bundledSecretsIn(clean), isEmpty);
      expect(() => ApiProxy.checkBundledEnv(clean, release: true),
          returnsNormally);
    });

    test('baseUri is the api-proxy function under SUPABASE_URL', () {
      useProxyMode();
      expect(ApiProxy.baseUri.toString(), testProxyBase);
      expect(
        ApiProxy.url('maps/place/details/json'),
        '$testProxyBase/maps/place/details/json',
      );

      dotenv.testLoad(fileInput: 'SUPABASE_URL=$testSupabaseUrl/');
      expect(ApiProxy.baseUri.toString(), testProxyBase);
    });

    test('baseUri without SUPABASE_URL fails loudly', () {
      dotenv.testLoad(fileInput: '');
      expect(() => ApiProxy.baseUri, throwsStateError);
      expect(ApiProxy.isProxyUri(Uri.parse(testProxyBase)), isFalse);
    });

    test('isProxyUri matches only the proxy function', () {
      useProxyMode();
      expect(ApiProxy.isProxyUri(Uri.parse('$testProxyBase/health')), isTrue);
      expect(
        ApiProxy.isProxyUri(Uri.parse('$testSupabaseUrl/rest/v1/trips')),
        isFalse,
      );
      expect(
        ApiProxy.isProxyUri(
          Uri.parse('$testSupabaseUrl/functions/v1/api-proxy-evil/x'),
        ),
        isFalse,
      );
      expect(
        ApiProxy.isProxyUri(
          Uri.parse('https://maps.googleapis.com/functions/v1/api-proxy/x'),
        ),
        isFalse,
      );
    });

    test('directKey is empty in proxy mode', () {
      useProxyMode();
      expect(ApiProxy.directKey('GOOGLE_MAPS_API_KEY'), '');

      useDirectMode();
      expect(ApiProxy.directKey('GOOGLE_MAPS_API_KEY'), 'MAPSKEY');
    });

    test('plan deadline is capped at AI_PROXY_MAX_STREAM_SECONDS', () {
      const fiveMinutes = Duration(minutes: 5);

      useProxyMode();
      expect(ApiProxy.maxStreamDuration, const Duration(seconds: 140));
      expect(ApiProxy.capPlanDeadline(fiveMinutes),
          const Duration(seconds: 140));

      useProxyMode(extraEnv: 'AI_PROXY_MAX_STREAM_SECONDS=380');
      expect(ApiProxy.capPlanDeadline(fiveMinutes), fiveMinutes);

      useProxyMode(extraEnv: 'AI_PROXY_MAX_STREAM_SECONDS=nonsense');
      expect(ApiProxy.maxStreamDuration, const Duration(seconds: 140));

      useProxyMode(extraEnv: 'AI_PROXY_MAX_STREAM_SECONDS=0');
      expect(ApiProxy.maxStreamDuration, const Duration(seconds: 140));
    });
  });

  group('429 / error parsing', () {
    setUp(useProxyMode);

    test('quota 429 from Dio becomes ApiQuotaExceededException', () {
      final error = ApiProxy.errorFrom(
        badResponse(
          '$testProxyBase/maps/place/nearbysearch/json',
          429,
          quotaBody(scope: 'user'),
        ),
      );

      expect(error, isA<ApiQuotaExceededException>());
      final quota = error! as ApiQuotaExceededException;
      expect(quota.bucket, 'places_nearby');
      expect(quota.scope, 'user');
      expect(quota.isGlobal, isFalse);
      expect(quota.resetsAt!.isAtSameMomentAs(DateTime.utc(2026, 11, 18)),
          isTrue);
      expect(quota.resetsAt!.isUtc, isFalse, reason: 'read as local time');
      expect(quota.message, startsWith("You've reached today's limit"));
      expect(quota.toString(), quota.message);
      expect(quota.statusCode, 429);
    });

    test('global scope and kill switch', () {
      final error = ApiProxy.errorFrom(
        badResponse(
          '$testProxyBase/gemini/v1beta/models/plan:generateContent',
          429,
          quotaBody(
            bucket: 'gemini_heavy',
            scope: 'global',
            message: 'Travelino is busy right now. Please try again later.',
          ),
        ),
      ) as ApiQuotaExceededException;

      expect(error.isGlobal, isTrue);
      expect(error.bucket, 'gemini_heavy');
      expect(error.message, contains('busy'));
    });

    test('tolerates a string body, a bad date and missing fields', () {
      final error = ApiProxy.errorFromBody(
        429,
        jsonEncode({
          'error': {'reason': 'quota_exceeded', 'resets_at': 'soon'},
        }),
      ) as ApiQuotaExceededException;

      expect(error.bucket, '');
      expect(error.scope, 'user');
      expect(error.resetsAt, isNull);
      expect(error.message, isNotEmpty);
    });

    test('parses an http.Response body', () {
      final error = ApiProxy.errorFrom(
        http.Response(
          jsonEncode(quotaBody(bucket: 'place_photo')),
          429,
          request: http.Request(
            'GET',
            Uri.parse('$testProxyBase/maps/place/photo?photo_reference=r'),
          ),
        ),
      );

      expect(error, isA<ApiQuotaExceededException>());
      expect((error! as ApiQuotaExceededException).bucket, 'place_photo');
    });

    test("Google's own 429 passes through (no proxy reason)", () {
      final google = {
        'error': {
          'code': 429,
          'message': 'Resource has been exhausted (e.g. check quota).',
          'status': 'RESOURCE_EXHAUSTED',
        },
      };
      expect(
        ApiProxy.errorFrom(
          badResponse(
            '$testProxyBase/gemini/v1beta/models/plan:generateContent',
            429,
            google,
          ),
        ),
        isNull,
      );
      expect(ApiProxy.errorFromBody(429, 'Rate Limit Exceeded'), isNull);
      expect(ApiProxy.errorFromBody(500, null), isNull);
    });

    test('401 from the proxy is an auth error, with or without a reason', () {
      final ours = ApiProxy.errorFrom(
        badResponse('$testProxyBase/health', 401, {
          'error': {
            'code': 401,
            'status': 'UNAUTHENTICATED',
            'message': 'Please sign in again.',
            'reason': 'unauthenticated',
          },
        }),
      );
      expect(ours, isA<ApiAuthException>());
      expect(ours!.message, 'Please sign in again.');

      // The platform's own JWT check answers without our error shape.
      final platform = ApiProxy.errorFrom(
        badResponse('$testProxyBase/health', 401, {'msg': 'Invalid JWT'}),
      );
      expect(platform, isA<ApiAuthException>());

      // A third-party 401 (e.g. a bad Unsplash key in direct mode) is not.
      expect(
        ApiProxy.errorFrom(
          badResponse('https://api.unsplash.com/photos/random', 401, 'OAuth'),
        ),
        isNull,
      );
    });

    test('other proxy reasons keep their status and message', () {
      final error = ApiProxy.errorFrom(
        badResponse('$testProxyBase/unsplash/random', 503, {
          'error': {
            'code': 503,
            'status': 'UNAVAILABLE',
            'message': 'Photos are unavailable right now.',
            'reason': 'upstream_limited',
          },
        }),
      );

      expect(error, isNot(isA<ApiQuotaExceededException>()));
      expect(error!.reason, 'upstream_limited');
      expect(error.statusCode, 503);
      expect(error.message, 'Photos are unavailable right now.');
    });

    test('refusal vs transient reasons', () {
      ApiProxyException parsed(int code, String reason) =>
          ApiProxy.errorFromBody(
            code,
            proxyErrorBody(code: code, reason: reason, message: 'm'),
            fromProxy: true,
          )!;

      for (final reason in [
        'quota_exceeded',
        'upstream_limited',
        'not_configured',
      ]) {
        final e = parsed(reason == 'quota_exceeded' ? 429 : 503, reason);
        expect(e.isRefusal, isTrue, reason: reason);
        expect(e.isTransient, isFalse, reason: reason);
      }
      expect(const ApiAuthException().isRefusal, isTrue);

      final upstream = parsed(502, 'upstream_error');
      expect(upstream.isTransient, isTrue);
      expect(upstream.isRefusal, isFalse);

      // Specific to one request: neither stops other calls nor is retried.
      final bad = parsed(400, 'bad_request');
      expect(bad.isRefusal, isFalse);
      expect(bad.isTransient, isFalse);
    });

    test('an ApiProxyException wrapped by the interceptor is unwrapped', () {
      final error = ApiProxy.errorFrom(
        DioException(
          requestOptions: RequestOptions(path: '$testProxyBase/health'),
          error: const ApiAuthException(),
        ),
      );
      expect(error, isA<ApiAuthException>());
    });

    test('network errors are not proxy errors', () {
      expect(
        ApiProxy.errorFrom(
          DioException.connectionError(
            requestOptions: RequestOptions(path: '$testProxyBase/health'),
            reason: 'offline',
          ),
        ),
        isNull,
      );
    });
  });

  group('ApiProxyInterceptor', () {
    late FakeDioAdapter adapter;
    late Dio dio;

    setUp(() {
      adapter = FakeDioAdapter((_) => jsonBody({'status': 'OK'}));
      dio = ApiProxyInterceptor.install(
        fakeDio(adapter),
        ApiProxyInterceptor.maps,
      );
    });

    test('proxy mode: auth headers on proxy calls, never a key', () async {
      useProxyMode();
      await dio.get<Map<String, dynamic>>(
        ApiProxy.url('maps/place/details/json'),
        queryParameters: {'place_id': 'p1', 'fields': 'name', 'key': 'LEAK'},
      );

      final request = adapter.requests.single;
      expect(request.headers['Authorization'], 'Bearer $testAccessToken');
      expect(request.headers['apikey'], testAnonKey);
      expect(request.uri.queryParameters.containsKey('key'), isFalse);
      expect(request.uri.queryParameters['place_id'], 'p1');
      expect(request.uri.toString(), startsWith(testProxyBase));
    });

    test('proxy mode: no auth headers for any other host', () async {
      useProxyMode();
      await dio.get<Map<String, dynamic>>(
        'https://maps.googleapis.com/maps/api/geocode/json',
        queryParameters: {'latlng': '1,2'},
      );

      final request = adapter.requests.single;
      expect(request.headers.containsKey('Authorization'), isFalse);
      expect(request.headers.containsKey('apikey'), isFalse);
      expect(request.uri.queryParameters.containsKey('key'), isFalse);
    });

    test('proxy mode, signed out: rejected with ApiAuthException', () async {
      useProxyMode();
      useSignedOut();

      await expectLater(
        dio.get<Map<String, dynamic>>(ApiProxy.url('maps/geocode/json')),
        throwsA(
          isA<DioException>().having(
            (e) => ApiProxy.errorFrom(e),
            'proxy error',
            isA<ApiAuthException>(),
          ),
        ),
      );
      expect(adapter.requests, isEmpty);
    });

    test('direct mode: key on Google calls, no auth headers', () async {
      useDirectMode();
      await dio.get<Map<String, dynamic>>(
        'https://maps.googleapis.com/maps/api/place/details/json',
        queryParameters: {'place_id': 'p1'},
      );

      final request = adapter.requests.single;
      expect(request.uri.queryParameters['key'], 'MAPSKEY');
      expect(request.headers.containsKey('Authorization'), isFalse);
      expect(request.headers.containsKey('apikey'), isFalse);
    });

    test('direct mode: the key goes only to its own host', () async {
      useDirectMode();
      await dio.get<void>('https://example.com/x');

      expect(adapter.lastUri.queryParameters.containsKey('key'), isFalse);
    });

    test('unsplash interceptor uses client_id', () async {
      final unsplashAdapter = FakeDioAdapter((_) => jsonBody({}));
      final unsplash = ApiProxyInterceptor.install(
        fakeDio(unsplashAdapter),
        ApiProxyInterceptor.unsplash,
      );

      useDirectMode();
      await unsplash.get<void>('https://api.unsplash.com/photos/random');
      expect(unsplashAdapter.lastUri.queryParameters['client_id'],
          'UNSPLASHKEY');

      useProxyMode();
      await unsplash.get<void>(
        ApiProxy.url('unsplash/random'),
        queryParameters: {'query': 'goa', 'client_id': 'LEAK'},
      );
      expect(unsplashAdapter.lastUri.queryParameters, {'query': 'goa'});
      expect(unsplashAdapter.requests.last.headers['Authorization'],
          'Bearer $testAccessToken');
    });

    test('install adds the interceptor once', () {
      ApiProxyInterceptor.install(dio, ApiProxyInterceptor.maps);
      expect(dio.interceptors.whereType<ApiProxyInterceptor>(), hasLength(1));
    });
  });
}
