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

  /// Maximum number of concurrent Places API requests in flight at once.
  ///
  /// Without this cap, long routes (500km+) could fire 40+ parallel probes
  /// each fanning out to 6 search types — hitting API rate limits and
  /// blowing past memory budgets. 5 in flight is a sweet spot that keeps
  /// latency low while staying polite to the API.
  static const _maxConcurrentRequests = 5;

  /// Base search groups for Places API (New). Each group is sent as a
  /// single `includedTypes` request, matching places with ANY of the listed
  /// types. Crucially, (New) `searchNearby` caps results at 20 PER CALL, so
  /// each group effectively gets a 20-result budget per probe. High-density
  /// types (`hindu_temple`, `tourist_attraction`) get dedicated groups so
  /// they don't starve when co-mingled with other types.
  static const _baseGroups = <List<String>>[
    // Hindu temples dedicated — India-first: these dominate in most regions
    // and would otherwise eat the worship group's budget.
    ['hindu_temple'],
    // Other worship — lower density, safe to combine.
    ['buddhist_temple', 'church', 'mosque', 'synagogue', 'place_of_worship'],
    // Landmarks & Heritage (forts, palaces, monuments)
    ['cultural_landmark', 'historical_landmark', 'monument', 'castle'],
    // Nature & Scenic (wildlife + landscapes)
    ['national_park', 'nature_preserve', 'wildlife_park', 'botanical_garden'],
    ['scenic_spot', 'beach', 'mountain_peak', 'hiking_area', 'lake'],
    // Parks & Gardens
    ['park'],
    // Museums & Art
    ['museum', 'art_gallery'],
    // Generic tourist attraction — dedicated because this bucket is huge.
    ['tourist_attraction'],
    // Entertainment
    ['amusement_park', 'zoo', 'aquarium', 'observation_deck'],
  ];

  /// Vibe-specific boosts. When a vibe is active, the groups below are
  /// ADDED to the base groups for that discovery run — giving the API extra
  /// result budget for types the traveler actually cares about. Each entry
  /// is an extra dedicated call, so a "Spiritual" trip effectively doubles
  /// the worship-place budget instead of just re-sorting the same results.
  static const _vibeGroups = <String, List<List<String>>>{
    'Spiritual': [
      ['hindu_temple'], // extra budget
      ['church', 'mosque', 'buddhist_temple'],
    ],
    'Adventure': [
      ['hiking_area', 'mountain_peak'],
      ['adventure_sports_center', 'off_roading_area', 'campground'],
    ],
    'Scenic': [
      ['scenic_spot', 'observation_deck'],
      ['beach', 'lake', 'river'],
    ],
    'Foodie': [
      ['market', 'farmers_market'],
    ],
    'Offbeat': [
      ['cultural_landmark', 'historical_place'],
    ],
  };

  Future<RouteDiscoveryResult> discoverAlongRoute({
    required LatLng origin,
    required LatLng destination,
    List<LatLng>? existingWaypoints,
    double? searchRadiusMeters,
    List<String> vibeTags = const [],
  }) async {
    // Assemble the effective search groups: base + any vibe-specific boosts.
    // Each vibe adds dedicated calls so those types get their own 20-result
    // budget instead of starving in a shared one.
    final effectiveGroups = <List<String>>[
      ..._baseGroups,
      for (final tag in vibeTags)
        ...?_vibeGroups[tag],
    ];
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
      // Use the caller-provided radius, otherwise pick based on route length.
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

      // Build the full cross product of (probe × type-group) tasks, then
      // execute with bounded concurrency so we never have more than
      // [_maxConcurrentRequests] Places API calls in flight at once.
      final tasks = <Future<void> Function()>[];
      for (final probe in uniqueProbes) {
        for (final typeGroup in effectiveGroups) {
          tasks.add(() async {
            try {
              final results = await _places.searchNearby(
                lat: probe.latitude,
                lng: probe.longitude,
                radius: radius,
                types: typeGroup,
                maxPages: 1,
              );
              for (final place in results) {
                _processPlace(place, route, placeMap);
              }
            } catch (_) {
              // Non-fatal: skip failed probe/type-group
            }
          });
        }
      }
      await _runBounded(tasks, _maxConcurrentRequests);
    }

    final places = placeMap.values.toList()
      ..sort((a, b) {
        if (a.isMustVisit && !b.isMustVisit) return -1;
        if (!a.isMustVisit && b.isMustVisit) return 1;
        return (b.rating ?? 0).compareTo(a.rating ?? 0);
      });

    // Cap results to avoid excessive memory from images and markers
    const maxPlaces = 80;
    if (places.length > maxPlaces) {
      places.removeRange(maxPlaces, places.length);
    }

    // Places start deselected — the user opts in by tapping each one.
    // (We used to auto-select isMustVisit here, but it made the map feel
    // pre-decided and fought the Google Maps-style "tap to add" mental model.)

    return RouteDiscoveryResult(routes: routes, places: places);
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
