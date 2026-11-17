import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/api_proxy.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/map/data/directions_service.dart';

/// Discovery could not search at all: every Nearby Search request failed
/// (offline, daily quota used up, signed out). When only some requests
/// fail, discovery returns what the others found instead (with a
/// [RouteDiscoveryResult.notice] when the proxy refused the rest).
class PlaceSearchUnavailableException implements Exception {
  const PlaceSearchUnavailableException(this.cause);

  static const defaultMessage =
      'We couldn\'t search for places right now. Check your connection and '
      'try again.';

  /// The error that stopped the search (a proxy refusal when there was
  /// one, else the last request's error).
  final Object? cause;

  /// The API proxy's own error behind [cause] (daily quota, signed out,
  /// ...), or null for a network or Google error.
  ApiProxyException? get proxyError =>
      RouteDiscoveryService.proxyErrorOf(cause);

  /// The daily place-search quota is used up: a retry before it resets
  /// (midnight UTC) cannot succeed, so don't offer one.
  bool get isQuotaExceeded => proxyError is ApiQuotaExceededException;

  /// User-facing: Discover shows it in its error view. The proxy's own
  /// message when it refused the search (e.g. "You've reached today's limit
  /// for place searches. It resets at midnight UTC.").
  @override
  String toString() => proxyError?.message ?? defaultMessage;
}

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

  /// Minimum probe spacing along a route. Wider search circles get wider
  /// spacing (see [_probeSpacingPerRadius]).
  static const _defaultProbeIntervalKm = 50.0;
  static const _denseProbeIntervalKm = 30.0;

  /// Probe spacing as a multiple of the search radius. Between two probes
  /// spaced 1.6 r apart the circles still cover ±0.6 r around the route
  /// (±30 km at r = 50 km, beyond the 20 km scoring cap), so the old fixed
  /// 50 km spacing only paid for overlapping results on wide radii.
  static const _probeSpacingPerRadius = 1.6;
  static const _denseProbeSpacingPerRadius = 1.2;

  /// A probe of an alternative route closer than this fraction of the search
  /// radius to a probe already planned for an earlier route is skipped: that
  /// circle is almost entirely covered already. Places are still attributed
  /// to every route they are near (see [_processPlace]).
  static const _crossRouteProbeDedupeFraction = 0.5;

  /// Legacy Nearby Search rejects radii above 50 km.
  static const _maxNearbyRadiusMeters = 50000.0;

  /// Hard ceiling on Nearby Search requests (probe x type) per discovery
  /// run. Each request is a billed Nearby Search call; before this cap a long
  /// route fanned out to several hundred (paginated) calls.
  static const _maxRequestsPerDiscovery = 30;

  static const _skipOriginRadiusKm = 10.0;
  static const _distanceSoftCapKm = 20.0;

  /// Radius around origin / destination that counts as the "endpoint area"
  /// for the endpoint-proximity scoring bonus. Places inside this radius
  /// get a boost so famous destination landmarks aren't outranked by
  /// mid-route alternatives.
  static const _endpointBonusRadiusKm = 25.0;

  /// Maximum number of concurrent Places API requests in flight at once.
  /// 5 in flight keeps latency low while staying polite to the API.
  static const _maxConcurrentRequests = 5;

  /// Primary Nearby Search filter. It runs at every probe before any other
  /// type, so the whole route is covered even when the request budget runs
  /// out, and it is never skipped by the early stop.
  static const _primarySearchType = 'tourist_attraction';

  /// Secondary filters, run after the primary pass and after any vibe
  /// extras. Every filter must be a legacy "Table 1" type, or an app category
  /// that [PlacesService] maps to a Table 1 type + keyword (e.g. `viewpoint`,
  /// `waterfall`, `mountain`). Response-only types such as `place_of_worship`,
  /// `natural_feature`, `point_of_interest` and `food` are ignored by the
  /// legacy filter: they returned unfiltered duplicates while being billed.
  static const _secondarySearchTypes = <String>[
    'hindu_temple',
    'museum',
    'park',
  ];

  /// Vibe-specific extra filters, queued right after the primary pass so the
  /// request budget goes to what the traveler cares about. Vibes without an
  /// entry (Offbeat, Heritage, Budget) are served by the base filters and
  /// the ranking.
  static const _vibeExtraTypes = <String, List<String>>{
    'Spiritual': ['church', 'mosque'],
    'Adventure': ['campground', 'mountain'],
    'Scenic': ['viewpoint', 'waterfall'],
    'Foodie': ['restaurant', 'cafe'],
  };

  /// Search filters for a run, in priority order (primary first).
  static List<String> _searchTypesFor(List<String> vibeTags) {
    return <String>{
      _primarySearchType,
      for (final tag in vibeTags) ...?_vibeExtraTypes[tag],
      ..._secondarySearchTypes,
    }.toList();
  }

  static bool _notCancelled() => false;

  /// The API proxy's own error behind a failed Places request, if any.
  static ApiProxyException? proxyErrorOf(Object? error) {
    if (error is PlacesException) return error.proxyError;
    if (error is ApiProxyException) return error;
    return null;
  }

  /// Discovers places along the route(s) from [origin] to [destination] (or
  /// around [destination] when both are equal).
  ///
  /// At most [_maxRequestsPerDiscovery] Nearby Search requests are made.
  /// [isCancelled] is checked before each queued request and after each
  /// response: once it returns true no further request is issued, no
  /// callback is invoked, and the places found so far are returned.
  ///
  /// Once the API proxy refuses one request for the whole bucket (daily
  /// quota used up, signed out), no further request is sent; the places
  /// found so far are returned with the proxy's message as
  /// [RouteDiscoveryResult.notice].
  ///
  /// Throws [PlaceSearchUnavailableException] when every Nearby Search
  /// request failed, so the caller can explain why (and offer a retry when
  /// one can help) rather than report that nothing was found.
  Future<RouteDiscoveryResult> discoverAlongRoute({
    required LatLng origin,
    required LatLng destination,
    List<LatLng>? existingWaypoints,
    double? searchRadiusMeters,
    List<String> vibeTags = const [],
    void Function(DiscoveredPlace place)? onPlaceDiscovered,
    void Function(int done, int total)? onProbeProgress,
    bool Function()? isCancelled,
  }) async {
    final cancelled = isCancelled ?? _notCancelled;
    final searchTypes = _searchTypesFor(vibeTags);

    final isSingleDestination =
        origin.latitude == destination.latitude &&
        origin.longitude == destination.longitude;

    if (isSingleDestination) {
      return _discoverRadial(
        destination: destination,
        searchTypes: searchTypes,
        vibeTags: vibeTags,
        radiusMeters: searchRadiusMeters ?? 25000.0,
        isCancelled: cancelled,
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

    if (cancelled()) {
      return RouteDiscoveryResult(routes: routes, places: const []);
    }

    // Sample probes per route. Alternatives share most of their corridor, so
    // a probe close to one already planned for an earlier route is skipped;
    // _processPlace attributes each place to every route it is near.
    final probes = <_Probe>[];
    final attributionKm = <int, double>{};
    for (final route in routes) {
      // Adaptive radius: shorter routes don't need a 50km sweep.
      final requestedRadius =
          searchRadiusMeters ?? (route.distanceKm < 150 ? 25000.0 : 50000.0);
      final radius = min(requestedRadius, _maxNearbyRadiusMeters);
      attributionKm[route.index] = requestedRadius / 1000;

      final dedupeKm = radius / 1000 * _crossRouteProbeDedupeFraction;
      final earlierRouteProbes = List<_Probe>.of(probes);
      final sampled = _samplePolylineDensityAware(
        route.polylinePoints,
        origin,
        route.summary,
        radiusKm: radius / 1000,
      );
      for (final point in sampled) {
        final covered = earlierRouteProbes.any(
          (p) => _haversineKm(p.point, point) < dedupeKm,
        );
        if (!covered) probes.add(_Probe(point, route, radius));
      }
    }

    final placeMap = <String, DiscoveredPlace>{};
    final notice = await _runRequests(
      requests: _planRequests(probes, searchTypes, anchor: destination),
      routes: routes,
      attributionKm: attributionKm,
      placeMap: placeMap,
      isCancelled: cancelled,
      onPlaceDiscovered: onPlaceDiscovered,
      onProbeProgress: onProbeProgress,
    );

    final places = _rankAndBalancePlaces(
      placeMap.values.toList(),
      vibeTags: vibeTags,
      origin: origin,
      destination: destination,
    );

    // Places start deselected — the user opts in by tapping each one.
    // (We used to auto-select isMustVisit here, but it made the map feel
    // pre-decided and fought the Google Maps-style "tap to add" mental model.)

    return RouteDiscoveryResult(routes: routes, places: places, notice: notice);
  }

  Future<RouteDiscoveryResult> _discoverRadial({
    required LatLng destination,
    required List<String> searchTypes,
    required List<String> vibeTags,
    required double radiusMeters,
    required bool Function() isCancelled,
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
    const double apiMax = _maxNearbyRadiusMeters;
    final double clamped = radiusMeters.clamp(3000.0, 100000.0);

    final List<LatLng> probePoints;
    final double probeRadius;
    if (clamped <= apiMax) {
      probePoints = [destination];
      probeRadius = clamped;
    } else {
      probeRadius = apiMax;
      final double offsetM = clamped / 2;
      final double latOff = offsetM / 111320.0;
      final double latRad = destination.latitude * pi / 180.0;
      final double lngOff = offsetM / (111320.0 * cos(latRad));
      probePoints = [
        destination,
        LatLng(destination.latitude + latOff, destination.longitude),
        LatLng(destination.latitude - latOff, destination.longitude),
        LatLng(destination.latitude, destination.longitude + lngOff),
        LatLng(destination.latitude, destination.longitude - lngOff),
      ];
    }

    final placeMap = <String, DiscoveredPlace>{};
    final notice = await _runRequests(
      requests: _planRequests(
        [for (final p in probePoints) _Probe(p, dummyRoute, probeRadius)],
        searchTypes,
        anchor: destination,
      ),
      routes: [dummyRoute],
      attributionKm: {dummyRoute.index: clamped / 1000},
      placeMap: placeMap,
      isCancelled: isCancelled,
      onPlaceDiscovered: onPlaceDiscovered,
      onProbeProgress: onProbeProgress,
    );

    final places = _rankAndBalancePlaces(
      placeMap.values.toList(),
      vibeTags: vibeTags,
      origin: destination,
      destination: destination,
    );

    return RouteDiscoveryResult(
      routes: [dummyRoute],
      places: places,
      notice: notice,
    );
  }

  /// Builds the request queue: the primary type at every probe first, then
  /// the remaining types probe by probe. Probes are visited in
  /// [_spreadOrder] (nearest [anchor] first), so when the queue is cut at
  /// [_maxRequestsPerDiscovery] the requests that remain still cover the
  /// whole area and the destination gets every category.
  List<_NearbyRequest> _planRequests(
    List<_Probe> probes,
    List<String> searchTypes, {
    required LatLng anchor,
  }) {
    if (probes.isEmpty || searchTypes.isEmpty) return const [];
    final ordered = _spreadOrder(probes, anchor);
    final requests = <_NearbyRequest>[
      for (final probe in ordered)
        _NearbyRequest(probe, searchTypes.first, isPrimary: true),
      for (final probe in ordered)
        for (final type in searchTypes.skip(1))
          _NearbyRequest(probe, type, isPrimary: false),
    ];
    if (requests.length <= _maxRequestsPerDiscovery) return requests;
    debugPrint(
      '[RouteDiscovery] Nearby Search capped at $_maxRequestsPerDiscovery of '
      '${requests.length} requests (${probes.length} probes x '
      '${searchTypes.length} types)',
    );
    return requests.sublist(0, _maxRequestsPerDiscovery);
  }

  /// Farthest-point order: the probe nearest [anchor] first, then each time
  /// the probe farthest from all probes already chosen. Any prefix of the
  /// result is spread evenly over the area.
  List<_Probe> _spreadOrder(List<_Probe> probes, LatLng anchor) {
    final remaining = [...probes];
    var first = 0;
    for (var i = 1; i < remaining.length; i++) {
      if (_haversineKm(remaining[i].point, anchor) <
          _haversineKm(remaining[first].point, anchor)) {
        first = i;
      }
    }
    final ordered = [remaining.removeAt(first)];
    final minDistance = [
      for (final p in remaining) _haversineKm(p.point, ordered.first.point),
    ];
    while (remaining.isNotEmpty) {
      var pick = 0;
      for (var i = 1; i < remaining.length; i++) {
        if (minDistance[i] > minDistance[pick]) pick = i;
      }
      final chosen = remaining.removeAt(pick);
      minDistance.removeAt(pick);
      ordered.add(chosen);
      for (var i = 0; i < remaining.length; i++) {
        minDistance[i] = min(
          minDistance[i],
          _haversineKm(remaining[i].point, chosen.point),
        );
      }
    }
    return ordered;
  }

  /// Runs [requests] with at most [_maxConcurrentRequests] in flight (one
  /// result page each). Secondary requests are skipped once [placeMap] holds
  /// [_softTotalCap] places: ranking trims anything beyond that, so further
  /// calls could only feed the trimmed tail. Stops issuing requests, and
  /// stops calling back, as soon as [isCancelled] returns true. A failed
  /// request is skipped. A proxy refusal ([ApiProxyException.isRefusal]:
  /// daily quota used up, signed out) stops the queue, since every later
  /// request would be refused too.
  ///
  /// Returns a user-facing notice when a refusal cut the search short (the
  /// proxy's message), else null. Throws [PlaceSearchUnavailableException]
  /// when every request that ran failed (and the run was not cancelled).
  Future<String?> _runRequests({
    required List<_NearbyRequest> requests,
    required List<RouteOption> routes,
    required Map<int, double> attributionKm,
    required Map<String, DiscoveredPlace> placeMap,
    required bool Function() isCancelled,
    void Function(DiscoveredPlace place)? onPlaceDiscovered,
    void Function(int done, int total)? onProbeProgress,
  }) async {
    final total = requests.length;
    var done = 0;
    var skipped = 0;
    var attempted = 0;
    var failed = 0;
    Object? lastError;
    // The first request the proxy refused for the whole bucket, and its
    // reason; no request is started after it.
    Object? refusedError;
    ApiProxyException? refusal;
    onProbeProgress?.call(0, total);

    Future<void> run(_NearbyRequest request) async {
      if (!request.isPrimary && placeMap.length >= _softTotalCap) {
        skipped++;
      } else {
        attempted++;
        try {
          final results = await _places.searchNearby(
            lat: request.probe.point.latitude,
            lng: request.probe.point.longitude,
            radius: request.probe.radiusMeters,
            category: request.type,
            maxPages: 1,
          );
          if (isCancelled()) return;
          for (final place in results) {
            _processPlace(
              place,
              probeRoute: request.probe.route,
              routes: routes,
              attributionKm: attributionKm,
              placeMap: placeMap,
              onPlaceDiscovered: onPlaceDiscovered,
            );
          }
        } catch (e) {
          // Non-fatal: skip failed probe/type (all of them failing is an
          // error, see below).
          failed++;
          lastError = e;
          final proxyError = proxyErrorOf(e);
          if (refusal == null && proxyError != null && proxyError.isRefusal) {
            refusal = proxyError;
            refusedError = e;
          }
        }
      }
      if (isCancelled()) return;
      done++;
      onProbeProgress?.call(done, total);
    }

    await _runBounded(
      [for (final request in requests) () => run(request)],
      _maxConcurrentRequests,
      // Requests already in flight finish (and keep their results).
      () => isCancelled() || refusal != null,
    );

    if (isCancelled()) {
      debugPrint(
        '[RouteDiscovery] Cancelled after $done of $total requests '
        '(${placeMap.length} places)',
      );
      return null;
    }
    final refused = refusal;
    if (refused != null) {
      debugPrint(
        '[RouteDiscovery] Proxy refused a request (${refused.reason}); '
        'stopped after $attempted of $total requests',
      );
    }
    if (attempted > 0 && failed == attempted) {
      debugPrint(
        '[RouteDiscovery] All $attempted Nearby Search requests failed: '
        '$lastError',
      );
      // The refusal explains the failure; a network error from a request
      // that was in flight alongside it would not.
      throw PlaceSearchUnavailableException(refusedError ?? lastError);
    }
    if (failed > 0) {
      debugPrint(
        '[RouteDiscovery] $failed of $attempted requests failed; '
        'showing ${placeMap.length} places from the rest',
      );
    }
    if (skipped > 0) {
      debugPrint(
        '[RouteDiscovery] Enough places (${placeMap.length}); skipped '
        '$skipped of $total requests',
      );
    }
    return refused == null
        ? null
        : 'Some places may be missing. ${refused.message}';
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

  /// Adds one Nearby Search result to [placeMap]. A new place is attributed
  /// to the route whose probe found it and to every other route within that
  /// route's search radius ([attributionKm]), so skipping overlapping probes
  /// of alternative routes doesn't hide places from them.
  void _processPlace(
    Map<String, dynamic> place, {
    required RouteOption probeRoute,
    required List<RouteOption> routes,
    required Map<int, double> attributionKm,
    required Map<String, DiscoveredPlace> placeMap,
    void Function(DiscoveredPlace place)? onPlaceDiscovered,
  }) {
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
    final reviewsRaw = (place['user_ratings_total'] as num?)?.toInt();
    if (ratingRaw != null &&
        ratingRaw < _minRatingFloor &&
        reviewsRaw != null &&
        reviewsRaw > _minReviewsForRatingFloor) {
      return;
    }

    final geometry = place['geometry'] as Map<String, dynamic>?;
    final location = geometry?['location'] as Map<String, dynamic>?;
    final placeLat = (location?['lat'] as num?)?.toDouble();
    final placeLng = (location?['lng'] as num?)?.toDouble();
    if (placeLat == null || placeLng == null) return;
    final point = LatLng(placeLat, placeLng);

    final existing = placeMap[placeId];
    if (existing != null) {
      if (!existing.onRouteIndices.contains(probeRoute.index)) {
        final distFromRoute = _minDistanceToPolyline(
          point,
          probeRoute.polylinePoints,
        );
        placeMap[placeId] = existing.copyWith(
          onRouteIndices: [...existing.onRouteIndices, probeRoute.index],
          distanceFromRouteKm: min(existing.distanceFromRouteKm, distFromRoute),
        );
      }
      return;
    }

    final onRouteIndices = <int>[];
    var distFromRoute = double.infinity;
    for (final route in routes) {
      final d = _minDistanceToPolyline(point, route.polylinePoints);
      if (route.index == probeRoute.index ||
          d <= (attributionKm[route.index] ?? 0)) {
        onRouteIndices.add(route.index);
        distFromRoute = min(distFromRoute, d);
      }
    }

    final category = _inferCategory(types);

    final photos = place['photos'] as List<dynamic>?;
    String? photoRef;
    if (photos != null && photos.isNotEmpty) {
      photoRef =
          (photos[0] as Map<String, dynamic>)['photo_reference'] as String?;
    }

    final openingHours = place['opening_hours'] as Map<String, dynamic>?;
    final openNow = openingHours?['open_now'] as bool?;
    final priceLevel = (place['price_level'] as num?)?.toInt();

    final discovered = DiscoveredPlace(
      placeId: placeId,
      name: place['name'] as String? ?? 'Unknown',
      lat: placeLat,
      lng: placeLng,
      category: category,
      rating: ratingRaw,
      userRatingsTotal: reviewsRaw,
      photoReference: photoRef,
      onRouteIndices: onRouteIndices,
      distanceFromRouteKm: distFromRoute,
      openNow: openNow,
      priceLevel: priceLevel,
    );
    placeMap[placeId] = discovered;
    onPlaceDiscovered?.call(discovered);
  }

  /// Density-aware polyline sampling:
  /// - Skips probes within [_skipOriginRadiusKm] of origin (user knows their area)
  /// - Uses tighter interval for routes containing ghat/hill/mountain keywords
  /// - Spaces probes by the search radius ([radiusKm]), never closer than
  ///   the fixed minimum intervals
  /// - Always includes a probe near the destination
  List<LatLng> _samplePolylineDensityAware(
    List<LatLng> points,
    LatLng origin,
    String routeSummary, {
    required double radiusKm,
  }) {
    if (points.isEmpty) return [];

    final isDenseRoute = _isDenseArea(routeSummary);
    final interval = isDenseRoute
        ? max(_denseProbeIntervalKm, radiusKm * _denseProbeSpacingPerRadius)
        : max(_defaultProbeIntervalKm, radiusKm * _probeSpacingPerRadius);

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
  /// No queued task starts once [isCancelled] returns true.
  Future<void> _runBounded(
    List<Future<void> Function()> tasks,
    int concurrency,
    bool Function() isCancelled,
  ) async {
    if (tasks.isEmpty) return;
    final iterator = tasks.iterator;
    final workers = List.generate(
      concurrency.clamp(1, tasks.length),
      (_) => _worker(iterator, isCancelled),
    );
    await Future.wait(workers);
  }

  Future<void> _worker(
    Iterator<Future<void> Function()> iterator,
    bool Function() isCancelled,
  ) async {
    while (!isCancelled() && iterator.moveNext()) {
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

/// A Nearby Search centre planned for [route].
class _Probe {
  const _Probe(this.point, this.route, this.radiusMeters);

  final LatLng point;
  final RouteOption route;
  final double radiusMeters;
}

/// One billed Nearby Search call: [type] searched around [probe].
class _NearbyRequest {
  const _NearbyRequest(this.probe, this.type, {required this.isPrimary});

  final _Probe probe;
  final String type;

  /// Primary-pass requests are never skipped by the early stop.
  final bool isPrimary;
}

final routeDiscoveryServiceProvider = Provider<RouteDiscoveryService>((ref) {
  return RouteDiscoveryService(
    ref.watch(directionsServiceProvider),
    ref.watch(placesServiceProvider),
  );
});
