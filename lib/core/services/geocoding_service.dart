import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Reverse-geocodes lat/lng → ISO 3166-1 alpha-2 country code via Google
/// Geocoding. Used to infer the trip's currency from its start location.
class GeocodingService {
  GeocodingService({Dio? dio})
    : _dio = dio ??
          Dio(
            BaseOptions(
              // A stalled network must not leave callers (publishing, the
              // home teasers) waiting for the OS to drop the connection.
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 8),
            ),
          ),
      _apiKey = dotenv.env['GOOGLE_MAPS_API_KEY'] ?? '';

  final Dio _dio;
  final String _apiKey;

  static const _baseUrl = 'https://maps.googleapis.com/maps/api/geocode/json';

  /// Coarse in-memory cache. Rounded to 1° (~111km) — country borders rarely
  /// move at that resolution and most trip endpoints are well inside.
  static final _cache = <String, String?>{};

  /// City-name cache, keyed at finer (2-decimal, ~1km) resolution since cities
  /// are smaller than countries.
  static final _cityCache = <String, String?>{};

  /// Component types for a city label, best → coarsest. First match wins.
  static const _cityTypes = [
    'locality',
    'postal_town',
    'administrative_area_level_2',
    'administrative_area_level_1',
  ];

  static String _countryKey(double lat, double lng) =>
      '${lat.toStringAsFixed(0)}_${lng.toStringAsFixed(0)}';

  static String _cityKey(double lat, double lng) =>
      '${lat.toStringAsFixed(2)}_${lng.toStringAsFixed(2)}';

  /// Only a definite answer is cached; a quota or key error may pass.
  static bool _isDefinite(Object? status) =>
      status == 'OK' || status == 'ZERO_RESULTS';

  /// Returns the ISO 3166-1 alpha-2 code for the country containing
  /// (`lat`, `lng`), or null on failure. Best-effort: callers should fall
  /// back to the profile currency when this returns null.
  Future<String?> countryCodeForCoordinates(double lat, double lng) async {
    final cacheKey = _countryKey(lat, lng);
    if (_cache.containsKey(cacheKey)) return _cache[cacheKey];

    try {
      final response = await _dio.get<Map<String, dynamic>>(
        _baseUrl,
        queryParameters: {
          'latlng': '$lat,$lng',
          'result_type': 'country',
          'key': _apiKey,
        },
      );
      final results = response.data?['results'] as List? ?? [];
      final code = _countryFrom(results);
      if (code != null || _isDefinite(response.data?['status'])) {
        _cache[cacheKey] = code;
      }
      return code;
    } on DioException catch (e) {
      debugPrint('[GeocodingService] reverse geocode failed: ${e.message}');
      return null;
    }
  }

  /// Returns the human-readable city name for (`lat`, `lng`), or null on
  /// failure. Prefers `locality`, falling back to coarser administrative areas
  /// so we still get a sensible label outside city limits. Best-effort.
  Future<String?> cityForCoordinates(double lat, double lng) async {
    final cacheKey = _cityKey(lat, lng);
    if (_cityCache.containsKey(cacheKey)) return _cityCache[cacheKey];

    try {
      final response = await _dio.get<Map<String, dynamic>>(
        _baseUrl,
        queryParameters: {'latlng': '$lat,$lng', 'key': _apiKey},
      );
      final results = response.data?['results'] as List? ?? [];
      final name = _cityFrom(results);
      if (name != null || _isDefinite(response.data?['status'])) {
        _cityCache[cacheKey] = name;
      }
      return name;
    } on DioException catch (e) {
      debugPrint('[GeocodingService] city lookup failed: ${e.message}');
      return null;
    }
  }

  /// City name and ISO country code for (`lat`, `lng`) from ONE reverse
  /// geocode: the unfiltered response's address components include the
  /// country, so this costs one billed request instead of two. Either part is
  /// null when not found; both are null on failure. Fills the caches
  /// [cityForCoordinates] and [countryCodeForCoordinates] use.
  Future<({String? city, String? countryCode})> cityAndCountryForCoordinates(
    double lat,
    double lng,
  ) async {
    final cityKey = _cityKey(lat, lng);
    final countryKey = _countryKey(lat, lng);
    if (_cityCache.containsKey(cityKey) && _cache.containsKey(countryKey)) {
      return (city: _cityCache[cityKey], countryCode: _cache[countryKey]);
    }

    try {
      final response = await _dio.get<Map<String, dynamic>>(
        _baseUrl,
        queryParameters: {'latlng': '$lat,$lng', 'key': _apiKey},
      );
      final results = response.data?['results'] as List? ?? [];
      final city = _cityFrom(results);
      final countryCode = _countryFrom(results);
      final definite = _isDefinite(response.data?['status']);
      if (city != null || definite) _cityCache[cityKey] = city;
      if (countryCode != null) {
        _cache[countryKey] = countryCode;
      } else if (definite) {
        _cache.putIfAbsent(countryKey, () => null);
      }
      return (city: city, countryCode: countryCode);
    } on DioException catch (e) {
      debugPrint('[GeocodingService] city/country lookup failed: ${e.message}');
      return (city: null, countryCode: null);
    }
  }

  /// The best city label among [results]' address components.
  static String? _cityFrom(List results) {
    for (final type in _cityTypes) {
      for (final result in results) {
        if (result is! Map) continue;
        final components = result['address_components'];
        if (components is! List) continue;
        for (final comp in components) {
          if (comp is! Map) continue;
          final types = comp['types'];
          if (types is List && types.contains(type)) {
            final name = comp['long_name']?.toString();
            if (name != null && name.isNotEmpty) return name;
          }
        }
      }
    }
    return null;
  }

  /// The ISO country code among [results]' address components.
  static String? _countryFrom(List results) {
    for (final result in results) {
      if (result is! Map) continue;
      final components = result['address_components'];
      if (components is! List) continue;
      for (final comp in components) {
        if (comp is! Map) continue;
        final types = comp['types'];
        if (types is List && types.contains('country')) {
          final code = comp['short_name']?.toString();
          if (code != null && code.isNotEmpty) return code;
        }
      }
    }
    return null;
  }
}

final geocodingServiceProvider = Provider<GeocodingService>((ref) {
  return GeocodingService();
});
