import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_polyline_points/flutter_polyline_points.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

class RouteInfo {
  const RouteInfo({
    required this.polylinePoints,
    required this.duration,
    required this.distance,
    required this.summary,
  });

  final List<LatLng> polylinePoints;
  final String duration;
  final String distance;
  final String summary;
}

class DirectionsResult {
  const DirectionsResult({required this.routes});

  final List<RouteInfo> routes;

  bool get hasRoutes => routes.isNotEmpty;
}

class _DirCacheEntry {
  _DirCacheEntry(this.data, this.expiresAt);
  final DirectionsResult data;
  final DateTime expiresAt;
  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

class DirectionsService {
  DirectionsService({Dio? dio})
      : _dio = dio ?? Dio(),
        _apiKey = dotenv.env['GOOGLE_MAPS_API_KEY'] ?? '';

  final Dio _dio;
  final String _apiKey;
  final _polylinePoints = PolylinePoints();

  static const _baseUrl = 'https://maps.googleapis.com/maps/api/directions/json';

  // Cache directions results for 1 hour
  static final _cache = <String, _DirCacheEntry>{};
  static const _ttl = Duration(hours: 1);

  Future<DirectionsResult> getDirections({
    required LatLng origin,
    required LatLng destination,
    List<LatLng>? waypoints,
    bool alternatives = true,
  }) async {
    // Build cache key from rounded coords + waypoints
    final oKey = '${(origin.latitude * 100).round()},${(origin.longitude * 100).round()}';
    final dKey = '${(destination.latitude * 100).round()},${(destination.longitude * 100).round()}';
    final wKey = waypoints?.map((w) => '${(w.latitude * 100).round()},${(w.longitude * 100).round()}').join('|') ?? '';
    final cacheKey = 'dir_${oKey}_${dKey}_${wKey}_$alternatives';

    final cached = _cache[cacheKey];
    if (cached != null && !cached.isExpired) return cached.data;

    final params = <String, dynamic>{
      'origin': '${origin.latitude},${origin.longitude}',
      'destination': '${destination.latitude},${destination.longitude}',
      'alternatives': alternatives,
      'key': _apiKey,
    };

    if (waypoints != null && waypoints.isNotEmpty) {
      final waypointStr = waypoints
          .map((w) => '${w.latitude},${w.longitude}')
          .join('|');
      params['waypoints'] = 'optimize:true|$waypointStr';
      params['alternatives'] = false;
    }

    final response = await _dio.get<Map<String, dynamic>>(
      _baseUrl,
      queryParameters: params,
    );

    final data = response.data;
    if (data == null) {
      throw Exception('Empty response from Directions API');
    }
    if (data['status'] != 'OK') {
      final status = data['status'];
      final errorMessage = data['error_message'] ?? '';
      
      if (status == 'ZERO_RESULTS') {
        throw Exception('No route found. Try rearranging or removing some stops.');
      } else if (status == 'MAX_WAYPOINTS_EXCEEDED') {
        throw Exception('Too many stops selected (maximum is 25).');
      } else {
        throw Exception('Routing failed: $status ($errorMessage)');
      }
    }

    final routesList = data['routes'] as List? ?? [];
    final routes = <RouteInfo>[];

    for (final route in routesList) {
      final routeMap = route as Map<String, dynamic>;
      final legs = routeMap['legs'] as List;

      var totalDurationSec = 0;
      var totalDistanceM = 0;
      for (final leg in legs) {
        final legMap = leg as Map<String, dynamic>;
        totalDurationSec += (legMap['duration']['value'] as num).toInt();
        totalDistanceM += (legMap['distance']['value'] as num).toInt();
      }

      final overviewPolyline =
          routeMap['overview_polyline']['points'] as String;
      final decoded = _polylinePoints.decodePolyline(overviewPolyline);
      final points =
          decoded.map((p) => LatLng(p.latitude, p.longitude)).toList();

      final duration = _formatDuration(totalDurationSec);
      final distance = _formatDistance(totalDistanceM);
      final summary = routeMap['summary'] as String? ?? '';

      routes.add(RouteInfo(
        polylinePoints: points,
        duration: duration,
        distance: distance,
        summary: summary,
      ));
    }

    final result = DirectionsResult(routes: routes);
    // Evict old entries
    if (_cache.length > 50) {
      _cache.removeWhere((_, v) => v.isExpired);
    }
    _cache[cacheKey] = _DirCacheEntry(result, DateTime.now().add(_ttl));
    return result;
  }

  String _formatDuration(int seconds) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    if (hours > 0) return '${hours}h ${minutes}m';
    return '${minutes}m';
  }

  String _formatDistance(int meters) {
    if (meters >= 1000) {
      final km = meters / 1000;
      return '${km.toStringAsFixed(1)} km';
    }
    return '$meters m';
  }

  static void clearCache() => _cache.clear();
}

final directionsServiceProvider = Provider<DirectionsService>((ref) {
  return DirectionsService();
});
