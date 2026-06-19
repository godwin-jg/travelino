// coverage:ignore-file

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Places API client — wraps the **legacy** Nearby Search, Details, and
/// Autocomplete endpoints under `maps.googleapis.com/maps/api/place`.
///
/// The legacy API supports pagination (up to 60 results across 3 pages),
/// which is essential for route discovery where we need dense coverage.
class _CacheEntry<T> {
  _CacheEntry(this.data, this.expiresAt);
  final T data;
  final DateTime expiresAt;
  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

class PlacesService {
  PlacesService({Dio? dio})
    : _dio = dio ?? Dio(),
      _apiKey = dotenv.env['GOOGLE_MAPS_API_KEY'] ?? '';

  final Dio _dio;
  final String _apiKey;

  static const _baseUrl = 'https://maps.googleapis.com/maps/api/place';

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

  static const _categoryToGoogleType = <String, String>{
    'temple': 'place_of_worship',
    'mountain': 'natural_feature',
    'beach': 'natural_feature',
    'waterfall': 'natural_feature',
    'museum': 'museum',
    'restaurant': 'restaurant',
    'cafe': 'cafe',
    'hotel': 'lodging',
    'petrol_station': 'gas_station',
    'ev_station': 'electric_vehicle_charging_station',
    'parking': 'parking',
    'viewpoint': 'point_of_interest',
    'park': 'park',
    'market': 'store',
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
      'radius': radius,
      'key': _apiKey,
    };
    if (category != null && category.isNotEmpty && category != 'other') {
      params['type'] = _categoryToGoogleType[category] ?? category;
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
        final nextResponse = await _dio.get<Map<String, dynamic>>(
          '$_baseUrl/nearbysearch/json',
          queryParameters: {'pagetoken': nextPageToken, 'key': _apiKey},
        );
        _ensureOk(nextResponse.data, operation: 'Nearby search');
        allResults.addAll(
          (nextResponse.data?['results'] as List? ?? [])
              .cast<Map<String, dynamic>>(),
        );
        nextPageToken = nextResponse.data?['next_page_token'] as String?;
        page++;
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
      throw PlacesException('Nearby search failed: ${e.message}');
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

    // Fire requests in parallel for each type.
    final futures = types.map((type) {
      return searchNearby(
        lat: lat,
        lng: lng,
        radius: radius,
        category: type,
        maxPages: maxPages,
      );
    });

    final allResults = await Future.wait(futures);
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

  Future<Map<String, dynamic>> getPlaceDetails({
    required String placeId,
  }) async {
    final cached = _detailsCache[placeId];
    if (cached != null && !cached.isExpired) return cached.data;

    final inflight = _inflightDetails[placeId];
    if (inflight != null) return inflight;

    final future = _getPlaceDetailsImpl(placeId: placeId, cached: cached);
    _inflightDetails[placeId] = future;
    try {
      return await future;
    } finally {
      _inflightDetails.remove(placeId);
    }
  }

  Future<Map<String, dynamic>> _getPlaceDetailsImpl({
    required String placeId,
    required _CacheEntry<Map<String, dynamic>>? cached,
  }) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '$_baseUrl/details/json',
        queryParameters: {
          'place_id': placeId,
          'fields':
              'name,formatted_address,geometry,rating,user_ratings_total,'
              'reviews,photos,opening_hours,types,price_level,website,'
              'formatted_phone_number,url',
          'key': _apiKey,
        },
      );
      _ensureOk(response.data, operation: 'Place details');

      final result = response.data?['result'] as Map<String, dynamic>? ?? {};
      _evictIfNeeded(_detailsCache);
      _detailsCache[placeId] = _CacheEntry(
        result,
        DateTime.now().add(_detailsTtl),
      );
      return result;
    } on DioException catch (e) {
      if (cached != null) return cached.data;
      throw PlacesException('Place details failed: ${e.message}');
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

    final params = <String, dynamic>{'input': query, 'key': _apiKey};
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
      throw PlacesException('Autocomplete failed: ${e.message}');
    }
  }

  // ---------------------------------------------------------------------------
  // Photos
  // ---------------------------------------------------------------------------

  String getPlacePhotoUrl({
    required String photoReference,
    int maxWidth = 400,
  }) {
    return '$_baseUrl/photo'
        '?maxwidth=$maxWidth'
        '&photo_reference=$photoReference'
        '&key=$_apiKey';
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
  PlacesException(this.message);
  final String message;

  @override
  String toString() => 'PlacesException: $message';
}

final placesServiceProvider = Provider<PlacesService>((ref) {
  return PlacesService();
});
