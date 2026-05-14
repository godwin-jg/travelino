import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Reverse-geocodes lat/lng → ISO 3166-1 alpha-2 country code via Google
/// Geocoding. Used to infer the trip's currency from its start location.
class GeocodingService {
  GeocodingService({Dio? dio})
      : _dio = dio ?? Dio(),
        _apiKey = dotenv.env['GOOGLE_MAPS_API_KEY']!;

  final Dio _dio;
  final String _apiKey;

  static const _baseUrl = 'https://maps.googleapis.com/maps/api/geocode/json';

  /// Coarse in-memory cache. Rounded to 1° (~111km) — country borders rarely
  /// move at that resolution and most trip endpoints are well inside.
  static final _cache = <String, String?>{};

  /// Returns the ISO 3166-1 alpha-2 code for the country containing
  /// (`lat`, `lng`), or null on failure. Best-effort: callers should fall
  /// back to the profile currency when this returns null.
  Future<String?> countryCodeForCoordinates(double lat, double lng) async {
    final cacheKey =
        '${lat.toStringAsFixed(0)}_${lng.toStringAsFixed(0)}';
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
      for (final result in results) {
        final components = (result as Map)['address_components'] as List?;
        if (components == null) continue;
        for (final comp in components) {
          final types = ((comp as Map)['types'] as List?)?.cast<String>() ?? [];
          if (types.contains('country')) {
            final code = comp['short_name'] as String?;
            _cache[cacheKey] = code;
            return code;
          }
        }
      }
      _cache[cacheKey] = null;
      return null;
    } on DioException catch (e) {
      debugPrint('[GeocodingService] reverse geocode failed: ${e.message}');
      return null;
    }
  }
}

final geocodingServiceProvider = Provider<GeocodingService>((ref) {
  return GeocodingService();
});
