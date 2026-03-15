import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/map/data/directions_service.dart';

class RouteDiscoveryService {
  RouteDiscoveryService(this._directions, this._places);

  final DirectionsService _directions;
  final PlacesService _places;

  static const _touristTypes = [
    'tourist_attraction',
    'museum',
    'park',
    'place_of_worship',
    'point_of_interest',
  ];

  Future<RouteDiscoveryResult> discoverAlongRoute({
    required LatLng origin,
    required LatLng destination,
    List<LatLng>? existingWaypoints,
    double probeIntervalKm = 50.0,
    double searchRadiusMeters = 50000,
  }) async {
    final directionsResult = await _directions.getDirections(
      origin: origin,
      destination: destination,
      waypoints: existingWaypoints,
      alternatives: existingWaypoints == null || existingWaypoints.isEmpty,
    );

    if (!directionsResult.hasRoutes) {
      return const RouteDiscoveryResult(routes: [], places: []);
    }

    final routes = <RouteOption>[];
    for (var i = 0; i < directionsResult.routes.length && i < 3; i++) {
      final r = directionsResult.routes[i];
      routes.add(RouteOption(
        index: i,
        polylinePoints: r.polylinePoints,
        distance: r.distance,
        duration: r.duration,
        summary: r.summary,
        distanceKm: _parseDistanceKm(r.distance),
        durationMinutes: _parseDurationMinutes(r.duration),
      ));
    }

    // Sample probe points along each route and search for places
    final placeMap = <String, DiscoveredPlace>{};

    for (final route in routes) {
      final probes = _samplePolyline(route.polylinePoints, probeIntervalKm);

      // Deduplicate probes that are too close across routes
      final uniqueProbes = _deduplicateProbes(probes, probeIntervalKm * 0.4);

      for (final probe in uniqueProbes) {
        for (final type in _touristTypes) {
          try {
            final results = await _places.searchNearby(
              lat: probe.latitude,
              lng: probe.longitude,
              radius: searchRadiusMeters,
              category: type,
            );

            for (final place in results) {
              final placeId = place['place_id'] as String?;
              if (placeId == null) continue;

              final geometry = place['geometry'] as Map<String, dynamic>?;
              final location = geometry?['location'] as Map<String, dynamic>?;
              if (location == null) continue;

              final placeLat = (location['lat'] as num).toDouble();
              final placeLng = (location['lng'] as num).toDouble();

              final distFromRoute = _minDistanceToPolyline(
                LatLng(placeLat, placeLng),
                route.polylinePoints,
              );

              if (placeMap.containsKey(placeId)) {
                final existing = placeMap[placeId]!;
                if (!existing.onRouteIndices.contains(route.index)) {
                  placeMap[placeId] = existing.copyWith(
                    onRouteIndices: [...existing.onRouteIndices, route.index],
                    distanceFromRouteKm: min(
                      existing.distanceFromRouteKm,
                      distFromRoute,
                    ),
                  );
                }
              } else {
                final types = (place['types'] as List<dynamic>?)
                        ?.map((e) => e.toString())
                        .toList() ??
                    [];
                final category = _inferCategory(types);

                final photos = place['photos'] as List<dynamic>?;
                String? photoRef;
                if (photos != null && photos.isNotEmpty) {
                  photoRef = (photos[0] as Map<String, dynamic>)['photo_reference'] as String?;
                }

                placeMap[placeId] = DiscoveredPlace(
                  placeId: placeId,
                  name: place['name'] as String? ?? 'Unknown',
                  lat: placeLat,
                  lng: placeLng,
                  category: category,
                  rating: (place['rating'] as num?)?.toDouble(),
                  userRatingsTotal: place['user_ratings_total'] as int?,
                  photoReference: photoRef,
                  onRouteIndices: [route.index],
                  distanceFromRouteKm: distFromRoute,
                );
              }
            }
          } catch (_) {
            // Non-fatal: skip failed probe
          }
        }
      }
    }

    final places = placeMap.values.toList()
      ..sort((a, b) {
        // Must-visit first, then by rating descending
        if (a.isMustVisit && !b.isMustVisit) return -1;
        if (!a.isMustVisit && b.isMustVisit) return 1;
        return (b.rating ?? 0).compareTo(a.rating ?? 0);
      });

    // Auto-select must-visit places
    for (var i = 0; i < places.length; i++) {
      if (places[i].isMustVisit) {
        places[i] = places[i].copyWith(isSelected: true);
      }
    }

    return RouteDiscoveryResult(routes: routes, places: places);
  }

  /// Walk the polyline accumulating haversine distance, emitting a probe
  /// every [intervalKm] kilometers.
  List<LatLng> _samplePolyline(List<LatLng> points, double intervalKm) {
    if (points.isEmpty) return [];

    final probes = <LatLng>[points.first];
    var accumulated = 0.0;

    for (var i = 1; i < points.length; i++) {
      final d = _haversineKm(points[i - 1], points[i]);
      accumulated += d;

      if (accumulated >= intervalKm) {
        probes.add(points[i]);
        accumulated = 0;
      }
    }

    // Always include last point
    if (probes.last != points.last) {
      probes.add(points.last);
    }

    return probes;
  }

  /// Remove probes that are within [minDistKm] of an already-kept probe.
  List<LatLng> _deduplicateProbes(List<LatLng> probes, double minDistKm) {
    final kept = <LatLng>[];
    for (final p in probes) {
      final tooClose = kept.any((k) => _haversineKm(k, p) < minDistKm);
      if (!tooClose) kept.add(p);
    }
    return kept;
  }

  /// Minimum distance in km from a point to the nearest segment of a polyline.
  double _minDistanceToPolyline(LatLng point, List<LatLng> polyline) {
    var minDist = double.infinity;
    for (var i = 0; i < polyline.length - 1; i++) {
      final d = _pointToSegmentDistKm(point, polyline[i], polyline[i + 1]);
      if (d < minDist) minDist = d;
    }
    if (polyline.isNotEmpty && minDist == double.infinity) {
      minDist = _haversineKm(point, polyline.first);
    }
    return minDist;
  }

  double _pointToSegmentDistKm(LatLng p, LatLng a, LatLng b) {
    final dAB = _haversineKm(a, b);
    if (dAB < 0.001) return _haversineKm(p, a);

    // Project and clamp
    final t = ((p.latitude - a.latitude) * (b.latitude - a.latitude) +
            (p.longitude - a.longitude) * (b.longitude - a.longitude)) /
        (dAB * dAB * 111 * 111);
    final clamped = t.clamp(0.0, 1.0);

    final projLat = a.latitude + clamped * (b.latitude - a.latitude);
    final projLng = a.longitude + clamped * (b.longitude - a.longitude);

    return _haversineKm(p, LatLng(projLat, projLng));
  }

  static double _haversineKm(LatLng a, LatLng b) {
    const R = 6371.0;
    final dLat = _toRad(b.latitude - a.latitude);
    final dLon = _toRad(b.longitude - a.longitude);
    final sinLat = sin(dLat / 2);
    final sinLon = sin(dLon / 2);
    final h = sinLat * sinLat +
        cos(_toRad(a.latitude)) * cos(_toRad(b.latitude)) * sinLon * sinLon;
    return 2 * R * asin(sqrt(h));
  }

  static double _toRad(double deg) => deg * pi / 180;

  String? _inferCategory(List<String> types) {
    if (types.contains('museum')) return 'museum';
    if (types.contains('park')) return 'park';
    if (types.contains('hindu_temple') || types.contains('place_of_worship')) {
      return 'temple';
    }
    if (types.contains('natural_feature')) return 'nature';
    if (types.contains('tourist_attraction')) return 'attraction';
    if (types.contains('point_of_interest')) return 'poi';
    return null;
  }

  double _parseDistanceKm(String distance) {
    final match = RegExp(r'([\d.]+)').firstMatch(distance);
    if (match == null) return 0;
    final value = double.tryParse(match.group(1)!) ?? 0;
    if (distance.contains('m') && !distance.contains('km')) {
      return value / 1000;
    }
    return value;
  }

  int _parseDurationMinutes(String duration) {
    var total = 0;
    final hourMatch = RegExp(r'(\d+)h').firstMatch(duration);
    final minMatch = RegExp(r'(\d+)m').firstMatch(duration);
    if (hourMatch != null) total += int.parse(hourMatch.group(1)!) * 60;
    if (minMatch != null) total += int.parse(minMatch.group(1)!);
    return total;
  }
}

final routeDiscoveryServiceProvider = Provider<RouteDiscoveryService>((ref) {
  return RouteDiscoveryService(
    ref.watch(directionsServiceProvider),
    ref.watch(placesServiceProvider),
  );
});
