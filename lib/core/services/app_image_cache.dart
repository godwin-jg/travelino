import 'dart:convert';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/http.dart' as http;

import 'api_proxy.dart';

/// Helpers for Google Place Photo URLs.
///
/// Photo URLs are stored and passed around **without** the API key
/// (`.../maps/api/place/photo?maxwidth=..&photo_reference=..`). They are
/// resolved only at download time by [KeyInjectingFileService] (through the
/// API proxy, or with the key in debug direct mode), so:
///  - no key is ever written to the database (where every user could read it),
///  - rotating the key does not break any stored URL,
///  - the image cache key is stable across key rotations and modes.
///
/// Legacy rows that still contain `&key=...` keep working: the stale key is
/// stripped at download time.
class PlacePhotoUrls {
  PlacePhotoUrls._();

  static const _host = 'maps.googleapis.com';
  static const _path = '/maps/api/place/photo';

  /// The one width every Place Photo is requested at.
  ///
  /// Legacy Place Photo is billed per request whatever `maxwidth` says, and
  /// the image cache is keyed by URL. One canonical width means a photo seen
  /// on a discovery card, in a detail sheet, as a stop and in plan view is
  /// one URL: downloaded and billed once per device, then served from the
  /// disk cache for [AppImageCacheManager.placePhotoMaxAge] (see
  /// [KeyInjectingFileService]). Call sites decode at their own size via
  /// `memCacheWidth` / `ResizeImage`.
  static const int canonicalWidth = 800;

  /// Display-size hints kept for call sites. Both resolve to
  /// [canonicalWidth]; they no longer produce different URLs.
  static const int small = 400;
  static const int large = 1024;

  static int snapWidth(int maxWidth) => canonicalWidth;

  static bool isPlacePhoto(String url) {
    final uri = Uri.tryParse(url);
    return uri != null && uri.host == _host && uri.path == _path;
  }

  /// Builds a key-less Place Photo URL. Safe to persist.
  static String build(String photoReference, {int maxWidth = small}) {
    return Uri.https(_host, _path, {
      'maxwidth': '${snapWidth(maxWidth)}',
      'photo_reference': photoReference,
    }).toString();
  }

  /// Removes any `key` query parameter from a Place Photo URL and normalizes
  /// its size to [canonicalWidth] (see [canonicalize]). Non-photo URLs are
  /// returned unchanged. Use before persisting a URL.
  static String stripKey(String url) => canonicalize(url);

  /// Key-less Place Photo URL at [canonicalWidth], so the same photo always
  /// maps to the same cache entry (and one billed download). Rewrites older
  /// stored URLs that carry a key or a different `maxwidth`/`maxheight`.
  /// Non-photo URLs are returned unchanged.
  static String canonicalize(String url) {
    if (!isPlacePhoto(url)) return url;
    final uri = Uri.parse(url);
    final ref = uri.queryParameters['photo_reference'] ??
        uri.queryParameters['photoreference'];
    if (ref == null || ref.isEmpty) {
      final params = Map<String, String>.from(uri.queryParameters)
        ..remove('key');
      return uri.replace(queryParameters: params).toString();
    }
    return build(ref);
  }

  /// Adds the current API key to a Place Photo URL (replacing any stale key).
  /// Non-photo URLs are returned unchanged.
  static String withKey(String url, String apiKey) {
    if (apiKey.isEmpty || !isPlacePhoto(url)) return url;
    final uri = Uri.parse(url);
    final params = Map<String, String>.from(uri.queryParameters)
      ..['key'] = apiKey;
    return uri.replace(queryParameters: params).toString();
  }
}

/// File service that downloads Place Photos and keeps them valid in the
/// cache for [AppImageCacheManager.placePhotoMaxAge]. Every other URL passes
/// through to the delegate untouched.
///
/// Proxy mode (always in release): a Place Photo is fetched in two steps.
///  1. `GET <proxy>/maps/place/photo?maxwidth=800&photo_reference=..` with
///     the user's auth headers; the proxy answers `{"url": ...}`, the target
///     of Google's 302 (Google's key stays on the server).
///  2. The image bytes are fetched from that URL through the delegate,
///     WITHOUT the auth headers (it is Google's image host, not ours).
/// Direct mode (debug, `API_MODE=direct`): the Maps key from `.env.direct` is
/// added to the Place Photo URL just before the request.
///
/// The cache key is always the canonical key-less Place Photo URL the
/// caller asked for, whatever the mode.
///
/// Why the validity override: a Place Photo request is a 302 to
/// lh3.googleusercontent.com, and the image comes from there, so the cache
/// would take its expiry from that host's `Cache-Control: max-age=86400`.
/// The cache manager re-downloads an expired entry on its next display, and
/// that re-download is a new, billed Place Photo request (even when the
/// redirect target answers 304). The bytes behind a photo reference never
/// change, so re-checking them daily is pure cost.
class KeyInjectingFileService extends FileService {
  /// [delegate] performs the image request; defaults to an
  /// [HttpFileService]. [proxyClient] performs step 1 in proxy mode.
  KeyInjectingFileService({FileService? delegate, http.Client? proxyClient})
      : _delegate = delegate ?? HttpFileService(),
        _proxyClient = proxyClient;

  final FileService _delegate;
  final http.Client? _proxyClient;

  static http.Client? _sharedProxyClient;
  http.Client get _client =>
      _proxyClient ?? (_sharedProxyClient ??= http.Client());

  @override
  Future<FileServiceResponse> get(String url,
      {Map<String, String>? headers}) async {
    if (!PlacePhotoUrls.isPlacePhoto(url)) {
      return _delegate.get(url, headers: headers);
    }
    if (ApiProxy.enabled) return _getViaProxy(url, headers);

    final response = await _delegate.get(
      PlacePhotoUrls.withKey(url, ApiProxy.directKey('GOOGLE_MAPS_API_KEY')),
      headers: headers,
    );
    return _PlacePhotoResponse(response, receivedAt: DateTime.now());
  }

  /// The proxy request for a stored Place Photo [url] (any legacy form).
  static Uri proxyPhotoUri(String url) {
    final canonical = Uri.parse(PlacePhotoUrls.canonicalize(url));
    final params = Map<String, String>.from(canonical.queryParameters)
      ..remove('key');
    return Uri.parse(ApiProxy.url('maps/place/photo'))
        .replace(queryParameters: params);
  }

  Future<FileServiceResponse> _getViaProxy(
    String url,
    Map<String, String>? headers,
  ) async {
    final resolved = await _client.get(
      proxyPhotoUri(url),
      headers: await ApiProxy.authHeaders(),
    );
    if (resolved.statusCode != 200) {
      // The cache manager turns this into HttpExceptionWithStatus (404 =
      // the photo is gone, 429 = quota) without caching anything.
      return _StatusOnlyResponse(resolved.statusCode);
    }
    final imageUrl = _imageUrlFrom(resolved.bodyBytes);
    if (imageUrl == null) return const _StatusOnlyResponse(502);

    // [headers] are the cache's own (e.g. If-None-Match for the image);
    // the proxy's auth headers are never sent to the image host.
    final response = await _delegate.get(imageUrl, headers: headers);
    return _PlacePhotoResponse(response, receivedAt: DateTime.now());
  }

  static String? _imageUrlFrom(List<int> body) {
    try {
      final decoded = jsonDecode(utf8.decode(body));
      final value = decoded is Map ? decoded['url']?.toString() : null;
      final uri = value == null ? null : Uri.tryParse(value);
      if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
        return null;
      }
      return value;
    } catch (_) {
      return null;
    }
  }
}

/// A failed proxy step: no content, never cached.
class _StatusOnlyResponse implements FileServiceResponse {
  const _StatusOnlyResponse(this.statusCode);

  @override
  final int statusCode;
  @override
  Stream<List<int>> get content => const Stream.empty();
  @override
  int? get contentLength => 0;
  @override
  DateTime get validTill => DateTime.now();
  @override
  String? get eTag => null;
  @override
  String get fileExtension => '';
}

/// A Place Photo response whose [validTill] is a fixed
/// [AppImageCacheManager.placePhotoMaxAge] after it was received, whatever
/// the redirect target's `Cache-Control` said. Everything else is the
/// wrapped response's.
class _PlacePhotoResponse implements FileServiceResponse {
  _PlacePhotoResponse(this._inner, {required DateTime receivedAt})
      : validTill = receivedAt.add(AppImageCacheManager.placePhotoMaxAge);

  final FileServiceResponse _inner;

  @override
  final DateTime validTill;

  @override
  Stream<List<int>> get content => _inner.content;
  @override
  int? get contentLength => _inner.contentLength;
  @override
  int get statusCode => _inner.statusCode;
  @override
  String? get eTag => _inner.eTag;
  @override
  String get fileExtension => _inner.fileExtension;
}

/// App-wide on-disk image cache. Installed as
/// [CachedNetworkImageProvider.defaultCacheManager] in `main()` so every
/// `CachedNetworkImage` / `CachedNetworkImageProvider` without an explicit
/// cache manager uses it (and gets Place Photos through the proxy).
class AppImageCacheManager {
  AppImageCacheManager._();

  static const _cacheKey = 'travelino_images_v1';

  /// How long a downloaded Place Photo is served from disk before the next
  /// display downloads (and bills) it again, whatever the response's
  /// `Cache-Control` says. It is a ceiling as well as a floor, so no copy is
  /// served for more than 30 days without being fetched again, in line with
  /// the 30-day temporary-caching limit in Google Maps Platform's Places
  /// terms (re-check the current Service Specific Terms before raising it).
  /// Separately, a file nobody displays for 30 days ([Config.stalePeriod])
  /// is deleted.
  static const Duration placePhotoMaxAge = Duration(days: 30);

  static final CacheManager instance = CacheManager(
    Config(
      _cacheKey,
      stalePeriod: const Duration(days: 30),
      maxNrOfCacheObjects: 400,
      fileService: KeyInjectingFileService(),
    ),
  );

  /// Call once at startup, before any image widget is built.
  static void install() {
    CachedNetworkImageProvider.defaultCacheManager = instance;
  }
}
