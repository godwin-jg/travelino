import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

/// Helpers for Google Place Photo URLs.
///
/// Photo URLs are stored and passed around **without** the API key
/// (`.../maps/api/place/photo?maxwidth=..&photo_reference=..`). The key is
/// appended only at download time by [KeyInjectingFileService], so:
///  - the key is never written to the database (where every user could read it),
///  - rotating the key does not break any stored URL,
///  - the image cache key is stable across key rotations.
///
/// Legacy rows that still contain `&key=...` keep working: the stale key is
/// stripped and replaced with the current one at download time.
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

/// File service that injects the Maps API key into Place Photo URLs just
/// before the network request, and keeps Place Photos valid in the cache for
/// [AppImageCacheManager.placePhotoMaxAge]. Every other URL passes through
/// untouched.
///
/// Why the validity override: a Place Photo request is a 302 to
/// lh3.googleusercontent.com, and the HTTP client follows it, so the cache
/// would take its expiry from that host's `Cache-Control: max-age=86400`.
/// The cache manager re-downloads an expired entry on its next display, and
/// that re-download is a new, billed Place Photo request (even when the
/// redirect target answers 304). The bytes behind a photo reference never
/// change, so re-checking them daily is pure cost.
class KeyInjectingFileService extends FileService {
  /// [delegate] performs the request; defaults to an [HttpFileService].
  KeyInjectingFileService({FileService? delegate})
      : _delegate = delegate ?? HttpFileService();

  final FileService _delegate;

  @override
  Future<FileServiceResponse> get(String url,
      {Map<String, String>? headers}) async {
    final key = dotenv.isInitialized
        ? (dotenv.env['GOOGLE_MAPS_API_KEY'] ?? '')
        : '';
    final response = await _delegate.get(
      PlacePhotoUrls.withKey(url, key),
      headers: headers,
    );
    if (!PlacePhotoUrls.isPlacePhoto(url)) return response;
    return _PlacePhotoResponse(response, receivedAt: DateTime.now());
  }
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
/// cache manager uses it (and gets key injection for Place Photos).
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
