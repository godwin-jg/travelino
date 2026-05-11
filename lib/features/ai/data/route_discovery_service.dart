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

  static const _nonTouristTypes = {
    'pharmacy',
    'hospital',
    'doctor',
    'dentist',
    'gas_station',
    'atm',
    'bank',
    'car_repair',
    'car_wash',
    'laundry',
    'store',
    'supermarket',
    'convenience_store',
    'electronics_store',
    'hardware_store',
    'home_goods_store',
    'insurance_agency',
    'lawyer',
    'real_estate_agency',
    'accounting',
    'post_office',
    'local_government_office',
  };

  static const _defaultProbeIntervalKm = 50.0;
  static const _denseProbeIntervalKm = 30.0;
  static const _skipOriginRadiusKm = 10.0;
  static const _maxBalancedPlaces = 48;
  static const _maxCategoryShare = 0.30;
  static const _maxCategoryAbsolute = 10;
  static const _distanceSoftCapKm = 20.0;
  static const _localShare = 0.25;
  static const _minLocalPlaces = 4;

  /// Maximum number of concurrent Places API requests in flight at once.
  ///
  /// Without this cap, long routes (500km+) could fire 40+ parallel probes
  /// each fanning out to 6 search types — hitting API rate limits and
  /// blowing past memory budgets. 5 in flight is a sweet spot that keeps
  /// latency low while staying polite to the API.
  static const _maxConcurrentRequests = 5;

  /// Base search types for the legacy Places API. Each type fires its own
  /// `nearbysearch` call with pagination (up to 40 results per probe with
  /// maxPages: 2). The legacy API supports `natural_feature` which is a
  /// very broad and useful bucket for scenic/nature spots.
  static const _baseSearchTypes = <String>[
    'tourist_attraction',
    'hindu_temple',
    'church',
    'place_of_worship',
    'natural_feature',
    'point_of_interest',
    'museum',
    'park',
  ];

  /// Vibe-specific extra search types. When a vibe is active, these types
  /// are ADDED to the base types for that discovery run, giving the API
  /// extra result budget for types the traveler actually cares about.
  static const _vibeExtraTypes = <String, List<String>>{
    'Spiritual': ['hindu_temple', 'church', 'place_of_worship'],
    'Adventure': ['natural_feature', 'park', 'campground'],
    'Scenic': ['natural_feature', 'park'],
    'Foodie': ['restaurant', 'cafe', 'food'],
    'Offbeat': ['point_of_interest'],
    'Heritage': ['museum'],
  };

  Future<RouteDiscoveryResult> discoverAlongRoute({
    required LatLng origin,
    required LatLng destination,
    List<LatLng>? existingWaypoints,
    double? searchRadiusMeters,
    List<String> vibeTags = const [],
  }) async {
    // Assemble the effective search types: base + any vibe-specific boosts.
    final effectiveTypes = <String>{
      ..._baseSearchTypes,
      for (final tag in vibeTags)
        ...?_vibeExtraTypes[tag],
    }.toList();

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

    final placeMap = <String, DiscoveredPlace>{};
    final probedPoints = <String>{};

    for (final route in routes) {
      final probes = _samplePolylineDensityAware(
        route.polylinePoints,
        origin,
        route.summary,
      );

      // Adaptive radius: shorter routes don't need a 50km sweep.
      final radius = searchRadiusMeters ??
          (route.distanceKm < 150 ? 25000.0 : 50000.0);

      // Collect unique probes across all routes before firing requests.
      final uniqueProbes = <LatLng>[];
      for (final probe in probes) {
        final probeKey = '${(probe.latitude * 100).round()}_${(probe.longitude * 100).round()}';
        if (!probedPoints.contains(probeKey)) {
          probedPoints.add(probeKey);
          uniqueProbes.add(probe);
        }
      }

      // Build the full cross product of (probe × search-type) tasks, then
      // execute with bounded concurrency so we never have more than
      // [_maxConcurrentRequests] Places API calls in flight at once.
      // Legacy API: maxPages: 2 gives us up to 40 results per call.
      final tasks = <Future<void> Function()>[];
      for (final probe in uniqueProbes) {
        for (final searchType in effectiveTypes) {
          tasks.add(() async {
            try {
              final results = await _places.searchNearby(
                lat: probe.latitude,
                lng: probe.longitude,
                radius: radius,
                category: searchType,
                maxPages: 2,
              );
              for (final place in results) {
                _processPlace(place, route, placeMap);
              }
            } catch (_) {
              // Non-fatal: skip failed probe/type
            }
          });
        }
      }
      await _runBounded(tasks, _maxConcurrentRequests);
    }

    final places = _rankAndBalancePlaces(
      placeMap.values.toList(),
      vibeTags: vibeTags,
    );

    // Places start deselected — the user opts in by tapping each one.
    // (We used to auto-select isMustVisit here, but it made the map feel
    // pre-decided and fought the Google Maps-style "tap to add" mental model.)

    return RouteDiscoveryResult(routes: routes, places: places);
  }

  List<DiscoveredPlace> _rankAndBalancePlaces(
    List<DiscoveredPlace> candidates, {
    required List<String> vibeTags,
  }) {
    if (candidates.isEmpty) return const [];

    final maxPlaces = min(_maxBalancedPlaces, candidates.length);
    final maxPerCategory = min(
      _maxCategoryAbsolute,
      max(4, (maxPlaces * _maxCategoryShare).ceil()),
    );

    final scored = candidates
        .map((p) => (place: p, score: _placeScore(p, vibeTags)))
        .toList()
      ..sort((a, b) => b.score.compareTo(a.score));

    final selected = <DiscoveredPlace>[];
    final categoryCounts = <String, int>{};
    final selectedIds = <String>{};

    // Keep Local mode useful: reserve a portion of slots for local gems.
    final localCandidates = scored.where((e) => e.place.isLocal).toList();
    final offbeatBoost = vibeTags.any((v) => v.toLowerCase() == 'offbeat');
    final localTargetShare = offbeatBoost ? 0.35 : _localShare;
    final localTarget = min(
      localCandidates.length,
      max(_minLocalPlaces, (maxPlaces * localTargetShare).round()),
    );

    for (final entry in localCandidates) {
      if (selected.length >= localTarget) break;
      final category = entry.place.displayCategory;
      final used = categoryCounts[category] ?? 0;
      if (used >= maxPerCategory) continue;
      selected.add(entry.place);
      selectedIds.add(entry.place.placeId);
      categoryCounts[category] = used + 1;
    }

    for (final entry in scored) {
      if (selected.length >= maxPlaces) break;
      if (selectedIds.contains(entry.place.placeId)) continue;
      final category = entry.place.displayCategory;
      final used = categoryCounts[category] ?? 0;
      if (used >= maxPerCategory) continue;
      selected.add(entry.place);
      selectedIds.add(entry.place.placeId);
      categoryCounts[category] = used + 1;
    }

    if (selected.length < maxPlaces) {
      for (final entry in scored) {
        if (selected.length >= maxPlaces) break;
        if (selectedIds.contains(entry.place.placeId)) continue;
        selected.add(entry.place);
        selectedIds.add(entry.place.placeId);
      }
    }

    return selected;
  }

  double _placeScore(DiscoveredPlace place, List<String> vibeTags) {
    final ratingNorm = ((place.rating ?? 0) / 5.0).clamp(0.0, 1.0);
    final reviews = (place.userRatingsTotal ?? 0).toDouble();
    final reviewsNorm = (log(1 + reviews) / log(1 + 5000)).clamp(0.0, 1.0);
    final distanceNorm =
        (1 - (place.distanceFromRouteKm / _distanceSoftCapKm)).clamp(0.0, 1.0);

    final vibeBoost = _matchesVibe(place, vibeTags) ? 1.0 : 0.0;
    final openNow = place.openNow == null
        ? 0.5
        : (place.openNow! ? 1.0 : 0.0);
    final mustVisitBonus = place.isMustVisit ? 0.08 : 0.0;

    return 0.35 * distanceNorm +
        0.30 * ratingNorm +
        0.20 * reviewsNorm +
        0.10 * vibeBoost +
        0.05 * openNow +
        mustVisitBonus;
  }

  bool _matchesVibe(DiscoveredPlace place, List<String> vibeTags) {
    if (vibeTags.isEmpty) return false;
    final normalized = vibeTags.map((v) => v.toLowerCase()).toSet();
    final category = place.category ?? '';

    if (normalized.contains('spiritual') && category == 'temple') return true;
    if (normalized.contains('heritage') && category == 'landmark') return true;
    if (normalized.contains('adventure') &&
        (category == 'nature' || category == 'park')) {
      return true;
    }
    if (normalized.contains('scenic') &&
        (category == 'nature' || category == 'viewpoint' || category == 'park')) {
      return true;
    }
    if (normalized.contains('offbeat') && place.isLocal) return true;
    if (normalized.contains('foodie') && category == 'poi') return true;
    return false;
  }

  void _processPlace(
    Map<String, dynamic> place,
    RouteOption route,
    Map<String, DiscoveredPlace> placeMap,
  ) {
    final placeId = place['place_id'] as String?;
    if (placeId == null) return;

    final types = (place['types'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList() ??
        [];

    if (_isNonTouristPlace(types)) return;

    final geometry = place['geometry'] as Map<String, dynamic>?;
    final location = geometry?['location'] as Map<String, dynamic>?;
    if (location == null) return;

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
      final category = _inferCategory(types);

      final photos = place['photos'] as List<dynamic>?;
      String? photoRef;
      if (photos != null && photos.isNotEmpty) {
        photoRef =
            (photos[0] as Map<String, dynamic>)['photo_reference'] as String?;
      }

      final openingHours = place['opening_hours'] as Map<String, dynamic>?;
      final openNow = openingHours?['open_now'] as bool?;
      final priceLevel = place['price_level'] as int?;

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
        openNow: openNow,
        priceLevel: priceLevel,
      );
    }
  }

  /// Density-aware polyline sampling:
  /// - Skips probes within [_skipOriginRadiusKm] of origin (user knows their area)
  /// - Uses tighter interval for routes containing ghat/hill/mountain keywords
  /// - Always includes a probe near the destination
  List<LatLng> _samplePolylineDensityAware(
    List<LatLng> points,
    LatLng origin,
    String routeSummary,
  ) {
    if (points.isEmpty) return [];

    final isDenseRoute = _isDenseArea(routeSummary);
    final interval = isDenseRoute ? _denseProbeIntervalKm : _defaultProbeIntervalKm;

    final probes = <LatLng>[];
    var accumulated = 0.0;
    var totalFromOrigin = 0.0;

    for (var i = 1; i < points.length; i++) {
      final d = _haversineKm(points[i - 1], points[i]);
      accumulated += d;
      totalFromOrigin += d;

      if (accumulated >= interval) {
        // Skip probes near origin
        if (totalFromOrigin > _skipOriginRadiusKm) {
          probes.add(points[i]);
        }
        accumulated = 0;
      }
    }

    // For short routes (< 100km), force a mid-route probe
    if (totalFromOrigin < 100 && points.length > 2) {
      final midIdx = points.length ~/ 2;
      final midPoint = points[midIdx];
      final tooCloseToMid = probes.any(
        (p) => _haversineKm(p, midPoint) < interval * 0.3,
      );
      if (!tooCloseToMid) {
        probes.add(midPoint);
      }
    }

    // Always include destination
    if (points.length > 1) {
      final lastPoint = points.last;
      final tooCloseToExisting = probes.any(
        (p) => _haversineKm(p, lastPoint) < 10,
      );
      if (!tooCloseToExisting) {
        probes.add(lastPoint);
      }
    }

    return probes;
  }

  bool _isDenseArea(String summary) {
    final lower = summary.toLowerCase();
    return lower.contains('ghat') ||
        lower.contains('hill') ||
        lower.contains('mountain') ||
        lower.contains('scenic') ||
        lower.contains('coast');
  }

  bool _isNonTouristPlace(List<String> types) {
    if (types.contains('tourist_attraction')) return false;
    return types.any((t) => _nonTouristTypes.contains(t));
  }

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

  /// Runs [tasks] with at most [concurrency] executing at any given moment.
  /// A classic semaphore-style bounded pool — keeps API load flat while
  /// still working through the queue as fast as the slowest requests allow.
  Future<void> _runBounded(
    List<Future<void> Function()> tasks,
    int concurrency,
  ) async {
    if (tasks.isEmpty) return;
    final iterator = tasks.iterator;
    final workers = List.generate(
      concurrency.clamp(1, tasks.length),
      (_) => _worker(iterator),
    );
    await Future.wait(workers);
  }

  Future<void> _worker(Iterator<Future<void> Function()> iterator) async {
    while (iterator.moveNext()) {
      await iterator.current();
    }
  }

  static const _templeTypes = {
    'hindu_temple', 'buddhist_temple', 'church', 'mosque',
    'synagogue', 'place_of_worship',
  };
  static const _landmarkTypes = {
    'cultural_landmark', 'historical_landmark', 'monument', 'castle',
  };
  static const _natureTypes = {
    'scenic_spot', 'beach', 'nature_preserve', 'mountain_peak',
    'hiking_area', 'lake', 'wildlife_park', 'botanical_garden',
    'natural_feature', 'campground',
  };
  static const _museumTypes = {'museum', 'art_gallery'};
  static const _entertainmentTypes = {
    'amusement_park', 'zoo', 'aquarium', 'observation_deck',
  };

  String? _inferCategory(List<String> types) {
    if (types.any(_museumTypes.contains)) return 'museum';
    if (types.contains('park') || types.contains('national_park')) return 'park';
    if (types.any(_templeTypes.contains)) return 'temple';
    if (types.any(_landmarkTypes.contains)) return 'landmark';
    if (types.any(_natureTypes.contains)) return 'nature';
    if (types.any(_entertainmentTypes.contains)) return 'attraction';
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
