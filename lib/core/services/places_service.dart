import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Places API client.
///
/// This wraps **Places API (New)** — `places.googleapis.com/v1` — using
/// field masking so we only pay for the SKU tier we actually need. Field
/// mask SKUs (as of 2026):
///
///   Essentials ($5/1k req)  - id, displayName, location, types, plusCode,
///                             viewport, photos (reference only), attributions.
///   Pro        ($20/1k req) - adds rating, userRatingCount, priceLevel,
///                             formattedAddress, regularOpeningHours.
///   Enterprise ($25–30/1k)  - adds phone, websiteUri, googleMapsUri, reviews.
///
/// We pick the cheapest tier that still satisfies the caller: nearby search
/// + autocomplete stay on Pro, place details escalate to Enterprise only
/// when the user actually opens a detail sheet.
///
/// Responses are transformed back to the **legacy shape** (`place_id`,
/// `geometry.location`, `photo_reference`, `opening_hours.open_now`, etc.)
/// so existing callers continue working without modification. This is a
/// deliberate seam — all call sites can continue to read from the old
/// JSON shape while internally we pay the cheaper (New) prices.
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

  static const _baseUrl = 'https://places.googleapis.com/v1';

  // --- In-memory caches with TTL ---
  static final _nearbyCache =
      <String, _CacheEntry<List<Map<String, dynamic>>>>{};
  static final _detailsCache = <String, _CacheEntry<Map<String, dynamic>>>{};
  static final _autocompleteCache =
      <String, _CacheEntry<List<Map<String, dynamic>>>>{};
  static final _inflightNearby =
      <String, Future<List<Map<String, dynamic>>>>{};
  static final _inflightDetails = <String, Future<Map<String, dynamic>>>{};

  // TTLs bumped from the legacy service because the new API is more
  // expensive per call — cache hits are now worth more.
  static const _nearbyTtl = Duration(hours: 2);
  static const _detailsTtl = Duration(hours: 6);
  static const _autocompleteTtl = Duration(minutes: 10);
  static const _maxCacheSize = 200;

  /// Maps the app's internal category slugs to Places API (New)
  /// `includedPrimaryTypes` / `includedTypes` values.
  static const _categoryToNewType = <String, String>{
    'temple': 'place_of_worship',
    'mountain': 'park', // natural_feature is not a valid (New) type
    'beach': 'beach',
    'waterfall': 'park',
    'museum': 'museum',
    'restaurant': 'restaurant',
    'cafe': 'cafe',
    'hotel': 'lodging',
    'petrol_station': 'gas_station',
    'ev_station': 'electric_vehicle_charging_station',
    'parking': 'parking',
    'viewpoint': 'tourist_attraction',
    'park': 'park',
    'market': 'market',
  };

  // ---------------------------------------------------------------------------
  // Field masks
  //
  // Keep these tight — every extra field can bump the SKU tier and thus the
  // per-request price. When you need a new field, add it to the lowest tier
  // that still contains it.
  // ---------------------------------------------------------------------------

  /// Pro-tier fields for discovery. Gives us everything route discovery and
  /// the place card needs (name, rating, reviews, photo, price).
  static const _nearbyFieldMask =
      'places.id,places.displayName,places.location,places.types,'
      'places.primaryType,places.rating,places.userRatingCount,'
      'places.priceLevel,places.photos.name,places.regularOpeningHours.openNow';

  /// Full-fat details for the place detail sheet. Use sparingly.
  static const _detailsFieldMask =
      'id,displayName,formattedAddress,location,types,primaryType,'
      'rating,userRatingCount,priceLevel,regularOpeningHours,photos.name,'
      'websiteUri,internationalPhoneNumber,googleMapsUri';

  // ---------------------------------------------------------------------------
  // Nearby search
  // ---------------------------------------------------------------------------

  Future<List<Map<String, dynamic>>> searchNearby({
    required double lat,
    required double lng,
    required double radius,
    String? category,
    /// When provided, sends `includedTypes` (matches ANY type in the place's
    /// type list) instead of `includedPrimaryTypes`. Use this to search for
    /// multiple related types in a single API call.
    List<String>? types,
    // Kept for API compatibility with the legacy service. The (New) API
    // doesn't do pagination on searchNearby — it returns up to 20 results
    // per request. If you need more, widen the radius or split the query.
    int maxPages = 1,
  }) async {
    // Round coordinates to 0.01 degrees (~1.1 km) so nearby calls from
    // slightly different lat/lngs hit the same cache entry.
    final roundedLat = (lat * 100).round() / 100;
    final roundedLng = (lng * 100).round() / 100;
    final typesKey = types != null ? types.join(',') : (category ?? 'all');
    final cacheKey =
        'nearby_${roundedLat}_${roundedLng}_${radius.round()}_$typesKey';

    final cached = _nearbyCache[cacheKey];
    if (cached != null && !cached.isExpired) return cached.data;

    // Request coalescing: if an identical request is already in flight,
    // await its future instead of firing a duplicate request.
    final inflight = _inflightNearby[cacheKey];
    if (inflight != null) return inflight;

    final future = _searchNearbyImpl(
      lat: lat,
      lng: lng,
      radius: radius,
      category: category,
      types: types,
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

  Future<List<Map<String, dynamic>>> _searchNearbyImpl({
    required double lat,
    required double lng,
    required double radius,
    required String? category,
    required List<String>? types,
    required String cacheKey,
    required _CacheEntry<List<Map<String, dynamic>>>? cached,
  }) async {
    final body = <String, dynamic>{
      'maxResultCount': 20,
      'locationRestriction': {
        'circle': {
          'center': {'latitude': lat, 'longitude': lng},
          'radius': radius,
        },
      },
    };

    if (types != null && types.isNotEmpty) {
      // Multi-type search: matches places with ANY of these types.
      body['includedTypes'] = types;
    } else if (category != null && category.isNotEmpty && category != 'other') {
      final primary = _categoryToNewType[category] ?? category;
      body['includedPrimaryTypes'] = [primary];
    }

    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '$_baseUrl/places:searchNearby',
        data: body,
        options: Options(
          headers: {
            'Content-Type': 'application/json',
            'X-Goog-Api-Key': _apiKey,
            'X-Goog-FieldMask': _nearbyFieldMask,
          },
        ),
      );

      final places =
          (response.data?['places'] as List? ?? []).cast<Map<String, dynamic>>();
      final transformed = places.map(_transformPlaceToLegacy).toList();

      _evictIfNeeded(_nearbyCache);
      _nearbyCache[cacheKey] =
          _CacheEntry(transformed, DateTime.now().add(_nearbyTtl));
      return transformed;
    } on DioException catch (e) {
      // On network failure, serve stale cache rather than blowing up — mobile
      // driving scenarios often hit flaky towers and a slightly-stale place
      // list is far better than an error state.
      if (cached != null) return cached.data;
      debugPrint('[PlacesService] Nearby search failed: ${e.message}');
      throw PlacesException('Nearby search failed: ${e.message}');
    }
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
        '$_baseUrl/places/$placeId',
        options: Options(
          headers: {
            'X-Goog-Api-Key': _apiKey,
            'X-Goog-FieldMask': _detailsFieldMask,
          },
        ),
      );

      final data = response.data ?? {};
      final result = _transformPlaceToLegacy(data);

      _evictIfNeeded(_detailsCache);
      _detailsCache[placeId] =
          _CacheEntry(result, DateTime.now().add(_detailsTtl));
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
    // sessionToken is accepted for API compatibility with the legacy service
    // but the (New) Autocomplete endpoint doesn't use it the same way.
    String? sessionToken,
    double? locationLat,
    double? locationLng,
    double? radius,
  }) async {
    final cacheKey =
        'ac_${query.toLowerCase().trim()}_${locationLat?.toStringAsFixed(1)}_${locationLng?.toStringAsFixed(1)}';

    final cached = _autocompleteCache[cacheKey];
    if (cached != null && !cached.isExpired) return cached.data;

    final body = <String, dynamic>{
      'input': query,
    };
    if (locationLat != null && locationLng != null) {
      body['locationBias'] = {
        'circle': {
          'center': {'latitude': locationLat, 'longitude': locationLng},
          'radius': radius ?? 500000,
        },
      };
    }

    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '$_baseUrl/places:autocomplete',
        data: body,
        options: Options(
          headers: {
            'Content-Type': 'application/json',
            'X-Goog-Api-Key': _apiKey,
          },
        ),
      );

      final suggestions =
          (response.data?['suggestions'] as List? ?? []).cast<Map<String, dynamic>>();

      // Flatten {placePrediction: {placeId, text.text, structuredFormat: ...}}
      // into the legacy shape callers expect:
      //   {place_id, description, structured_formatting: {main_text, secondary_text}}
      final results = <Map<String, dynamic>>[];
      for (final s in suggestions) {
        final pp = s['placePrediction'] as Map<String, dynamic>?;
        if (pp == null) continue;
        final structured = pp['structuredFormat'] as Map<String, dynamic>?;
        results.add({
          'place_id': pp['placeId'] as String? ?? '',
          'description':
              (pp['text'] as Map<String, dynamic>?)?['text'] as String? ?? '',
          'structured_formatting': {
            'main_text':
                (structured?['mainText'] as Map<String, dynamic>?)?['text'] as String? ??
                    '',
            'secondary_text':
                (structured?['secondaryText'] as Map<String, dynamic>?)?['text'] as String? ??
                    '',
          },
          'types': (pp['types'] as List?)?.cast<String>() ?? const [],
        });
      }

      _evictIfNeeded(_autocompleteCache);
      _autocompleteCache[cacheKey] =
          _CacheEntry(results, DateTime.now().add(_autocompleteTtl));
      return results;
    } on DioException catch (e) {
      if (cached != null) return cached.data;
      throw PlacesException('Autocomplete failed: ${e.message}');
    }
  }

  // ---------------------------------------------------------------------------
  // Photos
  // ---------------------------------------------------------------------------

  /// Build a photo URL for a photo reference.
  ///
  /// In Places API (New), photos are addressed by their full resource name
  /// (e.g. `places/{placeId}/photos/{photoId}`). The legacy service stored
  /// only the `photo_reference` opaque string. During the migration window
  /// we accept either form:
  ///   - Full resource name starting with `places/` → new API photo media URL.
  ///   - Anything else → assumed legacy and passed through to the old URL as
  ///     a fallback. Once all cached references expire (2h), all paths go
  ///     through the new API.
  String getPlacePhotoUrl({
    required String photoReference,
    int maxWidth = 400,
  }) {
    if (photoReference.startsWith('places/')) {
      // New API — returns an HTTP redirect to the CDN, which
      // CachedNetworkImage follows transparently.
      return '$_baseUrl/$photoReference/media'
          '?maxWidthPx=$maxWidth'
          '&maxHeightPx=$maxWidth'
          '&key=$_apiKey';
    }
    // Legacy fallback for any leftover cached references.
    return 'https://maps.googleapis.com/maps/api/place/photo'
        '?maxwidth=$maxWidth'
        '&photo_reference=$photoReference'
        '&key=$_apiKey';
  }

  // ---------------------------------------------------------------------------
  // Transformation: (New) shape → legacy shape
  // ---------------------------------------------------------------------------

  /// Transforms a Places API (New) place JSON into the legacy shape so that
  /// existing callers which read `place_id`, `geometry.location.lat/lng`,
  /// `name`, `rating`, `user_ratings_total`, `photos[0].photo_reference`,
  /// `types`, `price_level`, `opening_hours.open_now`, `formatted_address`
  /// continue to work without modification.
  Map<String, dynamic> _transformPlaceToLegacy(Map<String, dynamic> p) {
    final displayName = p['displayName'] as Map<String, dynamic>?;
    final location = p['location'] as Map<String, dynamic>?;
    final photos = (p['photos'] as List?) ?? const [];
    final openingHours = p['regularOpeningHours'] as Map<String, dynamic>?;

    // Map (New) priceLevel enum strings to legacy integer 0..4.
    int? priceLevelInt;
    final priceLevelRaw = p['priceLevel'];
    if (priceLevelRaw is String) {
      priceLevelInt = const {
        'PRICE_LEVEL_FREE': 0,
        'PRICE_LEVEL_INEXPENSIVE': 1,
        'PRICE_LEVEL_MODERATE': 2,
        'PRICE_LEVEL_EXPENSIVE': 3,
        'PRICE_LEVEL_VERY_EXPENSIVE': 4,
      }[priceLevelRaw];
    } else if (priceLevelRaw is int) {
      priceLevelInt = priceLevelRaw;
    }

    return <String, dynamic>{
      'place_id': p['id'] as String? ?? '',
      'name': displayName?['text'] as String? ?? 'Unknown',
      'types': (p['types'] as List?)?.cast<String>() ?? const [],
      'geometry': {
        'location': {
          'lat': (location?['latitude'] as num?)?.toDouble() ?? 0.0,
          'lng': (location?['longitude'] as num?)?.toDouble() ?? 0.0,
        },
      },
      'rating': (p['rating'] as num?)?.toDouble(),
      'user_ratings_total': p['userRatingCount'] as int?,
      'price_level': priceLevelInt,
      'formatted_address': p['formattedAddress'] as String?,
      'website': p['websiteUri'] as String?,
      'formatted_phone_number': p['internationalPhoneNumber'] as String?,
      'url': p['googleMapsUri'] as String?,
      // Photos — store the new-format resource name in the legacy
      // `photo_reference` slot so callers can keep using getPlacePhotoUrl.
      'photos': photos.map((photo) {
        final m = photo as Map<String, dynamic>;
        return {
          'photo_reference': m['name'] as String? ?? '',
        };
      }).toList(),
      'opening_hours': {
        'open_now': openingHours?['openNow'] as bool?,
      },
    };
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
