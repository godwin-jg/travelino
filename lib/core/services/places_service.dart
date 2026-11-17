// coverage:ignore-file

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api_proxy.dart';
import 'app_image_cache.dart';

/// Places API client — wraps the **legacy** Nearby Search, Details, and
/// Autocomplete endpoints under `maps.googleapis.com/maps/api/place`, called
/// through the API proxy (`<proxy>/maps/place/...`, no key in the app). In
/// debug direct mode (`API_MODE=direct`) Google is called with the key from
/// `.env.direct`, added by [ApiProxyInterceptor].
///
/// The legacy API supports pagination (up to 60 results across 3 pages),
/// which is essential for route discovery where we need dense coverage.
class _CacheEntry<T> {
  _CacheEntry(this.data, this.expiresAt);
  final T data;
  final DateTime expiresAt;
  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

/// Field presets for Place Details (legacy). Google bills Details by the data
/// tiers the requested fields touch: Basic fields are free on top of the base
/// SKU, Contact fields (opening_hours, website, phone) and Atmosphere fields
/// (rating, reviews, price_level, user_ratings_total) each add a surcharge.
/// Always request the smallest preset a call-site actually renders.
class PlaceFields {
  PlaceFields._();

  /// Just enough to show a photo for a place.
  static const photos = 'place_id,name,photos';

  /// Location / identity only — e.g. resolving an autocomplete pick.
  static const location = 'place_id,name,formatted_address,geometry';

  /// Basic tier: identity, location, photos, types, Maps URL.
  static const basic =
      'place_id,name,formatted_address,geometry,photos,types,url';

  /// Basic + opening hours (Contact tier).
  static const withHours = '$basic,opening_hours';

  /// User reviews only (Atmosphere tier) — e.g. the landmark Q&A screen.
  static const reviews = 'place_id,name,reviews';

  /// Everything the place-detail sheets render (Basic + Contact + Atmosphere).
  static const full =
      'place_id,name,formatted_address,geometry,rating,user_ratings_total,'
      'reviews,photos,opening_hours,types,price_level,website,'
      'formatted_phone_number,url';
}

class PlacesService {
  PlacesService({Dio? dio})
    : _dio = ApiProxyInterceptor.install(
        dio ?? Dio(),
        ApiProxyInterceptor.maps,
      );

  final Dio _dio;

  static const _googleBaseUrl = 'https://maps.googleapis.com/maps/api/place';

  /// The proxy's Places routes, or Google's in debug direct mode.
  static String get _baseUrl =>
      ApiProxy.enabled ? ApiProxy.url('maps/place') : _googleBaseUrl;

  /// Legacy Nearby Search rejects a larger radius (and so does the proxy).
  static const _maxNearbyRadius = 50000.0;

  /// Ids of places from Travelino's own OSM-derived places table
  /// (`osm:n123`, `osm:w456`, `osm:r789`).
  static const osmPlaceIdPrefix = 'osm:';

  /// Local key route discovery gives a stop without a Google id.
  static const _existingStopPrefix = 'existing_';

  /// Google place ids are URL-safe tokens: never whitespace, a scheme or
  /// path separator, or a query.
  static final _googlePlaceIdPattern = RegExp(r'^[^\s:/?#]+$');

  /// A stop's own UUID, which callers have passed as a place id before.
  static final _uuidPattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  /// Whether [placeId] is a Google place_id that may be sent to Place
  /// Details. False for `osm:` ids (the OSM places table), the local
  /// `existing_<stopId>` keys, stop UUIDs and anything that isn't a Google
  /// token: Google would bill the call and then reject the id.
  static bool isGooglePlaceId(String? placeId) {
    final id = placeId?.trim();
    if (id == null || id.isEmpty) return false;
    if (id.startsWith(osmPlaceIdPrefix) || id.startsWith(_existingStopPrefix)) {
      return false;
    }
    return _googlePlaceIdPattern.hasMatch(id) && !_uuidPattern.hasMatch(id);
  }

  // --- In-memory caches with TTL ---
  static final _nearbyCache =
      <String, _CacheEntry<List<Map<String, dynamic>>>>{};
  static final _detailsCache = <String, _CacheEntry<Map<String, dynamic>>>{};
  static final _autocompleteCache =
      <String, _CacheEntry<List<Map<String, dynamic>>>>{};
  static final _inflightNearby = <String, Future<List<Map<String, dynamic>>>>{};
  static final _inflightDetails = <String, Future<Map<String, dynamic>>>{};

  static const _nearbyTtl = Duration(minutes: 30);
  static const _detailsTtl = Duration(hours: 2);
  static const _autocompleteTtl = Duration(minutes: 5);
  static const _maxCacheSize = 200;

  /// App category -> legacy Nearby Search filter. The legacy `type` filter
  /// only honours "Table 1" types; response-only types such as
  /// `place_of_worship`, `natural_feature` and `point_of_interest` (and all
  /// Places API (New) types) are silently ignored, which returns unfiltered
  /// results while still billing the call. Categories without a matching
  /// Table 1 type use a `keyword` instead.
  static const _categoryToQuery = <String, ({String? type, String? keyword})>{
    'temple': (type: 'hindu_temple', keyword: null),
    'mountain': (type: 'tourist_attraction', keyword: 'mountain'),
    'beach': (type: 'tourist_attraction', keyword: 'beach'),
    'waterfall': (type: 'tourist_attraction', keyword: 'waterfall'),
    'museum': (type: 'museum', keyword: null),
    'restaurant': (type: 'restaurant', keyword: null),
    'cafe': (type: 'cafe', keyword: null),
    'hotel': (type: 'lodging', keyword: null),
    'petrol_station': (type: 'gas_station', keyword: null),
    'ev_station': (type: null, keyword: 'EV charging station'),
    'parking': (type: 'parking', keyword: null),
    'viewpoint': (type: 'tourist_attraction', keyword: 'viewpoint'),
    'park': (type: 'park', keyword: null),
    'market': (type: null, keyword: 'market'),
    // Response-only types callers may still pass through.
    'place_of_worship': (type: null, keyword: 'temple'),
    'natural_feature': (type: 'tourist_attraction', keyword: 'nature'),
    'point_of_interest': (type: 'tourist_attraction', keyword: null),
  };

  // ---------------------------------------------------------------------------
  // Nearby search
  // ---------------------------------------------------------------------------

  /// Searches for places near the given coordinates.
  ///
  /// Supports two calling conventions:
  ///   - **category** (single string) — mapped to a Google `type` via
  ///     [_categoryToGoogleType]. This is the original, most-efficient path.
  ///   - **types** (list of strings) — for callers that need to match multiple
  ///     types (emergency stops, explore vibes). Each type fires a separate
  ///     request and results are merged + deduplicated.
  ///
  /// [maxPages] controls pagination (legacy API returns 20/page, up to 3).
  Future<List<Map<String, dynamic>>> searchNearby({
    required double lat,
    required double lng,
    required double radius,
    String? category,
    List<String>? types,
    int maxPages = 1,
  }) async {
    // If the caller passed a `types` list, fan out individual searches and
    // merge results (deduplicated by place_id). This is the bridge that lets
    // newer call-sites (emergency_stops_sheet, explore_providers) keep using
    // the `types` parameter while we run on the legacy single-type API.
    if (types != null && types.isNotEmpty) {
      return _searchNearbyMultiType(
        lat: lat,
        lng: lng,
        radius: radius,
        types: types,
        maxPages: maxPages,
      );
    }

    // Single-type path (original behavior).
    final roundedLat = (lat * 100).round() / 100;
    final roundedLng = (lng * 100).round() / 100;
    final cacheKey =
        'nearby_${roundedLat}_${roundedLng}_${radius.round()}_${category ?? "all"}_$maxPages';

    final cached = _nearbyCache[cacheKey];
    if (cached != null && !cached.isExpired) return cached.data;

    final inflight = _inflightNearby[cacheKey];
    if (inflight != null) return inflight;

    final future = _searchNearbySingleImpl(
      lat: lat,
      lng: lng,
      radius: radius,
      category: category,
      maxPages: maxPages,
      cacheKey: cacheKey,
      cached: cached,
    );
    _inflightNearby[cacheKey] = future;
    try {
      return await future;
    } finally {
      _inflightNearby.remove(cacheKey);
    }
  }

  Future<List<Map<String, dynamic>>> _searchNearbySingleImpl({
    required double lat,
    required double lng,
    required double radius,
    required String? category,
    required int maxPages,
    required String cacheKey,
    required _CacheEntry<List<Map<String, dynamic>>>? cached,
  }) async {
    final params = <String, dynamic>{
      'location': '$lat,$lng',
      'radius': radius.clamp(1.0, _maxNearbyRadius),
    };
    if (category != null && category.isNotEmpty && category != 'other') {
      final query = _categoryToQuery[category];
      if (query == null) {
        params['type'] = category;
      } else {
        if (query.type != null) params['type'] = query.type;
        if (query.keyword != null) params['keyword'] = query.keyword;
      }
    }

    try {
      final allResults = <Map<String, dynamic>>[];

      final response = await _dio.get<Map<String, dynamic>>(
        '$_baseUrl/nearbysearch/json',
        queryParameters: params,
      );
      _ensureOk(response.data, operation: 'Nearby search');

      allResults.addAll(
        (response.data?['results'] as List? ?? []).cast<Map<String, dynamic>>(),
      );

      var nextPageToken = response.data?['next_page_token'] as String?;
      var page = 1;

      // Only fetch the next page if the current page was full (≥18 of 20
      // results). A partial page means Google has nothing more to give us for
      // this probe/type combo — skipping saves the mandatory 2-second
      // next_page_token delay without losing any real results.
      while (nextPageToken != null &&
          page < maxPages &&
          allResults.length >= 18) {
        // Google requires a short delay before the next page token is valid.
        await Future.delayed(const Duration(milliseconds: 2000));
        try {
          final nextResponse = await _dio.get<Map<String, dynamic>>(
            '$_baseUrl/nearbysearch/json',
            queryParameters: {'pagetoken': nextPageToken},
          );
          _ensureOk(nextResponse.data, operation: 'Nearby search');
          allResults.addAll(
            (nextResponse.data?['results'] as List? ?? [])
                .cast<Map<String, dynamic>>(),
          );
          nextPageToken = nextResponse.data?['next_page_token'] as String?;
          page++;
        } on Object catch (e) {
          // A failed later page must not throw away the page-1 results.
          debugPrint('[PlacesService] Nearby page ${page + 1} failed: $e');
          break;
        }
      }

      _evictIfNeeded(_nearbyCache);
      _nearbyCache[cacheKey] = _CacheEntry(
        allResults,
        DateTime.now().add(_nearbyTtl),
      );
      return allResults;
    } on DioException catch (e) {
      if (cached != null) return cached.data;
      debugPrint('[PlacesService] Nearby search failed: ${e.message}');
      throw _failure('Nearby search', e);
    } on PlacesException {
      if (cached != null) return cached.data;
      rethrow;
    }
  }

  /// Fan-out search for multiple types, merge + deduplicate by place_id.
  Future<List<Map<String, dynamic>>> _searchNearbyMultiType({
    required double lat,
    required double lng,
    required double radius,
    required List<String> types,
    required int maxPages,
  }) async {
    final seen = <String>{};
    final merged = <Map<String, dynamic>>[];

    // Fire requests in parallel for each type. One failing type must not
    // fail the whole search; only throw if every type failed.
    Object? lastError;
    var failures = 0;
    final futures = types.map((type) async {
      try {
        return await searchNearby(
          lat: lat,
          lng: lng,
          radius: radius,
          category: type,
          maxPages: maxPages,
        );
      } on Object catch (e) {
        lastError = e;
        failures++;
        return const <Map<String, dynamic>>[];
      }
    });

    final allResults = await Future.wait(futures);
    if (failures == types.length && lastError != null) {
      throw lastError!;
    }
    for (final results in allResults) {
      for (final place in results) {
        final id = place['place_id'] as String?;
        if (id != null && seen.add(id)) {
          merged.add(place);
        }
      }
    }

    return merged;
  }

  // ---------------------------------------------------------------------------
  // Place details
  // ---------------------------------------------------------------------------

  /// Fetches Place Details.
  ///
  /// [fields] — use the smallest [PlaceFields] preset the caller renders;
  /// defaults to [PlaceFields.full] for backwards compatibility.
  /// [sessionToken] — pass the autocomplete session token when this call
  /// resolves an autocomplete pick, so Google bills the keystrokes as one
  /// session instead of per request.
  ///
  /// A [placeId] that isn't a Google id ([isGooglePlaceId]: an `osm:` id
  /// from the OSM places table, a local stop key) returns an empty map
  /// without any request. Plan View's photo gallery, the trip photo lookups
  /// and Landmark Q&A rely on this for stops made from OSM places.
  Future<Map<String, dynamic>> getPlaceDetails({
    required String placeId,
    String fields = PlaceFields.full,
    String? sessionToken,
  }) async {
    if (!isGooglePlaceId(placeId)) {
      debugPrint('[PlacesService] Not a Google place id, no Details call: '
          '$placeId');
      return <String, dynamic>{};
    }
    final cacheKey = '$placeId|$fields';
    final cached = _detailsCache[cacheKey];
    if (cached != null && !cached.isExpired) return cached.data;
    // A response cached for a wider field set satisfies a narrower request,
    // but only one that asks for nothing the cached set lacks.
    final covering = _cachedDetailsCovering(placeId, fields);
    if (covering != null) return covering.data;

    final inflight = _inflightDetails[cacheKey];
    if (inflight != null) return inflight;

    final future = _getPlaceDetailsImpl(
      placeId: placeId,
      fields: fields,
      sessionToken: sessionToken,
      cacheKey: cacheKey,
      cached: cached,
    );
    _inflightDetails[cacheKey] = future;
    try {
      return await future;
    } finally {
      _inflightDetails.remove(cacheKey);
    }
  }

  /// A live cached Details response for [placeId] whose field set includes
  /// every field in [fields]. A cached parent field covers its sub-fields
  /// (`geometry` covers `geometry/location`).
  _CacheEntry<Map<String, dynamic>>? _cachedDetailsCovering(
    String placeId,
    String fields,
  ) {
    final wanted = _fieldSet(fields);
    final prefix = '$placeId|';
    for (final entry in _detailsCache.entries) {
      if (!entry.key.startsWith(prefix) || entry.value.isExpired) continue;
      final have = _fieldSet(entry.key.substring(prefix.length));
      final coversAll = wanted.every(
        (f) => have.contains(f) || have.contains(f.split('/').first),
      );
      if (coversAll) return entry.value;
    }
    return null;
  }

  static Set<String> _fieldSet(String fields) => {
    for (final f in fields.split(','))
      if (f.trim().isNotEmpty) f.trim(),
  };

  Future<Map<String, dynamic>> _getPlaceDetailsImpl({
    required String placeId,
    required String fields,
    required String? sessionToken,
    required String cacheKey,
    required _CacheEntry<Map<String, dynamic>>? cached,
  }) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '$_baseUrl/details/json',
        queryParameters: {
          'place_id': placeId,
          'fields': fields,
          if (sessionToken != null) 'sessiontoken': sessionToken,
        },
      );
      _ensureOk(response.data, operation: 'Place details');

      final result = response.data?['result'] as Map<String, dynamic>? ?? {};
      _evictIfNeeded(_detailsCache);
      _detailsCache[cacheKey] = _CacheEntry(
        result,
        DateTime.now().add(_detailsTtl),
      );
      return result;
    } on DioException catch (e) {
      if (cached != null) return cached.data;
      throw _failure('Place details', e);
    }
  }

  // ---------------------------------------------------------------------------
  // Autocomplete
  // ---------------------------------------------------------------------------

  Future<List<Map<String, dynamic>>> autocomplete({
    required String query,
    String? sessionToken,
    double? locationLat,
    double? locationLng,
    double? radius,
  }) async {
    final cacheKey =
        'ac_${query.toLowerCase().trim()}_${locationLat?.toStringAsFixed(1)}_${locationLng?.toStringAsFixed(1)}';

    final cached = _autocompleteCache[cacheKey];
    if (cached != null && !cached.isExpired) return cached.data;

    final params = <String, dynamic>{'input': query};
    if (sessionToken != null) {
      params['sessiontoken'] = sessionToken;
    }
    if (locationLat != null && locationLng != null) {
      params['location'] = '$locationLat,$locationLng';
      params['radius'] = radius ?? 500000;
    }

    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '$_baseUrl/autocomplete/json',
        queryParameters: params,
      );
      _ensureOk(response.data, operation: 'Autocomplete');

      final predictions = response.data?['predictions'] as List? ?? [];
      final results = predictions.cast<Map<String, dynamic>>();
      _evictIfNeeded(_autocompleteCache);
      _autocompleteCache[cacheKey] = _CacheEntry(
        results,
        DateTime.now().add(_autocompleteTtl),
      );
      return results;
    } on DioException catch (e) {
      if (cached != null) return cached.data;
      throw _failure('Autocomplete', e);
    }
  }

  // ---------------------------------------------------------------------------
  // Photos
  // ---------------------------------------------------------------------------

  /// Returns a **key-less** Place Photo URL that is safe to persist. The app
  /// image cache resolves it at download time through the API proxy (see
  /// [AppImageCacheManager]); render it with `CachedNetworkImage` /
  /// `CachedNetworkImageProvider`, never `Image.network` / `NetworkImage`.
  /// Always the one canonical width ([PlacePhotoUrls.canonicalWidth]), so
  /// each photo is fetched (and billed) once per device; [maxWidth] is only a
  /// display hint. Decode small at the call site (`memCacheWidth`).
  ///
  /// Returns '' (no URL, so nothing is ever requested) for a reference that
  /// can't be a Google photo reference: empty, an `osm:` id or a URL (an OSM
  /// place's Commons photo is shown from its own URL, never through here).
  String getPlacePhotoUrl({
    required String photoReference,
    int maxWidth = PlacePhotoUrls.small,
  }) {
    if (!isGooglePhotoReference(photoReference)) {
      debugPrint('[PlacesService] Not a Google photo reference, no Place '
          'Photo URL: $photoReference');
      return '';
    }
    return PlacePhotoUrls.build(photoReference, maxWidth: maxWidth);
  }

  /// Whether [photoReference] may be sent to Place Photo (see
  /// [getPlacePhotoUrl]).
  static bool isGooglePhotoReference(String? photoReference) {
    final ref = photoReference?.trim();
    return ref != null &&
        ref.isNotEmpty &&
        !ref.startsWith(osmPlaceIdPrefix) &&
        !ref.contains('://');
  }

  // ---------------------------------------------------------------------------
  // Cache housekeeping
  // ---------------------------------------------------------------------------

  void _evictIfNeeded<T>(Map<String, _CacheEntry<T>> cache) {
    if (cache.length < _maxCacheSize) return;
    cache.removeWhere((_, v) => v.isExpired);
    if (cache.length >= _maxCacheSize) {
      final keys = cache.keys.toList();
      for (var i = 0; i < keys.length ~/ 4; i++) {
        cache.remove(keys[i]);
      }
    }
  }

  /// A [PlacesException] for a failed request: the proxy's user-facing
  /// message for its own errors (daily quota, signed out), else the
  /// operation and Dio's message as before.
  static PlacesException _failure(String operation, DioException e) {
    final proxyError = ApiProxy.errorFrom(e);
    if (proxyError != null) {
      return PlacesException(proxyError.message, proxyError: proxyError);
    }
    return PlacesException('$operation failed: ${e.message}');
  }

  void _ensureOk(Map<String, dynamic>? data, {required String operation}) {
    final status = data?['status'] as String?;
    if (status == null || status == 'OK' || status == 'ZERO_RESULTS') return;
    final message = data?['error_message'] as String?;
    throw PlacesException(
      message == null || message.isEmpty
          ? '$operation failed: $status'
          : '$operation failed: $status ($message)',
    );
  }

  /// Clear all caches (useful on logout or memory pressure).
  static void clearAllCaches() {
    _nearbyCache.clear();
    _detailsCache.clear();
    _autocompleteCache.clear();
  }
}

class PlacesException implements Exception {
  PlacesException(this.message, {this.proxyError});
  final String message;

  /// Set when the API proxy refused the request, e.g. an
  /// [ApiQuotaExceededException]; [message] is then the proxy's
  /// user-facing text.
  final ApiProxyException? proxyError;

  bool get isQuotaExceeded => proxyError is ApiQuotaExceededException;

  @override
  String toString() => 'PlacesException: $message';
}

final placesServiceProvider = Provider<PlacesService>((ref) {
  return PlacesService();
});
