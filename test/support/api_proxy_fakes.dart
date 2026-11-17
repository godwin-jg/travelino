import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:travelino/core/services/api_proxy.dart';

const testSupabaseUrl = 'https://proj.supabase.co';
const testProxyBase = '$testSupabaseUrl/functions/v1/api-proxy';
const testAccessToken = 'user-jwt';
const testAnonKey = 'anon-key';

/// Proxy mode (the default) with a fake signed-in session.
void useProxyMode({String extraEnv = ''}) {
  dotenv.testLoad(
    fileInput: 'SUPABASE_URL=$testSupabaseUrl\n'
        'SUPABASE_ANON_KEY=$testAnonKey\n'
        // Present on purpose: proxy mode must never send them.
        'GOOGLE_MAPS_API_KEY=MAPSKEY\n'
        'UNSPLASH_ACCESS_KEY=UNSPLASHKEY\n'
        '$extraEnv',
  );
  // `.env.direct` keys without API_MODE=direct: still never sent.
  ApiProxy.debugDirectSettings = const {
    'GOOGLE_MAPS_API_KEY': 'MAPSKEY',
    'UNSPLASH_ACCESS_KEY': 'UNSPLASHKEY',
  };
  ApiProxy.debugAuthHeaders = () async => {
        'Authorization': 'Bearer $testAccessToken',
        'apikey': testAnonKey,
      };
}

/// Debug direct mode with keys from `.env.direct` (dart-defines).
void useDirectMode({String mapsKey = 'MAPSKEY'}) {
  dotenv.testLoad(
    fileInput: 'SUPABASE_URL=$testSupabaseUrl\n'
        'SUPABASE_ANON_KEY=$testAnonKey\n',
  );
  ApiProxy.debugDirectSettings = {
    'API_MODE': 'direct',
    'GOOGLE_MAPS_API_KEY': mapsKey,
    'UNSPLASH_ACCESS_KEY': 'UNSPLASHKEY',
  };
  ApiProxy.debugAuthHeaders = () async => {
        'Authorization': 'Bearer $testAccessToken',
        'apikey': testAnonKey,
      };
}

/// Undoes [useProxyMode] / [useDirectMode] overrides.
void resetApiProxyOverrides() {
  ApiProxy.debugAuthHeaders = null;
  ApiProxy.debugDirectSettings = null;
}

/// The proxy's error body for one of its own errors (not quota).
Map<String, Object?> proxyErrorBody({
  required int code,
  required String reason,
  required String message,
}) =>
    {
      'error': {
        'code': code,
        'status': code >= 500 ? 'UNAVAILABLE' : 'INVALID_ARGUMENT',
        'message': message,
        'reason': reason,
      },
    };

/// A signed-out user: [ApiProxy.authHeaders] throws.
void useSignedOut() {
  ApiProxy.debugAuthHeaders = () async => throw const ApiAuthException();
}

/// The proxy's 429 body for a used-up daily quota.
Map<String, Object?> quotaBody({
  String bucket = 'places_nearby',
  String scope = 'user',
  String resetsAt = '2026-11-18T00:00:00.000Z',
  String message =
      "You've reached today's limit for place searches. It resets at midnight UTC.",
}) =>
    {
      'error': {
        'code': 429,
        'status': 'RESOURCE_EXHAUSTED',
        'message': message,
        'reason': 'quota_exceeded',
        'bucket': bucket,
        'scope': scope,
        'resets_at': resetsAt,
      },
    };

ResponseBody jsonBody(Object body, [int status = 200]) =>
    ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

/// Dio adapter that records every request and answers with [respond].
class FakeDioAdapter implements HttpClientAdapter {
  FakeDioAdapter(this.respond);

  final ResponseBody Function(RequestOptions options) respond;
  final requests = <RequestOptions>[];

  Uri get lastUri => requests.last.uri;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

Dio fakeDio(FakeDioAdapter adapter) => Dio()..httpClientAdapter = adapter;
