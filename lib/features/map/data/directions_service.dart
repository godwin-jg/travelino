// coverage:ignore-file

import 'package:dio/dio.dart';
import 'package:flutter_polyline_points/flutter_polyline_points.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/api_proxy.dart';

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

  /// Null records a ZERO_RESULTS answer (negative cache), so retrying an
  /// unroutable request doesn't bill again within the TTL.
  final DirectionsResult? data;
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

/// Directions and Distance Matrix (legacy web services), through the API
/// proxy; Google directly with the `.env.direct` key in debug direct mode.
class DirectionsService {
  DirectionsService({Dio? dio})
      : _dio = ApiProxyInterceptor.install(
          dio ?? Dio(),
          ApiProxyInterceptor.maps,
        );

  final Dio _dio;
  final _polylinePoints = PolylinePoints();

  static String get _baseUrl => ApiProxy.enabled
      ? ApiProxy.url('maps/directions/json')
      : 'https://maps.googleapis.com/maps/api/directions/json';
  static String get _distanceMatrixBaseUrl => ApiProxy.enabled
      ? ApiProxy.url('maps/distancematrix/json')
      : 'https://maps.googleapis.com/maps/api/distancematrix/json';

  /// GET [url]. The proxy's own refusals (daily quota, signed out) become
  /// an `Exception` with its user-facing message, like the other routing
  /// failures; anything else is rethrown unchanged.
  Future<Response<Map<String, dynamic>>> _get(
    String url,
    Map<String, dynamic> query,
  ) async {
    try {
      return await _dio.get<Map<String, dynamic>>(
        url,
        queryParameters: query,
      );
    } on DioException catch (e) {
      final proxyError = ApiProxy.errorFrom(e);
      if (proxyError != null) throw Exception(proxyError.message);
      rethrow;
    }
  }

  // Cache directions / matrix results for 1 hour. Insertion-ordered, so the
  // oldest entries are evicted first once the cap is reached.
  static final _cache = <String, _DirCacheEntry>{};
  static final _inflight = <String, Future<DirectionsResult>>{};
  static const _ttl = Duration(hours: 1);
  static const _maxCacheEntries = 60;

  /// Exact (~1 m) coordinate key. The cache only dedupes identical requests;
  /// rounding coarser returned a different stop set's route.
  static String _exactKey(LatLng p) =>
      '${p.latitude.toStringAsFixed(5)},${p.longitude.toStringAsFixed(5)}';

  static void _store(String key, DirectionsResult? data) {
    _cache.remove(key);
    if (_cache.length >= _maxCacheEntries) {
      _cache.removeWhere((_, v) => v.isExpired);
      while (_cache.length >= _maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
    }
    _cache[key] = _DirCacheEntry(data, DateTime.now().add(_ttl));
  }

  /// Serves [cacheKey] from the cache (re-throwing a cached ZERO_RESULTS),
  /// joins an identical in-flight request, or runs [fetch] and caches it.
  Future<DirectionsResult> _cached(
    String cacheKey,
    Future<DirectionsResult> Function() fetch,
  ) async {
    final cached = _cache[cacheKey];
    if (cached != null && !cached.isExpired) {
      final data = cached.data;
      if (data == null) throw const ZeroResultsException();
      return data;
    }
    final inflight = _inflight[cacheKey];
    if (inflight != null) return inflight;

    final future = () async {
      try {
        final result = await fetch();
        _store(cacheKey, result);
        return result;
      } on ZeroResultsException {
        _store(cacheKey, null);
        rethrow;
      }
    }();
    _inflight[cacheKey] = future;
    try {
      return await future;
    } finally {
      _inflight.remove(cacheKey);
    }
  }

  Future<DirectionsResult> getDirections({
    required LatLng origin,
    required LatLng destination,
    List<LatLng>? waypoints,
    bool alternatives = true,
  }) {
    final wps = waypoints ?? const <LatLng>[];
    final cacheKey =
        'dir_${_exactKey(origin)}_${_exactKey(destination)}_${wps.map(_exactKey).join('|')}_$alternatives';
    return _cached(
      cacheKey,
      () => _requestDirections({
        'origin': '${origin.latitude},${origin.longitude}',
        'destination': '${destination.latitude},${destination.longitude}',
        'alternatives': wps.isEmpty && alternatives,
        if (wps.isNotEmpty)
          'waypoints':
              'optimize:true|${wps.map((w) => '${w.latitude},${w.longitude}').join('|')}',
      }),
    );
  }

  /// Reachability probe: whether a driving route exists from [origin] through
  /// [waypoints] (in the given order) to [destination]. Used to pinpoint
  /// unroutable stops after a ZERO_RESULTS. No waypoint optimisation (that
  /// bills as Directions Advanced) and no alternatives; positive and negative
  /// answers are cached, so retries cost nothing. Other failures throw.
  Future<bool> canRoute({
    required LatLng origin,
    required LatLng destination,
    required List<LatLng> waypoints,
  }) async {
    final cacheKey =
        'probe_${_exactKey(origin)}_${_exactKey(destination)}_${waypoints.map(_exactKey).join('|')}';
    try {
      await _cached(
        cacheKey,
        () => _requestDirections({
          'origin': '${origin.latitude},${origin.longitude}',
          'destination': '${destination.latitude},${destination.longitude}',
          'alternatives': false,
          if (waypoints.isNotEmpty)
            'waypoints':
                waypoints.map((w) => '${w.latitude},${w.longitude}').join('|'),
        }),
      );
      return true;
    } on ZeroResultsException {
      return false;
    }
  }

  Future<DirectionsResult> _requestDirections(
    Map<String, dynamic> query,
  ) async {
    final response = await _get(_baseUrl, query);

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

    return DirectionsResult(routes: routes);
  }

  /// Driving time/distance from [origin] to each of [destinations] (marker
  /// hints). Basic Distance Matrix elements only — no `departure_time` /
  /// `traffic_model`, which would bill every element at the Advanced rate.
  /// The origin is keyed at ~1 km (2 decimals): callers pass a throttled
  /// origin, and a hint from a point up to ~1 km away is good enough.
  Future<List<TravelEstimate?>> getTravelEstimates({
    required LatLng origin,
    required List<LatLng> destinations,
  }) async {
    if (destinations.isEmpty) return const [];

    // Distance Matrix supports batching, but we still cap to keep payloads
    // small and within stricter project quotas.
    final capped = destinations.take(25).toList(growable: false);
    // Request (and key) the destinations as a sorted, de-duplicated set, so
    // re-ordering the same stops reuses the cached matrix instead of billing
    // a new one; results are mapped back to the caller's order below.
    final byKey = <String, LatLng>{for (final d in capped) _exactKey(d): d};
    final sortedKeys = byKey.keys.toList()..sort();
    final oKey =
        '${origin.latitude.toStringAsFixed(2)},${origin.longitude.toStringAsFixed(2)}';
    final cacheKey = 'matrix_${oKey}_${sortedKeys.join('|')}';
    final result = await _cached(
      cacheKey,
      () => _requestMatrix(
        origin: origin,
        destinations: [for (final k in sortedKeys) byKey[k]!],
      ),
    );
    final sortedEstimates =
        _toEstimates(result, expectedCount: sortedKeys.length);
    final estimateByKey = <String, TravelEstimate?>{
      for (var i = 0; i < sortedKeys.length; i++)
        sortedKeys[i]: sortedEstimates[i],
    };
    return [
      for (final d in capped) estimateByKey[_exactKey(d)],
      // Destinations past the cap get no hint.
      ...List<TravelEstimate?>.filled(destinations.length - capped.length, null),
    ];
  }

  Future<DirectionsResult> _requestMatrix({
    required LatLng origin,
    required List<LatLng> destinations,
  }) async {
    final params = <String, dynamic>{
      'origins': '${origin.latitude},${origin.longitude}',
      'destinations':
          destinations.map((d) => '${d.latitude},${d.longitude}').join('|'),
      'mode': 'driving',
      'units': 'metric',
    };

    final response = await _get(_distanceMatrixBaseUrl, params);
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

      final durationMap = e['duration'] as Map<String, dynamic>?;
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

    return DirectionsResult(routes: routes);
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
