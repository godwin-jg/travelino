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
    // Health & services
    'pharmacy', 'hospital', 'doctor', 'dentist',
    'veterinary_care', 'physiotherapist',
    // Money & legal
    'atm', 'bank', 'insurance_agency', 'lawyer',
    'real_estate_agency', 'accounting',
    // Auto
    'gas_station', 'car_repair', 'car_wash',
    'car_dealer', 'car_rental',
    // Daily life
    'laundry', 'post_office', 'local_government_office',
    // Education
    'school', 'primary_school', 'secondary_school',
    'university', 'kindergarten',
    // Personal care
    'gym', 'spa', 'beauty_salon', 'hair_care',
    // Govt / safety / end-of-life
    'courthouse', 'embassy', 'fire_station', 'police', 'funeral_home',
    // Transit / parking
    'transit_station', 'train_station', 'bus_station',
    'subway_station', 'light_rail_station', 'taxi_stand', 'parking',
    // Retail
    'store', 'supermarket', 'convenience_store', 'electronics_store',
    'hardware_store', 'home_goods_store',
    'clothing_store', 'department_store', 'jewelry_store', 'shoe_store',
    'shopping_mall', 'pet_store', 'book_store', 'florist', 'liquor_store',
    'bicycle_store', 'furniture_store',
    // Trade services
    'moving_company', 'painter', 'plumber', 'electrician', 'locksmith',
    'roofing_contractor', 'storage',
    // Food delivery (not dine-in)
    'meal_delivery', 'meal_takeaway',
    // Travel ops
    'travel_agency',
  };

  /// Name-keyword rejection — only unambiguous commercial noise that the
  /// type filter doesn't catch. Schools/colleges/academies/institutes are
  /// deliberately NOT here: many heritage colleges, art academies, and
  /// research institutes (e.g. observatories) are legitimate destinations,
  /// and Google's `tourist_attraction` tag isn't reliable enough to use as
  /// an escape hatch. Schools are already handled by `_nonTouristTypes`.
  static const _nonTouristNameKeywords = <String>[
    'coaching',
    'tuition',
    'training centre',
    'training center',
    'pg ',
    ' pg',
  ];

  /// Quality floor: rated places with this many reviews must clear this
  /// rating to be kept. Unrated / few-reviewed places are NOT filtered —
  /// they may be new or local gems.
  static const _minRatingFloor = 3.5;
  static const _minReviewsForRatingFloor = 50;

  /// Soft cap on total places. Only kicks in on extreme routes (e.g. dense
  /// coastal Tamil Nadu) where filtered results exceed this. Below the cap,
  /// EVERYTHING that survives filtering is shown — no per-category quotas.
  static const _softTotalCap = 150;

  static const _defaultProbeIntervalKm = 50.0;
  static const _denseProbeIntervalKm = 30.0;
  static const _skipOriginRadiusKm = 10.0;
  static const _distanceSoftCapKm = 20.0;

  /// Radius around origin / destination that counts as the "endpoint area"
  /// for the endpoint-proximity scoring bonus. Places inside this radius
  /// get a boost so famous destination landmarks aren't outranked by
  /// mid-route alternatives.
  static const _endpointBonusRadiusKm = 25.0;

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
    void Function(DiscoveredPlace place)? onPlaceDiscovered,
    void Function(int done, int total)? onProbeProgress,
  }) async {
    // Assemble the effective search types: base + any vibe-specific boosts.
    final effectiveTypes = <String>{
      ..._baseSearchTypes,
      for (final tag in vibeTags) ...?_vibeExtraTypes[tag],
    }.toList();

    final isSingleDestination =
        origin.latitude == destination.latitude &&
        origin.longitude == destination.longitude;

    if (isSingleDestination) {
      return _discoverRadial(
        destination: destination,
        effectiveTypes: effectiveTypes,
        vibeTags: vibeTags,
        radiusMeters: searchRadiusMeters ?? 25000.0,
        onPlaceDiscovered: onPlaceDiscovered,
        onProbeProgress: onProbeProgress,
      );
    }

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
      routes.add(
        RouteOption(
          index: i,
          polylinePoints: r.polylinePoints,
          distance: r.distance,
          duration: r.duration,
          summary: r.summary,
          distanceKm: _parseDistanceKm(r.distance),
          durationMinutes: _parseDurationMinutes(r.duration),
        ),
      );
    }

    final placeMap = <String, DiscoveredPlace>{};
    final probedPoints = <String>{};

    // Gather all unique probes per route first, so we can calculate the total number of tasks
    // and report progress globally.
    final routeUniqueProbes = <RouteOption, List<LatLng>>{};
    var totalUniqueProbes = 0;

    for (final route in routes) {
      final probes = _samplePolylineDensityAware(
        route.polylinePoints,
        origin,
        route.summary,
      );

      final uniqueProbes = <LatLng>[];
      for (final probe in probes) {
        final probeKey =
            '${(probe.latitude * 100).round()}_${(probe.longitude * 100).round()}';
        if (!probedPoints.contains(probeKey)) {
          probedPoints.add(probeKey);
          uniqueProbes.add(probe);
        }
      }
      routeUniqueProbes[route] = uniqueProbes;
      totalUniqueProbes += uniqueProbes.length;
    }

    // Build the full cross product of (probe × search-type) tasks, then
    // execute with bounded concurrency so we never have more than
    // [_maxConcurrentRequests] Places API calls in flight at once.
    // Legacy API: maxPages: 2 gives us up to 40 results per call.
    final tasks = <Future<void> Function()>[];
    var probesDone = 0;
    final probesTotal = totalUniqueProbes * effectiveTypes.length;
    onProbeProgress?.call(0, probesTotal);

    for (final route in routes) {
      final uniqueProbes = routeUniqueProbes[route] ?? [];
      // Adaptive radius: shorter routes don't need a 50km sweep.
      final radius =
          searchRadiusMeters ?? (route.distanceKm < 150 ? 25000.0 : 50000.0);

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
                _processPlace(place, route, placeMap, onPlaceDiscovered);
              }
            } catch (_) {
              // Non-fatal: skip failed probe/type
            } finally {
              probesDone++;
              onProbeProgress?.call(probesDone, probesTotal);
            }
          });
        }
      }
    }

    await _runBounded(tasks, _maxConcurrentRequests);

    final places = _rankAndBalancePlaces(
      placeMap.values.toList(),
      vibeTags: vibeTags,
      origin: origin,
      destination: destination,
    );

    // Places start deselected — the user opts in by tapping each one.
    // (We used to auto-select isMustVisit here, but it made the map feel
    // pre-decided and fought the Google Maps-style "tap to add" mental model.)

    return RouteDiscoveryResult(routes: routes, places: places);
  }

  Future<RouteDiscoveryResult> _discoverRadial({
    required LatLng destination,
    required List<String> effectiveTypes,
    required List<String> vibeTags,
    required double radiusMeters,
    void Function(DiscoveredPlace place)? onPlaceDiscovered,
    void Function(int done, int total)? onProbeProgress,
  }) async {
    // Create a dummy RouteOption so the rest of the app doesn't break
    final dummyRoute = RouteOption(
      index: 0,
      polylinePoints: [destination],
      distance: '0 km',
      duration: '0 mins',
      summary: 'City Stay',
      distanceKm: 0.0,
      durationMinutes: 0,
    );

    // Nearby Search API cap is 50,000 m. For larger radii, fan out with
    // satellite probes at half-radius in the four cardinal directions so we
    // cover the full requested area without exceeding the API limit.
    const double apiMax = 50000.0;
    final double clamped = radiusMeters.clamp(3000.0, 100000.0);

    final List<LatLng> probes;
    final double probeRadius;
    if (clamped <= apiMax) {
      probes = [destination];
      probeRadius = clamped;
    } else {
      probeRadius = apiMax;
      final double offsetM = clamped / 2;
      final double latOff = offsetM / 111320.0;
      final double latRad = destination.latitude * pi / 180.0;
      final double lngOff = offsetM / (111320.0 * cos(latRad));
      probes = [
        destination,
        LatLng(destination.latitude + latOff, destination.longitude),
        LatLng(destination.latitude - latOff, destination.longitude),
        LatLng(destination.latitude, destination.longitude + lngOff),
        LatLng(destination.latitude, destination.longitude - lngOff),
      ];
    }

    final placeMap = <String, DiscoveredPlace>{};
    final tasks = <Future<void> Function()>[];

    final probesTotal = probes.length * effectiveTypes.length;
    var probesDone = 0;
    onProbeProgress?.call(0, probesTotal);

    for (final probe in probes) {
      for (final searchType in effectiveTypes) {
        tasks.add(() async {
          try {
            final results = await _places.searchNearby(
              lat: probe.latitude,
              lng: probe.longitude,
              radius: probeRadius,
              category: searchType,
              maxPages: 2,
            );
            for (final place in results) {
              _processPlace(place, dummyRoute, placeMap, onPlaceDiscovered);
            }
          } catch (_) {
            // ignore
          } finally {
            probesDone++;
            onProbeProgress?.call(probesDone, probesTotal);
          }
        });
      }
    }

    await _runBounded(tasks, _maxConcurrentRequests);

    final places = _rankAndBalancePlaces(
      placeMap.values.toList(),
      vibeTags: vibeTags,
      origin: destination,
      destination: destination,
    );

    return RouteDiscoveryResult(routes: [dummyRoute], places: places);
  }

  /// Rank everything that survived filtering by composite score, then trim
  /// only the lowest-scored tail if we'd otherwise exceed [_softTotalCap].
  /// No per-category quotas — the API already returned these results because
  /// they're relevant; capping by category was throwing away good destination
  /// places to "balance" with mid-route filler.
  List<DiscoveredPlace> _rankAndBalancePlaces(
    List<DiscoveredPlace> candidates, {
    required List<String> vibeTags,
    required LatLng origin,
    required LatLng destination,
  }) {
    if (candidates.isEmpty) return const [];

    final scored =
        candidates
            .map(
              (p) => (
                place: p,
                score: _placeScore(p, vibeTags, origin, destination),
              ),
            )
            .toList()
          ..sort((a, b) => b.score.compareTo(a.score));

    final keep = scored.length > _softTotalCap
        ? scored.sublist(0, _softTotalCap)
        : scored;

    return keep.map((e) => e.place).toList();
  }

  double _placeScore(
    DiscoveredPlace place,
    List<String> vibeTags,
    LatLng origin,
    LatLng destination,
  ) {
    final ratingNorm = ((place.rating ?? 0) / 5.0).clamp(0.0, 1.0);
    final reviews = (place.userRatingsTotal ?? 0).toDouble();
    final reviewsNorm = (log(1 + reviews) / log(1 + 5000)).clamp(0.0, 1.0);
    final distanceNorm = (1 - (place.distanceFromRouteKm / _distanceSoftCapKm))
        .clamp(0.0, 1.0);

    // Endpoint-proximity bonus: places near origin or destination get a boost
    // so famous landmarks at the journey's actual endpoints aren't outranked
    // by mid-route picks. Destination is weighted higher than origin since
    // users typically already know their home area.
    final placeLatLng = LatLng(place.lat, place.lng);
    final originBonus =
        0.7 *
        (1 - (_haversineKm(placeLatLng, origin) / _endpointBonusRadiusKm))
            .clamp(0.0, 1.0);
    final destBonus =
        (1 - (_haversineKm(placeLatLng, destination) / _endpointBonusRadiusKm))
            .clamp(0.0, 1.0);
    final endpointProximity = max(originBonus, destBonus);

    final vibeBoost = _matchesVibe(place, vibeTags) ? 1.0 : 0.0;
    final openNow = place.openNow == null ? 0.5 : (place.openNow! ? 1.0 : 0.0);
    final mustVisitBonus = place.isMustVisit ? 0.08 : 0.0;

    return 0.25 * distanceNorm +
        0.25 * ratingNorm +
        0.20 * reviewsNorm +
        0.15 * endpointProximity +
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
        (category == 'nature' ||
            category == 'viewpoint' ||
            category == 'park')) {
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
    void Function(DiscoveredPlace place)? onPlaceDiscovered,
  ) {
    final placeId = place['place_id'] as String?;
    if (placeId == null) return;

    final name = place['name'] as String? ?? '';
    final types =
        (place['types'] as List<dynamic>?)?.map((e) => e.toString()).toList() ??
        [];

    if (_isNonTouristPlace(types, name)) return;

    // Quality floor: drop places that are rated AND have enough reviews to
    // be statistically meaningful AND fall below the rating threshold.
    // Unrated / few-reviewed places pass through — they may be local gems.
    final ratingRaw = (place['rating'] as num?)?.toDouble();
    final reviewsRaw = place['user_ratings_total'] as int?;
    if (ratingRaw != null &&
        ratingRaw < _minRatingFloor &&
        reviewsRaw != null &&
        reviewsRaw > _minReviewsForRatingFloor) {
      return;
    }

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
          distanceFromRouteKm: min(existing.distanceFromRouteKm, distFromRoute),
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

      final discovered = DiscoveredPlace(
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
      placeMap[placeId] = discovered;
      onPlaceDiscovered?.call(discovered);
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
    final interval = isDenseRoute
        ? _denseProbeIntervalKm
        : _defaultProbeIntervalKm;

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

    // Always include destination. Tightened the dedup radius from 10km to
    // 5km so famous destination towns get their own focused probe even if a
    // corridor probe happened to land nearby — that probe's radius covers
    // the area, but a dedicated destination probe biases the search center
    // to the actual endpoint and improves ranking of in-town landmarks.
    if (points.length > 1) {
      final lastPoint = points.last;
      final tooCloseToExisting = probes.any(
        (p) => _haversineKm(p, lastPoint) < 5,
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

  bool _isNonTouristPlace(List<String> types, String name) {
    // `tourist_attraction` is Google's positive signal — let those through
    // even if they also carry a "noisy" type (e.g. famous historic school).
    if (types.contains('tourist_attraction')) return false;
    if (types.any((t) => _nonTouristTypes.contains(t))) return true;

    final lower = name.toLowerCase();
    for (final kw in _nonTouristNameKeywords) {
      if (lower.contains(kw)) return true;
    }
    return false;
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

    final t =
        ((p.latitude - a.latitude) * (b.latitude - a.latitude) +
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
    final h =
        sinLat * sinLat +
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
    'hindu_temple',
    'buddhist_temple',
    'church',
    'mosque',
    'synagogue',
    'place_of_worship',
  };
  static const _landmarkTypes = {
    'cultural_landmark',
    'historical_landmark',
    'monument',
    'castle',
  };
  static const _natureTypes = {
    'scenic_spot',
    'beach',
    'nature_preserve',
    'mountain_peak',
    'hiking_area',
    'lake',
    'wildlife_park',
    'botanical_garden',
    'natural_feature',
    'campground',
  };
  static const _museumTypes = {'museum', 'art_gallery'};
  static const _entertainmentTypes = {
    'amusement_park',
    'zoo',
    'aquarium',
    'observation_deck',
  };

  String? _inferCategory(List<String> types) {
    if (types.any(_museumTypes.contains)) return 'museum';
    if (types.contains('park') || types.contains('national_park')) {
      return 'park';
    }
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
