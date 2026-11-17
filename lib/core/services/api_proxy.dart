import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Travelino's API proxy: one Supabase Edge Function (`api-proxy`) that holds
/// the Gemini, Google Maps web-service and Unsplash keys, checks the
/// signed-in user and enforces per-user and global daily quotas. The app
/// sends the user's Supabase access token instead of a third-party key, so
/// no third-party secret ships in the app. See docs/api-proxy.md.
///
/// Debug builds can call the APIs directly instead (dev-only escape hatch):
/// put `API_MODE=direct` and the keys in `.env.direct` (git-ignored, never
/// an asset) and run `flutter run --dart-define-from-file=.env.direct`.
/// Release and profile builds always use the proxy and compile no key in.
/// `.env` itself is bundled into every build as an asset, so it must hold
/// no third-party secret; [checkBundledEnv] enforces that at startup.
abstract final class ApiProxy {
  /// Path of the function under `${SUPABASE_URL}`.
  static const functionPath = '/functions/v1/api-proxy';

  /// Default for `AI_PROXY_MAX_STREAM_SECONDS`: a plan stream must end
  /// before the Free plan's 150 s Edge Function wall clock. Paid plans allow
  /// 400 s; set `AI_PROXY_MAX_STREAM_SECONDS=380` there.
  static const defaultMaxStreamSeconds = 140;

  /// A proxied response must START within the platform's 150 s request
  /// idle timeout on every plan. A non-streaming Gemini call only answers
  /// once generation is done, so it is never given longer than this.
  static const maxResponseStart = Duration(seconds: 140);

  /// Refresh the access token when it expires within this window, so a
  /// request never reaches the proxy with a token that dies in flight.
  static const tokenRefreshMargin = Duration(seconds: 60);

  /// Replaces [authHeaders] in tests (no Supabase session there).
  @visibleForTesting
  static Future<Map<String, String>> Function()? debugAuthHeaders;

  static String? _env(String name) =>
      dotenv.isInitialized ? dotenv.env[name] : null;

  /// Direct-mode settings, compiled in from
  /// `--dart-define-from-file=.env.direct`. Each value is '' at compile
  /// time outside debug builds, so a release or profile build holds no key
  /// even when it is built with that flag.
  static const _directDefines = <String, String>{
    'API_MODE': kDebugMode ? String.fromEnvironment('API_MODE') : '',
    'GOOGLE_MAPS_API_KEY':
        kDebugMode ? String.fromEnvironment('GOOGLE_MAPS_API_KEY') : '',
    'GEMINI_API_KEY': kDebugMode ? String.fromEnvironment('GEMINI_API_KEY') : '',
    'UNSPLASH_ACCESS_KEY':
        kDebugMode ? String.fromEnvironment('UNSPLASH_ACCESS_KEY') : '',
    'MODEL_PLAN': kDebugMode ? String.fromEnvironment('MODEL_PLAN') : '',
    'MODEL_PLAN_BACKUP':
        kDebugMode ? String.fromEnvironment('MODEL_PLAN_BACKUP') : '',
    'MODEL_WORKHORSE':
        kDebugMode ? String.fromEnvironment('MODEL_WORKHORSE') : '',
    'MODEL_EXPERT': kDebugMode ? String.fromEnvironment('MODEL_EXPERT') : '',
    'MODEL_BUDGET': kDebugMode ? String.fromEnvironment('MODEL_BUDGET') : '',
  };

  /// Replaces the compiled-in direct-mode settings in tests.
  @visibleForTesting
  static Map<String, String>? debugDirectSettings;

  /// Direct-mode setting [name] from `.env.direct` ('' when unset). Always
  /// '' outside debug builds. Never read from `.env`.
  static String directSetting(String name) {
    if (!kDebugMode) return '';
    return (debugDirectSettings ?? _directDefines)[name]?.trim() ?? '';
  }

  /// True unless this is a debug build run with `API_MODE=direct` in
  /// `.env.direct`.
  static bool get enabled {
    if (!kDebugMode) return true;
    return directSetting('API_MODE').toLowerCase() != 'direct';
  }

  /// Third-party secrets that must never be in `.env`: it is bundled into
  /// every build as an asset, so anyone can unzip them from the app.
  static const bundledSecretNames = <String>{
    'GEMINI_API_KEY',
    'GOOGLE_MAPS_API_KEY',
    'UNSPLASH_ACCESS_KEY',
    'UNSPLASH_SECRET_KEY',
    'SUPABASE_SERVICE_ROLE_KEY',
  };

  /// The [bundledSecretNames] that have a value in [env] (the loaded
  /// `.env`). Names only, never values.
  static List<String> bundledSecretsIn(Map<String, String> env) => [
        for (final name in bundledSecretNames)
          if ((env[name]?.trim() ?? '').isNotEmpty) name,
      ];

  /// Startup check of the bundled `.env` ([env]). In a release or profile
  /// build ([release]) that ships a third-party secret it throws a
  /// [StateError], so the build fails loudly on its first launch instead of
  /// quietly shipping the key. Debug builds only warn: those values are
  /// ignored, and direct mode reads its settings from `.env.direct`.
  static void checkBundledEnv(
    Map<String, String> env, {
    bool release = !kDebugMode,
  }) {
    final leaked = bundledSecretsIn(env);
    if (leaked.isNotEmpty) {
      final problem =
          '.env is bundled into the app, but it holds ${leaked.join(', ')}. '
          'Remove those lines from .env (debug direct mode reads them from '
          '.env.direct) and rebuild.';
      if (release) throw StateError(problem);
      debugPrint('[ApiProxy] WARNING: $problem They are ignored.');
    }
    if (env.containsKey('API_MODE')) {
      debugPrint(
        '[ApiProxy] API_MODE in .env is ignored. For direct mode put it in '
        '.env.direct and run: flutter run --dart-define-from-file=.env.direct',
      );
    }
  }

  /// `${SUPABASE_URL}/functions/v1/api-proxy`, without a trailing slash.
  static Uri get baseUri => functionUri('api-proxy');

  /// `${SUPABASE_URL}/functions/v1/<name>` (e.g. `billing`), without a
  /// trailing slash. Throws a [StateError] when SUPABASE_URL is not set.
  static Uri functionUri(String name) {
    final raw = _env('SUPABASE_URL')?.trim() ?? '';
    if (raw.isEmpty) {
      throw StateError(
        'SUPABASE_URL is not set; the $name function is unreachable.',
      );
    }
    final base = Uri.parse(raw);
    final path = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    return base.replace(path: '$path/functions/v1/$name', query: null);
  }

  static final _quotaExceeded =
      StreamController<ApiQuotaExceededException>.broadcast();

  /// One event per proxied request that the proxy refused with a daily
  /// quota 429 (Maps, Unsplash and Gemini calls alike), as it is received.
  /// The app's upgrade sheet listens to it (lib/features/billing); callers
  /// still get the error as before. Events may come in bursts (parallel
  /// searches), so listeners must not react to every one.
  static Stream<ApiQuotaExceededException> get quotaExceeded =>
      _quotaExceeded.stream;

  /// Reports a quota refusal on [quotaExceeded]. Called by
  /// [ApiProxyInterceptor] and [ProxyGenerativeHttpClient] (and tests).
  static void reportQuotaExceeded(ApiQuotaExceededException error) {
    if (_quotaExceeded.hasListener) _quotaExceeded.add(error);
  }

  /// Absolute URL of a proxy [route] such as `maps/place/details/json`.
  static String url(String route) {
    final r = route.startsWith('/') ? route.substring(1) : route;
    return '$baseUri/$r';
  }

  /// Whether [uri] targets the proxy (only those requests get the user's
  /// auth headers).
  static bool isProxyUri(Uri uri) {
    final Uri base;
    try {
      base = baseUri;
    } on StateError {
      return false;
    }
    return uri.scheme == base.scheme &&
        uri.host == base.host &&
        uri.port == base.port &&
        (uri.path == base.path || uri.path.startsWith('${base.path}/'));
  }

  /// The third-party key [envName] from `.env.direct` in direct mode;
  /// always '' in proxy mode, so release builds never read (or send) a key.
  static String directKey(String envName) =>
      enabled ? '' : directSetting(envName);

  /// `Authorization: Bearer <access token>` and `apikey: <anon key>` for a
  /// proxy call. Refreshes the session first when the token expires within
  /// [tokenRefreshMargin]. Throws [ApiAuthException] when signed out.
  static Future<Map<String, String>> authHeaders() async {
    final override = debugAuthHeaders;
    if (override != null) return override();
    final token = await _accessToken();
    return {
      'Authorization': 'Bearer $token',
      'apikey': _env('SUPABASE_ANON_KEY')?.trim() ?? '',
    };
  }

  static Future<String> _accessToken() async {
    final GoTrueClient auth;
    try {
      auth = Supabase.instance.client.auth;
    } catch (_) {
      // Supabase not initialized: there is no user to act for.
      throw const ApiAuthException();
    }
    var session = auth.currentSession;
    if (session == null) throw const ApiAuthException();
    if (_expiresWithin(session, tokenRefreshMargin)) {
      try {
        final refreshed = await auth.refreshSession();
        session = refreshed.session ?? auth.currentSession;
      } catch (e) {
        // Offline or a transient auth error: try with the current token. The
        // proxy answers 401 if it really is expired, which surfaces as
        // [ApiAuthException]. A revoked refresh token signs the user out.
        debugPrint('[ApiProxy] token refresh failed: ${e.runtimeType}');
        session = auth.currentSession;
      }
      if (session == null) throw const ApiAuthException();
    }
    return session.accessToken;
  }

  static bool _expiresWithin(Session session, Duration margin) {
    final expiresAt = session.expiresAt;
    if (expiresAt == null) return false;
    final expiry = DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000);
    return DateTime.now().add(margin).isAfter(expiry);
  }

  /// `AI_PROXY_MAX_STREAM_SECONDS` from `.env` (default
  /// [defaultMaxStreamSeconds]): the longest one proxied Gemini request may
  /// run. Use 380 on a paid Supabase plan (400 s wall clock).
  static Duration get maxStreamDuration {
    final seconds =
        int.tryParse(_env('AI_PROXY_MAX_STREAM_SECONDS')?.trim() ?? '');
    return Duration(
      seconds: seconds != null && seconds > 0
          ? seconds
          : defaultMaxStreamSeconds,
    );
  }

  /// [deadline], at most [maxStreamDuration]: the overall limit for a plan
  /// generation through the proxy, so it ends before the Edge Function wall
  /// clock. (Direct mode keeps its own deadline; see
  /// `GeminiService.planDeadline`.)
  static Duration capPlanDeadline(Duration deadline) {
    final cap = maxStreamDuration;
    return cap < deadline ? cap : deadline;
  }

  /// The error the proxy itself reported for [error], or null when [error]
  /// is something else (network failure, an upstream error passed through,
  /// a direct-mode API error). Accepts a [DioException], a dio [Response],
  /// an [http.Response] or an [ApiProxyException].
  static ApiProxyException? errorFrom(Object? error) {
    if (error is ApiProxyException) return error;
    if (error is DioException) {
      final inner = error.error;
      if (inner is ApiProxyException) return inner;
      final response = error.response;
      if (response == null) return null;
      return errorFromBody(
        response.statusCode,
        response.data,
        fromProxy: isProxyUri(response.requestOptions.uri),
      );
    }
    if (error is Response) {
      return errorFromBody(
        error.statusCode,
        error.data,
        fromProxy: isProxyUri(error.requestOptions.uri),
      );
    }
    if (error is http.Response) {
      final request = error.request;
      return errorFromBody(
        error.statusCode,
        error.bodyBytes,
        fromProxy: request != null && isProxyUri(request.url),
      );
    }
    return null;
  }

  /// Reasons the proxy puts in `error.reason`. Upstream (Google) error
  /// bodies pass through unchanged and carry none of them.
  static const _proxyReasons = {
    'unauthenticated',
    'quota_exceeded',
    'bad_request',
    'not_found',
    'too_large',
    'upstream_error',
    'upstream_limited',
    'not_configured',
  };

  /// Parses a proxy error body
  /// `{"error":{"code","status","message","reason",...}}`. A 401 from the
  /// proxy ([fromProxy]) is an [ApiAuthException] whatever its body says
  /// (the platform's own JWT check answers without a `reason`).
  static ApiProxyException? errorFromBody(
    int? statusCode,
    Object? body, {
    bool fromProxy = false,
  }) {
    final error = _errorObject(body);
    final reason = error?['reason']?.toString();
    final message = _nonEmpty(error?['message']);
    if (reason == null || !_proxyReasons.contains(reason)) {
      if (fromProxy && statusCode == 401) {
        return ApiAuthException(message ?? ApiAuthException.defaultMessage);
      }
      return null;
    }
    final code = _toInt(error?['code']) ?? statusCode;
    switch (reason) {
      case 'unauthenticated':
        return ApiAuthException(message ?? ApiAuthException.defaultMessage);
      case 'quota_exceeded':
        final scope = error?['scope']?.toString() ?? 'user';
        final resetsAt = DateTime.tryParse(
          error?['resets_at']?.toString() ?? '',
        )?.toLocal();
        final tier = _nonEmpty(error?['tier'])?.toLowerCase();
        return ApiQuotaExceededException(
          bucket: error?['bucket']?.toString() ?? '',
          scope: scope,
          resetsAt: resetsAt,
          message: message ?? ApiQuotaExceededException.defaultMessage(scope),
          tier: tier,
        );
      default:
        return ApiProxyException(
          message ?? 'Something went wrong. Please try again.',
          statusCode: code,
          reason: reason,
        );
    }
  }

  static Map<dynamic, dynamic>? _errorObject(Object? body) {
    Object? decoded = body;
    try {
      if (body is List<int>) decoded = jsonDecode(utf8.decode(body));
      if (body is String) decoded = jsonDecode(body);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final error = decoded['error'];
    return error is Map ? error : null;
  }

  static String? _nonEmpty(Object? value) {
    final s = value?.toString().trim();
    return s == null || s.isEmpty ? null : s;
  }

  static int? _toInt(Object? value) =>
      value is num ? value.toInt() : int.tryParse('${value ?? ''}');
}

/// An error the API proxy reported (not an upstream API's own error).
/// [message] is user-facing English.
class ApiProxyException implements Exception {
  const ApiProxyException(this.message, {this.statusCode, this.reason});

  final String message;
  final int? statusCode;

  /// The proxy's `error.reason`, e.g. `quota_exceeded`.
  final String? reason;

  /// Reasons that refuse every call of this kind for now, not just this
  /// one request: signed out, daily quota used up, the quota store is
  /// unreachable (the proxy fails closed), or the server key is missing.
  static const _refusalReasons = {
    'unauthenticated',
    'quota_exceeded',
    'upstream_limited',
    'not_configured',
  };

  /// The proxy refuses every call on this bucket for now: repeating it,
  /// with another model or another query, cannot succeed until that
  /// changes, so callers must stop sending (and not retry).
  bool get isRefusal => _refusalReasons.contains(reason);

  /// The proxy could not get an answer from the upstream API (network
  /// failure, timeout, sign-in check unavailable). Another attempt, e.g.
  /// with a backup model, may succeed.
  bool get isTransient => reason == 'upstream_error';

  @override
  String toString() => message;
}

/// No signed-in user, or the proxy rejected the session (401).
class ApiAuthException extends ApiProxyException {
  const ApiAuthException([super.message = defaultMessage])
      : super(statusCode: 401, reason: 'unauthenticated');

  static const defaultMessage =
      'Your session has expired. Please sign in again.';
}

/// The proxy's daily quota for [bucket] is used up (HTTP 429,
/// `reason: quota_exceeded`). [scope] is `user` (this user's limit) or
/// `global` (the app-wide limit or the kill switch). Retrying before
/// [resetsAt] cannot succeed.
class ApiQuotaExceededException extends ApiProxyException {
  const ApiQuotaExceededException({
    required this.bucket,
    required this.scope,
    required this.resetsAt,
    required String message,
    this.tier,
  }) : super(message, statusCode: 429, reason: 'quota_exceeded');

  final String bucket;
  final String scope;
  final DateTime? resetsAt;

  /// The user's tier the limit belongs to (`free` or `pro`), when the proxy
  /// says so (optional `error.tier`); null otherwise.
  final String? tier;

  bool get isGlobal => scope != 'user';

  static String defaultMessage(String scope) => scope == 'user'
      ? "You've reached today's limit for this feature. It resets at midnight UTC."
      : 'Travelino is busy right now. Please try again later.';
}

/// Dio interceptor for one third-party API.
///
/// Proxy mode: strips any third-party key from the query and adds the
/// user's auth headers to requests that target the proxy (only those).
/// Direct mode (debug, `API_MODE=direct`): adds [directKeyParam] from
/// [directKeyEnv] to requests for [directHost]; never adds auth headers.
class ApiProxyInterceptor extends Interceptor {
  ApiProxyInterceptor({
    required this.directHost,
    required this.directKeyParam,
    required this.directKeyEnv,
  });

  /// Google Maps web services (`key` from `GOOGLE_MAPS_API_KEY`).
  factory ApiProxyInterceptor.maps() => ApiProxyInterceptor(
        directHost: 'maps.googleapis.com',
        directKeyParam: 'key',
        directKeyEnv: 'GOOGLE_MAPS_API_KEY',
      );

  /// Unsplash (`client_id` from `UNSPLASH_ACCESS_KEY`).
  factory ApiProxyInterceptor.unsplash() => ApiProxyInterceptor(
        directHost: 'api.unsplash.com',
        directKeyParam: 'client_id',
        directKeyEnv: 'UNSPLASH_ACCESS_KEY',
      );

  final String directHost;
  final String directKeyParam;
  final String directKeyEnv;

  /// Adds an [ApiProxyInterceptor] to [dio] unless it already has one.
  static Dio install(Dio dio, ApiProxyInterceptor Function() create) {
    if (!dio.interceptors.any((i) => i is ApiProxyInterceptor)) {
      dio.interceptors.add(create());
    }
    return dio;
  }

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    if (ApiProxy.enabled) {
      options.queryParameters
        ..remove('key')
        ..remove(directKeyParam);
      if (ApiProxy.isProxyUri(options.uri)) {
        try {
          options.headers.addAll(await ApiProxy.authHeaders());
        } catch (e) {
          handler.reject(
            DioException(
              requestOptions: options,
              error: e,
              message: e.toString(),
            ),
          );
          return;
        }
      }
    } else if (options.uri.host == directHost) {
      final key = ApiProxy.directKey(directKeyEnv);
      if (key.isNotEmpty) options.queryParameters[directKeyParam] = key;
    }
    handler.next(options);
  }

  /// Reports the proxy's daily-quota refusals on [ApiProxy.quotaExceeded]
  /// (once per refused request); the error itself passes on unchanged.
  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final response = err.response;
    if (response?.statusCode == 429 &&
        ApiProxy.isProxyUri(response!.requestOptions.uri)) {
      final error = ApiProxy.errorFromBody(
        response.statusCode,
        response.data,
        fromProxy: true,
      );
      if (error is ApiQuotaExceededException) {
        ApiProxy.reportQuotaExceeded(error);
      }
    }
    handler.next(err);
  }
}

/// `http.Client` for google_generative_ai that sends every request to the
/// proxy instead of Google: `https://generativelanguage.googleapis.com/<path>`
/// becomes `<baseUri>/gemini/<path>` (query kept, e.g. `alt=sse`), the
/// placeholder `x-goog-api-key` is removed and the user's auth headers are
/// added. Responses are returned as they arrive, so streams stay streams.
///
/// The proxy's own errors are thrown as [ApiProxyException]s
/// ([ApiAuthException], [ApiQuotaExceededException], or a plain one for
/// `upstream_error`, `upstream_limited`, `not_configured`, `bad_request`,
/// ...), so callers show the proxy's message and can tell them apart from
/// Google's errors, which pass through for the SDK to parse. (For a 5xx on
/// a non-streaming call the SDK would otherwise show the raw body.)
class ProxyGenerativeHttpClient extends http.BaseClient {
  ProxyGenerativeHttpClient({http.Client? inner})
      : _inner = inner ?? http.Client();

  static const googleHost = 'generativelanguage.googleapis.com';

  final http.Client _inner;

  static const _droppedHeaders = {
    'x-goog-api-key',
    'authorization',
    'apikey',
    'content-length',
    'host',
  };

  /// The proxy URL for a Gemini API [original] URL.
  static Uri rewrite(Uri original, Uri base) {
    if (original.host != googleHost) {
      throw ArgumentError.value(
        original.toString(),
        'url',
        'Only Gemini API requests can go through the proxy',
      );
    }
    final basePath = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    final path = original.path.startsWith('/')
        ? original.path
        : '/${original.path}';
    return base.replace(
      path: '$basePath/gemini$path',
      query: original.hasQuery ? original.query : null,
    );
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final target = rewrite(request.url, ApiProxy.baseUri);
    final auth = await ApiProxy.authHeaders();
    final body = await request.finalize().toBytes();

    final forwarded = http.Request(request.method, target)
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection;
    request.headers.forEach((name, value) {
      if (!_droppedHeaders.contains(name.toLowerCase())) {
        forwarded.headers[name] = value;
      }
    });
    forwarded.headers.addAll(auth);
    forwarded.bodyBytes = body;

    final response = await _inner.send(forwarded);
    // Successes (including SSE streams) pass through unread.
    if (response.statusCode < 400) return response;
    // Error bodies are small JSON: read them to tell the proxy's own errors
    // (they carry `error.reason`) from Google's, which the SDK should see
    // unchanged. The SDK does not parse a non-streaming 5xx body at all, so
    // without this a proxy 502/503 reached users as raw JSON.
    final bytes = await response.stream.toBytes();
    final error = ApiProxy.errorFromBody(
      response.statusCode,
      bytes,
      fromProxy: true,
    );
    if (error is ApiQuotaExceededException) {
      ApiProxy.reportQuotaExceeded(error);
    }
    if (error != null) throw error;
    return http.StreamedResponse(
      Stream.value(bytes),
      response.statusCode,
      contentLength: bytes.length,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _inner.close();
}
