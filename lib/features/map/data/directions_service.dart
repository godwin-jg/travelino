// coverage:ignore-file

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
    this.waypointOrder = const [],
  });

  final List<LatLng> polylinePoints;
  final String duration;
  final String distance;
  final String summary;
  final List<int> waypointOrder;
}

class TravelEstimate {
  const TravelEstimate({
    required this.durationText,
    required this.distanceText,
    required this.durationMinutes,
  });

  final String durationText;
  final String distanceText;
  final int durationMinutes;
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

/// Thrown when the Directions API returns ZERO_RESULTS — lets callers
/// distinguish "no route" from other failures and attempt targeted fallbacks.
class ZeroResultsException implements Exception {
  const ZeroResultsException();
  @override
  String toString() => 'ZeroResultsException';
}

class DirectionsService {
  DirectionsService({Dio? dio})
      : _dio = dio ?? Dio(),
        _apiKey = dotenv.env['GOOGLE_MAPS_API_KEY'] ?? '';

  final Dio _dio;
  final String _apiKey;
  final _polylinePoints = PolylinePoints();

  static const _baseUrl = 'https://maps.googleapis.com/maps/api/directions/json';
  static const _distanceMatrixBaseUrl =
      'https://maps.googleapis.com/maps/api/distancematrix/json';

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
        throw const ZeroResultsException();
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
      final waypointOrder = (routeMap['waypoint_order'] as List? ?? const [])
          .map((i) => (i as num).toInt())
          .toList(growable: false);

      routes.add(RouteInfo(
        polylinePoints: points,
        duration: duration,
        distance: distance,
        summary: summary,
        waypointOrder: waypointOrder,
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

  Future<List<TravelEstimate?>> getTravelEstimates({
    required LatLng origin,
    required List<LatLng> destinations,
  }) async {
    if (destinations.isEmpty) return const [];

    // Distance Matrix supports batching, but we still cap to keep payloads
    // small and within stricter project quotas.
    final capped = destinations.take(25).toList(growable: false);
    final oKey =
        '${(origin.latitude * 1000).round()},${(origin.longitude * 1000).round()}';
    final dKey = capped
        .map((d) =>
            '${(d.latitude * 1000).round()},${(d.longitude * 1000).round()}')
        .join('|');
    final cacheKey = 'matrix_${oKey}_$dKey';
    final cached = _cache[cacheKey];
    if (cached != null && !cached.isExpired) {
      return _toEstimates(cached.data, expectedCount: destinations.length);
    }

    final params = <String, dynamic>{
      'origins': '${origin.latitude},${origin.longitude}',
      'destinations':
          capped.map((d) => '${d.latitude},${d.longitude}').join('|'),
      'mode': 'driving',
      'departure_time': 'now',
      'traffic_model': 'best_guess',
      'units': 'metric',
      'key': _apiKey,
    };

    final response = await _dio.get<Map<String, dynamic>>(
      _distanceMatrixBaseUrl,
      queryParameters: params,
    );
    final data = response.data;
    if (data == null) {
      throw Exception('Empty response from Distance Matrix API');
    }
    if (data['status'] != 'OK') {
      throw Exception('Distance Matrix failed: ${data['status']}');
    }

    final rows = data['rows'] as List? ?? const [];
    if (rows.isEmpty) {
      throw Exception('Distance Matrix returned no rows');
    }
    final firstRow = rows.first as Map<String, dynamic>;
    final elements = firstRow['elements'] as List? ?? const [];

    final routes = <RouteInfo>[];
    for (final element in elements) {
      final e = element as Map<String, dynamic>;
      if (e['status'] != 'OK') {
        routes.add(const RouteInfo(
          polylinePoints: [],
          duration: '',
          distance: '',
          summary: '',
        ));
        continue;
      }

      final durationMap =
          (e['duration_in_traffic'] ?? e['duration']) as Map<String, dynamic>?;
      final distanceMap = e['distance'] as Map<String, dynamic>?;
      final durationSec = (durationMap?['value'] as num?)?.toInt() ?? 0;
      final distanceM = (distanceMap?['value'] as num?)?.toInt() ?? 0;

      routes.add(RouteInfo(
        polylinePoints: const [],
        duration: _formatDuration(durationSec),
        distance: _formatDistance(distanceM),
        summary: '',
      ));
    }

    final result = DirectionsResult(routes: routes);
    _cache[cacheKey] = _DirCacheEntry(result, DateTime.now().add(_ttl));
    return _toEstimates(result, expectedCount: destinations.length);
  }

  List<TravelEstimate?> _toEstimates(
    DirectionsResult result, {
    required int expectedCount,
  }) {
    final estimates = <TravelEstimate?>[];
    for (final route in result.routes) {
      if (route.duration.isEmpty || route.distance.isEmpty) {
        estimates.add(null);
        continue;
      }
      estimates.add(
        TravelEstimate(
          durationText: route.duration,
          distanceText: route.distance,
          durationMinutes: _durationToMinutes(route.duration),
        ),
      );
    }
    if (estimates.length < expectedCount) {
      estimates.addAll(List<TravelEstimate?>.filled(
        expectedCount - estimates.length,
        null,
      ));
    }
    return estimates;
  }

  int _durationToMinutes(String duration) {
    final hourMatch = RegExp(r'(\d+)\s*h').firstMatch(duration);
    final minMatch = RegExp(r'(\d+)\s*m').firstMatch(duration);
    final hours = hourMatch == null ? 0 : int.parse(hourMatch.group(1)!);
    final mins = minMatch == null ? 0 : int.parse(minMatch.group(1)!);
    return hours * 60 + mins;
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
