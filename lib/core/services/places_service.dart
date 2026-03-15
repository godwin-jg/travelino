import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class _CacheEntry<T> {
  _CacheEntry(this.data, this.expiresAt);
  final T data;
  final DateTime expiresAt;
  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

class PlacesService {
  PlacesService({Dio? dio})
      : _dio = dio ?? Dio(),
        _apiKey = dotenv.env['GOOGLE_MAPS_API_KEY']!;

  final Dio _dio;
  final String _apiKey;

  static const _baseUrl = 'https://maps.googleapis.com/maps/api/place';

  // --- In-memory caches with TTL ---
  static final _nearbyCache = <String, _CacheEntry<List<Map<String, dynamic>>>>{};
  static final _detailsCache = <String, _CacheEntry<Map<String, dynamic>>>{};
  static final _autocompleteCache = <String, _CacheEntry<List<Map<String, dynamic>>>>{};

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

  Future<List<Map<String, dynamic>>> searchNearby({
    required double lat,
    required double lng,
    required double radius,
    String? category,
    int maxPages = 1,
  }) async {
    // Round coordinates to reduce cache misses for nearby points
    final roundedLat = (lat * 100).round() / 100;
    final roundedLng = (lng * 100).round() / 100;
    final cacheKey = 'nearby_${roundedLat}_${roundedLng}_${radius.round()}_${category ?? "all"}_$maxPages';

    final cached = _nearbyCache[cacheKey];
    if (cached != null && !cached.isExpired) return cached.data;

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

      allResults.addAll(
        (response.data?['results'] as List? ?? []).cast<Map<String, dynamic>>(),
      );

      var nextPageToken = response.data?['next_page_token'] as String?;
      var page = 1;

      while (nextPageToken != null && page < maxPages) {
        await Future.delayed(const Duration(milliseconds: 2000));
        final nextResponse = await _dio.get<Map<String, dynamic>>(
          '$_baseUrl/nearbysearch/json',
          queryParameters: {
            'pagetoken': nextPageToken,
            'key': _apiKey,
          },
        );
        allResults.addAll(
          (nextResponse.data?['results'] as List? ?? []).cast<Map<String, dynamic>>(),
        );
        nextPageToken = nextResponse.data?['next_page_token'] as String?;
        page++;
      }

      _evictIfNeeded(_nearbyCache);
      _nearbyCache[cacheKey] = _CacheEntry(allResults, DateTime.now().add(_nearbyTtl));
      return allResults;
    } on DioException catch (e) {
      // Return stale cache if network fails
      if (cached != null) return cached.data;
      throw PlacesException('Nearby search failed: ${e.message}');
    }
  }

  Future<Map<String, dynamic>> getPlaceDetails({
    required String placeId,
  }) async {
    final cached = _detailsCache[placeId];
    if (cached != null && !cached.isExpired) return cached.data;

    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '$_baseUrl/details/json',
        queryParameters: {
          'place_id': placeId,
          'fields': 'name,formatted_address,geometry,rating,user_ratings_total,'
              'reviews,photos,opening_hours,types,price_level,website,'
              'formatted_phone_number,url',
          'key': _apiKey,
        },
      );

      final result = response.data?['result'] as Map<String, dynamic>? ?? {};
      _evictIfNeeded(_detailsCache);
      _detailsCache[placeId] = _CacheEntry(result, DateTime.now().add(_detailsTtl));
      return result;
    } on DioException catch (e) {
      if (cached != null) return cached.data;
      throw PlacesException('Place details failed: ${e.message}');
    }
  }

  Future<List<Map<String, dynamic>>> autocomplete({
    required String query,
    String? sessionToken,
    double? locationLat,
    double? locationLng,
    double? radius,
  }) async {
    final cacheKey = 'ac_${query.toLowerCase().trim()}_${locationLat?.toStringAsFixed(1)}_${locationLng?.toStringAsFixed(1)}';

    final cached = _autocompleteCache[cacheKey];
    if (cached != null && !cached.isExpired) return cached.data;

    final params = <String, dynamic>{
      'input': query,
      'key': _apiKey,
    };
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

      final predictions = response.data?['predictions'] as List? ?? [];
      final results = predictions.cast<Map<String, dynamic>>();
      _evictIfNeeded(_autocompleteCache);
      _autocompleteCache[cacheKey] = _CacheEntry(results, DateTime.now().add(_autocompleteTtl));
      return results;
    } on DioException catch (e) {
      if (cached != null) return cached.data;
      throw PlacesException('Autocomplete failed: ${e.message}');
    }
  }

  String getPlacePhotoUrl({
    required String photoReference,
    int maxWidth = 400,
  }) {
    return '$_baseUrl/photo'
        '?maxwidth=$maxWidth'
        '&photo_reference=$photoReference'
        '&key=$_apiKey';
  }

  /// Evict oldest entries when cache exceeds max size.
  void _evictIfNeeded<T>(Map<String, _CacheEntry<T>> cache) {
    if (cache.length < _maxCacheSize) return;
    // Remove expired entries first
    cache.removeWhere((_, v) => v.isExpired);
    // If still too large, remove oldest quarter
    if (cache.length >= _maxCacheSize) {
      final keys = cache.keys.toList();
      for (var i = 0; i < keys.length ~/ 4; i++) {
        cache.remove(keys[i]);
      }
    }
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
