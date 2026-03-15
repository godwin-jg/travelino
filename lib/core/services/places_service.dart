import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class PlacesService {
  PlacesService({Dio? dio})
      : _dio = dio ?? Dio(),
        _apiKey = dotenv.env['GOOGLE_MAPS_API_KEY']!;

  final Dio _dio;
  final String _apiKey;

  static const _baseUrl = 'https://maps.googleapis.com/maps/api/place';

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
      final response = await _dio.get<Map<String, dynamic>>(
        '$_baseUrl/nearbysearch/json',
        queryParameters: params,
      );

      final results = response.data?['results'] as List? ?? [];
      return results.cast<Map<String, dynamic>>();
    } on DioException catch (e) {
      throw PlacesException('Nearby search failed: ${e.message}');
    }
  }

  Future<Map<String, dynamic>> getPlaceDetails({
    required String placeId,
  }) async {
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

      return response.data?['result'] as Map<String, dynamic>? ?? {};
    } on DioException catch (e) {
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
      return predictions.cast<Map<String, dynamic>>();
    } on DioException catch (e) {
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
