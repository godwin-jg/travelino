import 'dart:async';
import 'dart:ui';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:travelino/core/services/app_image_cache.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:travelino/core/services/palette_cache_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/constants/map_styles.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/ui/ui.dart';
import 'package:travelino/features/ai/data/place_dedupe.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/data/route_discovery_service.dart';
import 'package:travelino/features/ai/presentation/providers/route_discovery_providers.dart';
import 'package:travelino/features/ai/presentation/widgets/place_detail_sheet.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/photo_credit.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';

class RouteDiscoveryScreen extends ConsumerStatefulWidget {
  const RouteDiscoveryScreen({
    super.key,
    required this.trip,
    required this.stops,
    this.vehicle,
  });

  final Trip trip;
  final List<Stop> stops;
  final Vehicle? vehicle;

  @override
  ConsumerState<RouteDiscoveryScreen> createState() =>
      _RouteDiscoveryScreenState();
}

class _RouteDiscoveryScreenState extends ConsumerState<RouteDiscoveryScreen> {
  bool _showLocalSpots = false;
  String _searchQuery = '';
  String? _activeCategory;
  final _sheetController = DraggableScrollableController();
  final _showScrollToTop = ValueNotifier<bool>(false);
  GoogleMapController? _mapController;
  // What the camera was last fitted to (result instance, route, radius).
  // Rebuilds from search/toggles/radius drags must not re-fit and throw
  // away the user's zoom.
  Object? _lastFitKey;
  // Local mutable copy of the trip — lets the capacity-warning sheet bump
  // the duration in place without bouncing the user back to preferences.
  late Trip _trip = widget.trip;
  // Last trip length known to be stored; the stepper only edits [_trip]
  // locally and the new value is written once when the sheet closes.
  late int? _savedDurationDays = widget.trip.durationDays;
  // The trip-length write in flight and the value it writes. Closing the
  // sheet and "Proceed" both commit, at nearly the same moment.
  ({int days, Future<bool> result})? _tripDaysWrite;

  // Radius for the discovery circle (single-destination trips only).
  // _pendingRadiusKm is what the circle visually shows; _activeRadiusKm is
  // what the last discovery run used. They diverge while the user is
  // adjusting — a "Rediscover" pill appears to commit the new value.
  double _pendingRadiusKm = 25.0;
  double _activeRadiusKm = 25.0;
  static const _radiusPresets = [25.0, 50.0, 100.0];

  static const _routeColors = [
    AppTheme.limeGreen,
    AppTheme.forestGreen,
    AppTheme.terracotta,
  ];

  static const _categoryIcons = <String, IconData>{
    'Temples & Worship': Icons.temple_hindu_rounded,
    'Heritage & Landmarks': Icons.fort_rounded,
    'Museums': Icons.museum_rounded,
    'Parks & Gardens': Icons.park_rounded,
    'Nature & Scenic': Icons.landscape_rounded,
    'Attractions': Icons.attractions_rounded,
    'Points of Interest': Icons.explore_rounded,
    'Other Places': Icons.place_rounded,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _startDiscovery();
    });
  }

  @override
  void dispose() {
    // No `ref` here (it throws once the element is unmounted). The discovery
    // providers are autoDispose, so they reset — and any in-flight run is
    // cancelled — as soon as this screen stops listening.
    _mapController?.dispose();
    _sheetController.dispose();
    _showScrollToTop.dispose();
    super.dispose();
  }

  bool get _isSingleDestination =>
      widget.trip.startLat == widget.trip.endLat &&
      widget.trip.startLng == widget.trip.endLng;

  /// Haversine distance in km between two LatLng points.
  double _haversineKm(LatLng a, LatLng b) {
    const r = 6371.0;
    final dLat = (b.latitude - a.latitude) * math.pi / 180.0;
    final dLng = (b.longitude - a.longitude) * math.pi / 180.0;
    final lat1 = a.latitude * math.pi / 180.0;
    final lat2 = b.latitude * math.pi / 180.0;
    final sinDLat = math.sin(dLat / 2);
    final sinDLng = math.sin(dLng / 2);
    final x = sinDLat * sinDLat +
        sinDLng * sinDLng * math.cos(lat1) * math.cos(lat2);
    return r * 2 * math.atan2(math.sqrt(x), math.sqrt(1 - x));
  }

  /// Fits the camera only when what it should frame changed: a new result,
  /// another route, or a new active radius.
  void _maybeFitBounds(RouteDiscoveryResult result, int index) {
    if (_mapController == null) return;
    final key = (result, index, _activeRadiusKm);
    if (key == _lastFitKey) return;
    _lastFitKey = key;
    _fitBounds(result, index);
  }

  Future<void> _fitBounds(RouteDiscoveryResult result, int index) async {
    final controller = _mapController;
    if (controller == null || result.routes.isEmpty) return;

    CameraUpdate? update;
    if (_isSingleDestination) {
      final center = LatLng(widget.trip.startLat, widget.trip.startLng);
      final double span = _activeRadiusKm * 1.25; // 25 % margin beyond circle
      final double latDelta = span / 111.0;
      final double latRad = center.latitude * math.pi / 180.0;
      final double lngDelta = span / (111.0 * math.cos(latRad));

      update = CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(center.latitude - latDelta, center.longitude - lngDelta),
          northeast: LatLng(center.latitude + latDelta, center.longitude + lngDelta),
        ),
        40, // padding
      );
    } else {
      final idx = index.clamp(0, result.routes.length - 1);
      final route = result.routes[idx];
      if (route.polylinePoints.isEmpty) return;

      double? n, s, e, w;
      for (final p in route.polylinePoints) {
        if (n == null || p.latitude > n) n = p.latitude;
        if (s == null || p.latitude < s) s = p.latitude;
        if (e == null || p.longitude > e) e = p.longitude;
        if (w == null || p.longitude < w) w = p.longitude;
      }
      if (n == null || s == null || e == null || w == null) return;
      update = CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(s, w),
          northeast: LatLng(n, e),
        ),
        80,
      );
    }

    try {
      await controller.animateCamera(update);
    } catch (e) {
      // The map may have been torn down (e.g. Rediscover swapped in the
      // loading view) before this ran.
      debugPrint('[RouteDiscovery] fitBounds skipped: $e');
    }
  }

  void _startDiscovery() {
    // The loading view replaces the map, which disposes its controller.
    _mapController = null;
    _lastFitKey = null;
    setState(() => _activeRadiusKm = _pendingRadiusKm);
    ref.read(selectedPlacesProvider(widget.trip.id).notifier).setPlaces([]);
    ref.read(selectedRouteIndexProvider(widget.trip.id).notifier).state = 0;
    ref
        .read(routeDiscoveryProvider(widget.trip.id).notifier)
        .discover(
          origin: LatLng(widget.trip.startLat, widget.trip.startLng),
          destination: LatLng(widget.trip.endLat, widget.trip.endLng),
          waypoints: widget.stops
              .where((s) => s.isSelected)
              .map((s) => LatLng(s.lat, s.lng))
              .toList(),
          vibeTags: widget.trip.vibeTags,
          radiusMeters: _pendingRadiusKm * 1000,
        );
  }

  List<DiscoveredPlace> _existingStopsAsPlaces() {
    // Waypoints the user already added on the previous screen are pre-selected
    // — they explicitly chose those. Discovered suggestions start deselected.
    // They carry their real place id (so details, photos and plan apply
    // work) and the hours / photo already stored on the stop; stops without
    // one get a local key that is never sent to Places. A stop made from an
    // OSM place keeps its `osm:` id (so the same OSM place found again is
    // recognised as this stop) and its stored Commons photo, and is never
    // looked up on Google.
    final seenPlaceIds = <String>{};
    return widget.stops
        .where((s) => s.isSelected)
        // The same place added twice would share a selection key / Hero tag.
        .where((s) => !isGooglePlaceId(s.placeId) || seenPlaceIds.add(s.placeId!))
        .map(
          (s) {
            final isOsm =
                s.placeId?.startsWith(PlacesService.osmPlaceIdPrefix) ?? false;
            final commonsPhoto = isOsm
                ? s.photoUrls.where(CommonsUrls.isCommonsImage).firstOrNull
                : null;
            return DiscoveredPlace(
              placeId: isGooglePlaceId(s.placeId)
                  ? s.placeId!
                  : '$existingStopPlaceIdPrefix${s.id}',
              name: s.name,
              lat: s.lat,
              lng: s.lng,
              category: s.category,
              rating: s.averageRating,
              userRatingsTotal: s.reviewCount,
              photoReference: _photoReferenceOf(s),
              openingHoursText: _weekdayTextOf(s),
              onRouteIndices: [0, 1, 2],
              distanceFromRouteKm: 0,
              isSelected: true,
              source: isOsm
                  ? DiscoveredPlace.sourceOsm
                  : DiscoveredPlace.sourceGoogle,
              imageUrl: commonsPhoto,
            );
          },
        )
        .toList();
  }

  /// The photo_reference inside a stop's stored Place Photo URL, if any.
  /// Canonicalized first: older rows may spell it `photoreference`.
  static String? _photoReferenceOf(Stop s) {
    for (final url in s.photoUrls) {
      if (!PlacePhotoUrls.isPlacePhoto(url)) continue;
      final ref = Uri.tryParse(PlacePhotoUrls.canonicalize(url))
          ?.queryParameters['photo_reference'];
      if (ref != null && ref.isNotEmpty) return ref;
    }
    return null;
  }

  static List<String>? _weekdayTextOf(Stop s) {
    final text = s.openingHours?['weekday_text'];
    if (text is! List || text.isEmpty) return null;
    return text.map((e) => e.toString()).toList();
  }

  /// Selection list for a fresh result: the user's own stops first, then
  /// the discovered places (minus any that duplicate one of those stops:
  /// the same id, or the same place under another source's id, e.g. a
  /// Google stop that discovery found in the OSM table; see [PlaceDedupe]).
  /// Seeded even when discovery found nothing, so existing stops stay
  /// visible and selectable.
  List<DiscoveredPlace> _seedPlaces(RouteDiscoveryResult result) {
    final existing = _existingStopsAsPlaces();
    final existingIds = existing.map((p) => p.placeId).toSet();
    // A stop can be anything (a hotel next to a fort, "Palace View
    // Restaurant"): only an equal name makes a suggestion that stop.
    final existingKeys = [
      for (final p in existing) DedupeKey.of(p, exactNameOnly: true),
    ];
    bool isExistingStop(DiscoveredPlace p) {
      if (existingIds.contains(p.placeId)) return true;
      final key = DedupeKey.of(p);
      for (var i = 0; i < existing.length; i++) {
        if (p.isOsm) {
          // An OSM suggestion for a place the trip already has.
          if (PlaceDedupe.sameOsmAndGoogle(key, existingKeys[i])) return true;
        } else if (existing[i].isOsm) {
          // A Google suggestion for a stop made from an OSM place.
          if (PlaceDedupe.sameOsmAndGoogle(existingKeys[i], key)) return true;
        }
      }
      return false;
    }

    return [
      ...existing,
      ...result.places.where((p) => !isExistingStop(p)),
    ];
  }

  Set<Polyline> _buildPolylines(RouteDiscoveryResult result, int selectedIdx) {
    return result.routes.map((route) {
      final isSelected = route.index == selectedIdx;
      final baseColor = _routeColors[route.index % _routeColors.length];
      return Polyline(
        polylineId: PolylineId('route_${route.index}'),
        points: route.polylinePoints,
        color: isSelected ? baseColor : baseColor.withAlpha(110),
        width: isSelected ? 7 : 4,
        patterns: isSelected ? [] : [PatternItem.dash(10), PatternItem.gap(6)],
        zIndex: isSelected ? 2 : 1,
        // Tappable route: selecting a polyline mirrors tapping the
        // top-right route selector pill — both paths update the same
        // provider, so the UI stays in sync.
        consumeTapEvents: true,
        onTap: () {
          if (route.index != selectedIdx) {
            ref.read(selectedRouteIndexProvider(widget.trip.id).notifier).state = route.index;
          }
        },
      );
    }).toSet();
  }

  Set<Circle> _buildCircles(LatLng center) {
    if (!_isSingleDestination) return {};
    final cs = Theme.of(context).colorScheme;
    return {
      Circle(
        circleId: const CircleId('discovery_search_area'),
        center: center,
        radius: _pendingRadiusKm * 1000,
        fillColor: cs.primary.withValues(alpha: 0.06),
        strokeColor: cs.primary.withValues(alpha: 0.25),
        strokeWidth: 2,
      ),
    };
  }

  /// A single draggable marker on the east edge of the discovery circle.
  /// Dragging it outward / inward resizes _pendingRadiusKm in real time.
  Set<Marker> _radiusHandleMarkers(LatLng center) {
    if (!_isSingleDestination) return {};
    final latRad = center.latitude * math.pi / 180.0;
    final deltaLng = _pendingRadiusKm / (111.320 * math.cos(latRad));
    final handlePos = LatLng(center.latitude, center.longitude + deltaLng);
    return {
      Marker(
        markerId: const MarkerId('_radius_handle'),
        position: handlePos,
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
        draggable: true,
        anchor: const Offset(0.5, 0.5),
        infoWindow: InfoWindow(
          title: '${_pendingRadiusKm.round()} km radius',
          snippet: 'Drag to resize',
        ),
        onDrag: (pos) {
          final km = _haversineKm(center, pos).clamp(5.0, 120.0);
          setState(() => _pendingRadiusKm = km);
        },
        onDragEnd: (pos) {
          final km = _haversineKm(center, pos).clamp(5.0, 120.0);
          setState(() => _pendingRadiusKm = km);
        },
      ),
    };
  }

  Set<Marker> _buildMarkers(List<DiscoveredPlace> places, int selectedRouteIdx) {
    return places
        .where((p) => p.isSelected)
        .map(
          (p) {
            // Determine hue based on route indices
            double hue = BitmapDescriptor.hueGreen; // default
            if (p.onRouteIndices.isNotEmpty) {
               // Use the first route index consistently (keep it static)
               hue = _getHueForRoute(p.onRouteIndices.first);
            }

            return Marker(
              markerId: MarkerId(p.placeId),
              position: LatLng(p.lat, p.lng),
              icon: BitmapDescriptor.defaultMarkerWithHue(hue),
              infoWindow: InfoWindow(title: p.name),
            );
          },
        )
        .toSet();
  }

  double _getHueForRoute(int index) {
    // 80: Lime, 100: Yellow-Green, 120: Green, 140: Forest, 150: Emerald, 160: Dark Green
    const hues = [80.0, 120.0, 140.0, 160.0, 100.0, 150.0];
    return hues[index % hues.length];
  }

  /// [places] must already be filtered to the selected route.
  int _estimateDays(List<DiscoveredPlace> places, RouteOption route) {
    final selectedCount = places.where((p) => p.isSelected).length;
    const avgStopMinutes = 45;
    final totalMinutes =
        route.durationMinutes + (selectedCount * avgStopMinutes);
    final totalHours = totalMinutes / 60.0;
    return (totalHours / 10).ceil().clamp(1, 30);
  }

  /// "Temples & Worship" → "Temples", "Parks & Gardens" → "Parks".
  /// Keeps filter pills compact without hiding info — the trailing count
  /// still shows how many places match.
  String _shortCategoryLabel(String full) {
    if (full.contains('&')) return full.split('&').first.trim();
    return full;
  }

  void _showCapacityWarning({
    required int estDays,
    required int tripDays,
    required int selectedCount,
    required VoidCallback onProceed,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _CapacityWarningSheet(
        estDays: estDays,
        tripDays: tripDays,
        selectedCount: selectedCount,
        onProceed: onProceed,
        onDaysChange: _updateTripDays,
      ),
    // One write per sheet session (however it is closed), not one per tap.
    ).whenComplete(_commitTripDays);
  }

  void _navigateToGenerator(
    RouteDiscoveryResult result,
    List<DiscoveredPlace> selectedPlaces,
    int selectedRouteIdx,
  ) {
    if (mounted) {
      context.push('/trip/${widget.trip.id}/generate', extra: {
        'trip': _trip,
        'stops': widget.stops,
        'vehicle': widget.vehicle,
        'discoveryResult': result,
        'selectedPlaces': selectedPlaces,
        'selectedRouteIndex': selectedRouteIdx,
        'vibeTags': _trip.vibeTags,
      });
    }
  }

  /// Stepper callback: updates the local trip only. The value is persisted
  /// by [_commitTripDays] when the capacity sheet closes.
  void _updateTripDays(int newDays) {
    final clamped = newDays.clamp(1, 30);
    if (clamped == _trip.durationDays) return;
    setState(() => _trip = _trip.copyWith(durationDays: clamped));
  }

  /// Stores a changed trip length. Returns false if it could not be saved
  /// (the local value is then rolled back). A call made while a write is in
  /// flight waits for it and shares its result, unless the length changed
  /// again meanwhile, so two writes never race.
  Future<bool> _commitTripDays() async {
    final inflight = _tripDaysWrite;
    if (inflight != null) {
      final ok = await inflight.result;
      if (!ok || _trip.durationDays == inflight.days) return ok;
      // It has completed: don't wait on it again.
      if (identical(_tripDaysWrite, inflight)) _tripDaysWrite = null;
      return _commitTripDays();
    }
    final days = _trip.durationDays;
    if (days == null || days == _savedDurationDays) return true;
    if (!mounted) return false;
    final result = _writeTripDays(days);
    _tripDaysWrite = (days: days, result: result);
    try {
      return await result;
    } finally {
      if (identical(_tripDaysWrite?.result, result)) _tripDaysWrite = null;
    }
  }

  /// Writes ONLY `duration_days`. Saving the whole [_trip] snapshot (taken
  /// from the router extra) would revert ai_itinerary, status, budget and
  /// collaborator edits made since it was taken. [_savedDurationDays] moves
  /// only once the row was actually updated.
  Future<bool> _writeTripDays(int days) async {
    final saved = _savedDurationDays;
    final tripId = _trip.id;
    // Captured up front so the invalidations still run if the user has
    // navigated away by the time the write lands.
    final container = ProviderScope.containerOf(context, listen: false);
    var noRow = false;
    try {
      final rows = await container
          .read(supabaseClientProvider)
          .from('trips')
          .update({
            'duration_days': days,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', tripId)
          .select('id');
      // No row: RLS (a viewer collaborator) or a deleted trip.
      noRow = rows.isEmpty;
      if (!noRow) {
        _savedDurationDays = days;
        container.invalidate(tripDetailProvider(tripId));
        container.invalidate(recentTripsProvider);
        return true;
      }
      debugPrint('[RouteDiscovery] trip length not saved: no row updated');
    } catch (e) {
      debugPrint('[RouteDiscovery] saving trip length failed: $e');
    }
    if (!mounted) return false;
    // Roll back unless the user has changed it again meanwhile.
    if (saved != null && _trip.durationDays == days) {
      setState(() => _trip = _trip.copyWith(durationDays: saved));
    }
    context.showErrorToast(
      noRow
          ? 'You can\'t change the length of this trip.'
          : 'Couldn\'t save the new trip length. Try again.',
    );
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final discoveryState = ref.watch(routeDiscoveryProvider(widget.trip.id));
    final selectedRouteIdx = ref.watch(selectedRouteIndexProvider(widget.trip.id));
    final places = ref.watch(selectedPlacesProvider(widget.trip.id));

    // Reseed the selection whenever a NEW result lands (including an empty
    // one), so the list, markers and generator input always come from the
    // same run as the polylines. Stale runs never emit (see the notifier).
    ref.listen(routeDiscoveryProvider(widget.trip.id), (prev, next) {
      final result = next.valueOrNull;
      if (result == null || identical(result, prev?.valueOrNull)) return;
      ref
          .read(selectedPlacesProvider(widget.trip.id).notifier)
          .setPlaces(_seedPlaces(result));
      // The search was cut short (e.g. the daily place-search limit): say
      // why fewer places came back.
      final notice = result.notice;
      if (notice != null && mounted) context.showInfoToast(notice);
    });

    return Scaffold(
      body: discoveryState.when(
        loading: () => _LoadingView(
          tripId: widget.trip.id,
          trip: widget.trip,
          onCancel: () => context.pop(),
        ),
        error: (e, _) {
          // A used-up daily quota: retrying before it resets cannot work.
          final quotaExceeded =
              e is PlaceSearchUnavailableException && e.isQuotaExceeded;
          return _ErrorView(
            theme: theme,
            colorScheme: colorScheme,
            title: quotaExceeded
                ? 'Daily search limit reached'
                : 'Something went wrong',
            icon: quotaExceeded
                ? Icons.hourglass_bottom_rounded
                : Icons.cloud_off_rounded,
            error: e.toString(),
            onRetry: quotaExceeded ? null : _startDiscovery,
            onBack: () => context.pop(),
          );
        },
        data: (result) {
          if (result == null) {
            return const Center(child: CircularProgressIndicator());
          }

          // Directions found no route at all: nothing to show on the map or
          // fit to, so offer a retry instead of an empty sheet.
          if (result.routes.isEmpty) {
            return _ErrorView(
              theme: theme,
              colorScheme: colorScheme,
              error: 'We couldn\'t find a route between your start and end '
                  'points. Check your connection and try again.',
              onRetry: _startDiscovery,
              onBack: () => context.pop(),
            );
          }

          // Auto-zoom when the result, route or active radius changes —
          // not on every rebuild (search, toggles, radius drag).
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _maybeFitBounds(result, selectedRouteIdx);
          });

          // Seeded by the ref.listen above as soon as the result arrives.
          final displayPlaces = places;
          final nothingDiscovered = result.places.isEmpty;

          final filteredPlaces = displayPlaces.where((p) {
            if (_showLocalSpots && !p.isLocal) return false;
            if (!_showLocalSpots && p.isLocal) return false;
            if (_searchQuery.isNotEmpty &&
                !p.name.toLowerCase().contains(_searchQuery.toLowerCase())) {
              return false;
            }
            if (_activeCategory != null &&
                p.displayCategory != _activeCategory) {
              return false;
            }
            return p.onRouteIndices.contains(selectedRouteIdx);
          }).toList();

          // Build category counts for chips
          final allOnRoute = displayPlaces.where((p) {
            if (_showLocalSpots && !p.isLocal) return false;
            if (!_showLocalSpots && p.isLocal) return false;
            return p.onRouteIndices.contains(selectedRouteIdx);
          }).toList();

          final categoryCounts = <String, int>{};
          for (final p in allOnRoute) {
            final cat = p.displayCategory;
            categoryCounts[cat] = (categoryCounts[cat] ?? 0) + 1;
          }
          final sortedCategoryNames = categoryCounts.keys.toList()
            ..sort((a, b) => (categoryCounts[b] ?? 0).compareTo(categoryCounts[a] ?? 0));

          final unifiedOnRoute = displayPlaces.where((p) => p.onRouteIndices.contains(selectedRouteIdx)).toList();
          final selectedCount = unifiedOnRoute.where((p) => p.isSelected).length;
          final totalCount = unifiedOnRoute.length;

          // Sort filtered places by popularity
          filteredPlaces.sort(
            (a, b) => b.popularityScore.compareTo(a.popularityScore),
          );

          final selectedRoute = result.routes.isNotEmpty
              ? result.routes[selectedRouteIdx.clamp(
                  0,
                  result.routes.length - 1,
                )]
              : null;
          // Count only selections on the selected route — the same set the
          // header count and the generator use.
          final estDays = selectedRoute != null
              ? _estimateDays(unifiedOnRoute, selectedRoute)
              : 1;
          final exceedsTrip =
              _trip.durationDays != null &&
              estDays > (_trip.durationDays ?? 0);

          final center = LatLng(
            (widget.trip.startLat + widget.trip.endLat) / 2,
            (widget.trip.startLng + widget.trip.endLng) / 2,
          );

          return Stack(
            children: [
              // Map
              RepaintBoundary(
                child: GoogleMap(
                  initialCameraPosition: CameraPosition(
                    target: center,
                    zoom: _isSingleDestination ? 10.0 : 7.0,
                  ),
                  onMapCreated: (ctl) {
                    _mapController = ctl;
                    _lastFitKey = null;
                    _maybeFitBounds(result, selectedRouteIdx);
                  },
                  style: MapStyles.retroPaper,
                  polylines: _buildPolylines(result, selectedRouteIdx),
                  circles: _buildCircles(center),
                  markers: {
                    ..._buildMarkers(displayPlaces, selectedRouteIdx),
                    ..._radiusHandleMarkers(center),
                  },
                  myLocationEnabled: true,
                  myLocationButtonEnabled: false,
                  zoomControlsEnabled: false,
                  mapToolbarEnabled: false,
                  padding: const EdgeInsets.only(bottom: 340),
                ),
              ),

              // Back button
              Positioned(
                top: MediaQuery.of(context).padding.top + 8,
                left: 12,
                child: _GlassCircleButton(
                  icon: Icons.arrow_back_rounded,
                  onTap: () => context.pop(),
                ),
              ),

              // Route selector pills (top-right) — road trips only
              if (result.routes.length > 1)
                Positioned(
                  top: MediaQuery.of(context).padding.top + 8,
                  right: 12,
                  child: _RouteSelector(
                    routes: result.routes,
                    selectedIndex: selectedRouteIdx,
                    onSelected: (i) =>
                        ref.read(selectedRouteIndexProvider(widget.trip.id).notifier).state = i,
                  ),
                ),

              // Radius chips — city stay (single-destination) only
              if (_isSingleDestination)
                Positioned(
                  top: MediaQuery.of(context).padding.top + 8,
                  right: 12,
                  child: _RadiusChips(
                    selected: _pendingRadiusKm,
                    onSelect: (km) => setState(() => _pendingRadiusKm = km),
                    presets: _radiusPresets,
                  ),
                ),

              // Rediscover pill — appears when pending radius drifted from active
              if (_isSingleDestination &&
                  (_pendingRadiusKm - _activeRadiusKm).abs() > 1)
                Positioned(
                  top: MediaQuery.of(context).padding.top + 52,
                  right: 12,
                  child: _RediscoverPill(onTap: _startDiscovery),
                ),

              // Bottom sheet
              DraggableScrollableSheet(
                controller: _sheetController,
                initialChildSize: 0.45,
                minChildSize: 0.15,
                maxChildSize: 0.88,
                snap: true,
                snapSizes: const [0.15, 0.45, 0.88],
                builder: (context, scrollController) {
                  return Stack(
                    children: [
                      NotificationListener<ScrollUpdateNotification>(
                        onNotification: (_) {
                          final show = scrollController.hasClients &&
                              scrollController.offset > 400;
                          if (_showScrollToTop.value != show) {
                            _showScrollToTop.value = show;
                          }
                          return false;
                        },
                        child: Container(
                    decoration: BoxDecoration(
                      color: colorScheme.surface,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(24),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: colorScheme.shadow.withAlpha(isDark ? 60 : 25),
                          blurRadius: 16,
                          offset: const Offset(0, -6),
                        ),
                      ],
                    ),
                    child: CustomScrollView(
                      controller: scrollController,
                      slivers: [
                        // Drag handle
                        SliverToBoxAdapter(
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.only(
                                top: 10,
                                bottom: 4,
                              ),
                              child: Container(
                                width: 36,
                                height: 4,
                                decoration: BoxDecoration(
                                  color: colorScheme.outlineVariant,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                          ),
                        ),

                        // Header: title + stats ribbon
                        SliverToBoxAdapter(
                          child: _SheetHeader(
                            selectedCount: selectedCount,
                            totalCount: totalCount,
                            estDays: estDays,
                            exceedsTrip: exceedsTrip,
                            tripDays: _trip.durationDays,
                            route: selectedRoute,
                          ),
                        ),

                        // Search + Tourist/Local toggle
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Container(
                                    decoration: BoxDecoration(
                                      boxShadow: [
                                        BoxShadow(
                                          color: colorScheme.shadow.withAlpha(isDark ? 30 : 10),
                                          blurRadius: 20,
                                          offset: const Offset(0, 4),
                                        ),
                                      ],
                                    ),
                                    child: TextField(
                                      onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
                                      onChanged: (v) => setState(() => _searchQuery = v),
                                      decoration: InputDecoration(
                                        hintText: 'Search places...',
                                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                                        filled: true,
                                        fillColor: colorScheme.surfaceContainerLow,
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(16),
                                          borderSide: BorderSide.none,
                                        ),
                                        enabledBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(16),
                                          borderSide: BorderSide(
                                            color: colorScheme.outlineVariant.withAlpha(isDark ? 80 : 100),
                                          ),
                                        ),
                                        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                _SpotToggle(
                                  isLocal: _showLocalSpots,
                                  onChanged: (v) => setState(() => _showLocalSpots = v),
                                ),
                              ],
                            ),
                          ),
                        ),

                        // Category filter chips — Google Maps-style `AppPill`.
                        // Selected = checkmark appears inside the pill; no
                        // separate +/- button. Tap on the active pill again
                        // to clear the filter.
                        SliverToBoxAdapter(
                          child: SizedBox(
                            height: 44,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.lg,
                                vertical: AppSpacing.xs,
                              ),
                              itemCount: sortedCategoryNames.length + 1,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: AppSpacing.sm),
                              itemBuilder: (context, i) {
                                if (i == 0) {
                                  final isAllActive = _activeCategory == null;
                                  return AppPill(
                                    label: 'All',
                                    icon: Icons.apps_rounded,
                                    selected: isAllActive,
                                    trailingCount: allOnRoute.length,
                                    dense: true,
                                    onTap: () =>
                                        setState(() => _activeCategory = null),
                                  );
                                }
                                final cat = sortedCategoryNames[i - 1];
                                final isActive = _activeCategory == cat;
                                return AppPill(
                                  label: _shortCategoryLabel(cat),
                                  icon: _categoryIcons[cat] ?? Icons.place_rounded,
                                  selected: isActive,
                                  trailingCount: categoryCounts[cat] ?? 0,
                                  dense: true,
                                  onTap: () => setState(
                                    () => _activeCategory = isActive ? null : cat,
                                  ),
                                );
                              },
                            ),
                          ),
                        ),

                        // Bulk select / deselect for the visible list (All or a category).
                        if (filteredPlaces.isNotEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: TextButton(
                                  onPressed: () {
                                    final ids = filteredPlaces
                                        .map((p) => p.placeId)
                                        .toSet();
                                    final allSelected = filteredPlaces
                                        .every((p) => p.isSelected);
                                    ref
                                        .read(selectedPlacesProvider(widget.trip.id).notifier)
                                        .setSelectionWhere(
                                          (p) => ids.contains(p.placeId),
                                          !allSelected,
                                        );
                                  },
                                  child: Text(
                                    filteredPlaces.every((p) => p.isSelected)
                                        ? 'Deselect all'
                                        : 'Select all',
                                  ),
                                ),
                              ),
                            ),
                          ),

                        // Places list
                        if (filteredPlaces.isEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 48,
                                horizontal: 32,
                              ),
                              child: Column(
                                children: [
                                  Icon(
                                    _showLocalSpots
                                        ? Icons.explore_off_rounded
                                        : Icons.search_off_rounded,
                                    size: 48,
                                    color: colorScheme.onSurfaceVariant
                                        .withAlpha(80),
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    _showLocalSpots
                                        ? 'No hidden gems found'
                                        : 'No places found',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    nothingDiscovered
                                        ? 'We couldn\'t find suggestions this time'
                                        : 'Try a different route or filter',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onSurfaceVariant
                                          .withAlpha(120),
                                    ),
                                  ),
                                  // Discovery came back empty (e.g. every
                                  // search failed): give road trips a way to
                                  // retry instead of a dead end.
                                  if (nothingDiscovered) ...[
                                    const SizedBox(height: 12),
                                    TextButton.icon(
                                      onPressed: _startDiscovery,
                                      icon: const Icon(Icons.refresh_rounded, size: 18),
                                      label: const Text('Search again'),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 4,
                            ),
                            sliver: SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final place = filteredPlaces[index];
                                  return TweenAnimationBuilder<double>(
                                    key: ValueKey('${place.placeId}_${_activeCategory}_$_showLocalSpots'),
                                    tween: Tween(begin: 0, end: 1),
                                    duration: const Duration(milliseconds: 400),
                                    curve: Curves.easeOutCubic,
                                    builder: (context, value, child) {
                                      return Opacity(
                                        opacity: value,
                                        child: Transform.translate(
                                          offset: Offset(0, 20 * (1 - value)),
                                          child: child,
                                        ),
                                      );
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.only(bottom: 8),
                                      child: _PlaceCard(
                                        place: place,
                                        routeSummary: selectedRoute?.summary,
                                        onToggle: () => ref
                                            .read(selectedPlacesProvider(widget.trip.id).notifier)
                                            .togglePlace(place.placeId),
                                        onTap: () {
                                          showModalBottomSheet(
                                            context: context,
                                            isScrollControlled: true,
                                            backgroundColor: Colors.transparent,
                                            builder: (_) =>
                                                PlaceDetailSheet(place: place),
                                          );
                                        },
                                      ),
                                    ),
                                  );
                                },
                                childCount: filteredPlaces.length,
                                addAutomaticKeepAlives: false,
                              ),
                            ),
                          ),

                        // OSM-derived places need the ODbL credit.
                        if (filteredPlaces.any((p) => p.isOsm))
                          const SliverToBoxAdapter(child: OsmAttribution()),

                        const SliverToBoxAdapter(child: SizedBox(height: 100)),
                      ],
                    ),
                        ),
                      ),
                      // Scroll-to-top — appears once the list is scrolled deep,
                      // sits above the bottom plan bar.
                      Positioned(
                        right: 16,
                        bottom: 92,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: _showScrollToTop,
                          builder: (context, show, _) => IgnorePointer(
                            ignoring: !show,
                            child: AnimatedScale(
                              scale: show ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 180),
                              curve: Curves.easeOutBack,
                              child: FloatingActionButton.small(
                                heroTag: 'discover_scroll_top',
                                onPressed: () => scrollController.animateTo(
                                  0,
                                  duration: const Duration(milliseconds: 400),
                                  curve: Curves.easeOutCubic,
                                ),
                                child: const Icon(Icons.arrow_upward_rounded),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),

              // Bottom CTA
              Positioned(
                left: 16,
                right: 16,
                bottom: MediaQuery.of(context).padding.bottom + 12,
                child: _PlanBar(
                  selectedCount: selectedCount,
                  routeLabel: selectedRoute != null
                      ? '${selectedRoute.distance} · ~$estDays day${estDays > 1 ? 's' : ''}'
                      : null,
                  exceedsTrip: exceedsTrip,
                  tripDays: _trip.durationDays,
                  onExpand: () => _sheetController.animateTo(
                    0.45,
                    duration: const Duration(milliseconds: 350),
                    curve: Curves.easeOutCubic,
                  ),
                  onGenerate: selectedCount > 0
                      ? () {
                          final selected = ref
                              .read(selectedPlacesProvider(widget.trip.id))
                              .where(
                                (p) =>
                                    p.isSelected &&
                                    p.onRouteIndices.contains(selectedRouteIdx),
                              )
                              .toList();
                          if (exceedsTrip) {
                            _showCapacityWarning(
                              estDays: estDays,
                              tripDays: _trip.durationDays!,
                              selectedCount: selected.length,
                              onProceed: () async {
                                Navigator.of(context).pop();
                                // Store a changed trip length first, so the
                                // plan is never generated for a length that
                                // was not saved.
                                if (!await _commitTripDays()) return;
                                _navigateToGenerator(result, selected, selectedRouteIdx);
                              },
                            );
                          } else {
                            _navigateToGenerator(result, selected, selectedRouteIdx);
                          }
                        }
                      : null,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Loading view — modern streaming discovery feed
// ---------------------------------------------------------------------------
//
// Replaces the old "spinner + rotating message" loader. Subscribes to
// [discoveryProgressProvider] so each place the service emits appears
// instantly as a card with a thumbnail, and a category-count grid below
// gives a real-time read on what's been found. The hero header pulses
// while work is in flight and the progress bar reflects probes completed.
class _LoadingView extends ConsumerStatefulWidget {
  const _LoadingView({
    required this.tripId,
    required this.trip,
    required this.onCancel,
  });

  final String tripId;
  final Trip trip;
  final VoidCallback onCancel;

  @override
  ConsumerState<_LoadingView> createState() => _LoadingViewState();
}

class _LoadingViewState extends ConsumerState<_LoadingView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController;
  bool _showCancelOptions = false;

  static const _rotatingHints = <String>[
    'Tracing your route across the map',
    'Sweeping for hidden gems nearby',
    'Pulling photos & ratings',
    'Mixing scenic, foodie, and offbeat picks',
    'Polishing the final lineup',
  ];

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);
    Future.delayed(const Duration(seconds: 5), () {
      if (mounted) setState(() => _showCancelOptions = true);
    });
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final progress = ref.watch(discoveryProgressProvider(widget.tripId));
    final fraction = progress.probesTotal == 0
        ? 0.0
        : (progress.probesDone / progress.probesTotal).clamp(0.0, 1.0);

    // Hint cycles every 3s once we have anything; tied to the place count
    // so it advances naturally with progress without needing a timer.
    final hintIndex = progress.places.isEmpty
        ? 0
        : (progress.places.length ~/ 4) % _rotatingHints.length;

    return Scaffold(
      backgroundColor: cs.surface,
      body: Stack(
        children: [
          Positioned.fill(
            child: _DiscoveryBackdrop(places: progress.places),
          ),
          SafeArea(
            child: CustomScrollView(
              physics: const BouncingScrollPhysics(),
              slivers: [
                SliverToBoxAdapter(
                  child: _DiscoveryHeader(
                    trip: widget.trip,
                    progress: fraction,
                    hint: _rotatingHints[hintIndex],
                    pulse: _pulseController,
                    onCancel: _showCancelOptions ? widget.onCancel : null,
                  ),
                ),
            if (progress.places.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                  child: _DiscoveryHighlights(
                    places: progress.places,
                    progress: fraction,
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
                  child: Row(
                    children: [
                      Icon(Icons.auto_awesome_rounded,
                          size: 16, color: cs.primary),
                      const SizedBox(width: 6),
                      Text(
                        'Trending mix',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: _CategoryGrid(places: progress.places),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
                  child: Row(
                    children: [
                      Icon(Icons.star_rounded,
                          size: 16, color: cs.primary),
                      const SizedBox(width: 6),
                      Text(
                        'Top finds',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const Spacer(),
                      // Total count is dev-only; users don't need a raw tally.
                      if (kDebugMode)
                        Text(
                          '${progress.places.length} total',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: _LatestFindsRail(places: progress.places),
              ),
              // OSM-derived places need the ODbL credit.
              if (progress.places.any((p) => p.isOsm))
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: OsmAttribution(),
                  ),
                ),
            ] else
              SliverToBoxAdapter(
                child: _WarmupState(pulse: _pulseController),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 32)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A slow, semi-transparent cross-fading carousel of the photos we're
/// discovering — gives the loading screen a living backdrop without competing
/// with the foreground. Photos dwell for several seconds and fade gently
/// rather than snapping between frames.
class _DiscoveryBackdrop extends ConsumerStatefulWidget {
  const _DiscoveryBackdrop({required this.places});
  final List<DiscoveredPlace> places;

  @override
  ConsumerState<_DiscoveryBackdrop> createState() => _DiscoveryBackdropState();
}

class _DiscoveryBackdropState extends ConsumerState<_DiscoveryBackdrop> {
  static const _dwell = Duration(seconds: 5);
  static const _fade = Duration(milliseconds: 1400);

  Timer? _timer;
  final List<String> _photoUrls = [];
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _syncPhotos();
    _timer = Timer.periodic(_dwell, (_) {
      if (!mounted || _photoUrls.length < 2) return;
      setState(() => _index = (_index + 1) % _photoUrls.length);
    });
  }

  @override
  void didUpdateWidget(covariant _DiscoveryBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.places.length != widget.places.length) _syncPhotos();
  }

  // Prefer the best-rated places — their photos tend to be the most appealing
  // (OSM places by their notability equivalent). Append (don't rebuild) so
  // the currently shown image never jumps.
  void _syncPhotos() {
    final ranked = widget.places.where((p) => p.photoUrl != null).toList()
      ..sort((a, b) => b.rankingRating.compareTo(a.rankingRating));
    // The same canonical URL the rail and the result cards use, so it costs
    // no extra (billed) Place Photo request (an OSM photo costs nothing).
    // Decoded small: it's a 16 %-opacity backdrop.
    final urls = ranked.take(12).map((p) => p.photoUrl!).toList();
    for (final url in urls) {
      if (!_photoUrls.contains(url)) _photoUrls.add(url);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hasPhoto = _photoUrls.isNotEmpty;
    final url = hasPhoto ? _photoUrls[_index % _photoUrls.length] : null;

    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: cs.surface),
          AnimatedSwitcher(
            duration: _fade,
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            child: url == null
                ? const SizedBox.shrink(key: ValueKey('empty'))
                : Opacity(
                    key: ValueKey(url),
                    opacity: 0.16,
                    child: CachedNetworkImage(
                      imageUrl: url,
                      fit: BoxFit.cover,
                      memCacheWidth: PlacePhotoUrls.small,
                      fadeInDuration: _fade,
                      errorWidget: (_, _, _) => const SizedBox.shrink(),
                    ),
                  ),
          ),
          // Scrim so foreground content stays readable over any photo.
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  cs.surface.withValues(alpha: 0.86),
                  cs.surface.withValues(alpha: 0.62),
                  cs.surface.withValues(alpha: 0.86),
                ],
                stops: const [0.0, 0.45, 1.0],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DiscoveryHeader extends StatelessWidget {
  const _DiscoveryHeader({
    required this.trip,
    required this.progress,
    required this.hint,
    required this.pulse,
    required this.onCancel,
  });

  final Trip trip;
  final double progress;
  final String hint;
  final Animation<double> pulse;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? [
                  cs.primary.withValues(alpha: 0.22),
                  cs.tertiary.withValues(alpha: 0.10),
                ]
              : [
                  cs.primary.withValues(alpha: 0.16),
                  cs.tertiary.withValues(alpha: 0.08),
                ],
        ),
        boxShadow: [
          BoxShadow(
            color: cs.primary.withValues(alpha: 0.10),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Stack(
        children: [
          // Soft animated highlight that drifts across the card
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(28),
              child: AnimatedBuilder(
                animation: pulse,
                builder: (context, _) {
                  return Align(
                    alignment: Alignment(-1 + pulse.value * 2, -1),
                    child: Container(
                      width: 220,
                      height: 220,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: [
                            cs.primary.withValues(alpha: 0.18),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _PulseDot(animation: pulse, color: cs.primary),
                    const SizedBox(width: 10),
                    Text(
                      'Discovering',
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                        color: cs.primary,
                      ),
                    ),
                    const Spacer(),
                    if (onCancel != null)
                      IconButton(
                        onPressed: onCancel,
                        icon: const Icon(Icons.close_rounded),
                        iconSize: 20,
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(
                          backgroundColor:
                              cs.surface.withValues(alpha: 0.6),
                          foregroundColor: cs.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${trip.startLocationName}  →  ${trip.endLocationName}',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    _AnimatedCounter(
                      value: (progress * 100).floor(),
                      style: theme.textTheme.displaySmall?.copyWith(
                        fontWeight: FontWeight.w900,
                        height: 1,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '% Coverage',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: progress),
                  duration: const Duration(milliseconds: 500),
                  curve: Curves.easeOutCubic,
                  builder: (context, v, _) => _ShimmerProgressBar(
                    value: v,
                    pulse: pulse,
                    primaryColor: cs.primary,
                    secondaryColor: cs.tertiary,
                    backgroundColor: cs.onSurface.withValues(alpha: 0.08),
                  ),
                ),
                const SizedBox(height: 10),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 400),
                  switchInCurve: Curves.easeOut,
                  child: Text(
                    hint,
                    key: ValueKey(hint),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PulseDot extends StatelessWidget {
  const _PulseDot({required this.animation, required this.color});
  final Animation<double> animation;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        return SizedBox(
          width: 14,
          height: 14,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: 14 * (0.6 + animation.value * 0.6),
                height: 14 * (0.6 + animation.value * 0.6),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.25 * (1 - animation.value)),
                  shape: BoxShape.circle,
                ),
              ),
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _AnimatedCounter extends StatelessWidget {
  const _AnimatedCounter({required this.value, required this.style});
  final int value;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: value.toDouble()),
      duration: const Duration(milliseconds: 600),
      curve: Curves.easeOutCubic,
      builder: (context, v, _) => Text(v.toInt().toString(), style: style),
    );
  }
}

class _ShimmerProgressBar extends StatelessWidget {
  const _ShimmerProgressBar({
    required this.value,
    required this.pulse,
    required this.primaryColor,
    required this.secondaryColor,
    required this.backgroundColor,
  });

  final double value;
  final Animation<double> pulse;
  final Color primaryColor;
  final Color secondaryColor;
  final Color backgroundColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 8,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          FractionallySizedBox(
            widthFactor: value == 0 ? null : value,
            child: AnimatedBuilder(
              animation: pulse,
              builder: (context, _) {
                return Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    gradient: LinearGradient(
                      begin: Alignment(-1.0 + pulse.value * 2, 0),
                      end: Alignment(0.0 + pulse.value * 2, 0),
                      colors: [
                        primaryColor,
                        secondaryColor.withValues(alpha: 0.8),
                        primaryColor,
                      ],
                      stops: const [0.0, 0.5, 1.0],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _DiscoveryHighlights extends StatelessWidget {
  const _DiscoveryHighlights({
    required this.places,
    required this.progress,
  });

  final List<DiscoveredPlace> places;
  final double progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final counts = <String, int>{};
    var ratedCount = 0;
    var ratingSum = 0.0;

    for (final p in places) {
      counts.update(p.displayCategory, (v) => v + 1, ifAbsent: () => 1);
      if (p.rating != null) {
        ratedCount += 1;
        ratingSum += p.rating!;
      }
    }

    final avgRating = ratedCount == 0 ? null : (ratingSum / ratedCount);

    // Find the place with the highest rating for the "Best rated" tile
    final topRated = places
        .where((p) => p.rating != null)
        .fold<DiscoveredPlace?>(null, (best, p) {
      if (best == null || p.rating! > best.rating!) return p;
      return best;
    });

    // Most common category — a qualitative read of the mix, no raw counts.
    String? topCategory;
    var topCategoryCount = 0;
    counts.forEach((cat, count) {
      if (count > topCategoryCount) {
        topCategoryCount = count;
        topCategory = cat;
      }
    });

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          Expanded(
            child: _HighlightTile(
              icon: Icons.local_fire_department_rounded,
              label: 'Most found',
              value: topCategory == null ? '—' : _shortCategory(topCategory!),
              tint: cs.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _HighlightTile(
              icon: Icons.star_rounded,
              label: 'Avg rating',
              value: avgRating == null ? '—' : avgRating.toStringAsFixed(1),
              tint: cs.tertiary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _HighlightTile(
              icon: Icons.emoji_events_rounded,
              label: 'Best rated',
              value: topRated != null
                  ? topRated.name.split(' ').take(2).join(' ')
                  : '—',
              tint: cs.secondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _HighlightTile extends StatelessWidget {
  const _HighlightTile({
    required this.icon,
    required this.label,
    required this.value,
    required this.tint,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: isDark ? 0.12 : 0.07),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: tint.withValues(alpha: 0.08),
            blurRadius: 12,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 14, color: tint),
          ),
          const SizedBox(height: 10),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _LatestFindsRail extends ConsumerStatefulWidget {
  const _LatestFindsRail({required this.places});
  final List<DiscoveredPlace> places;

  @override
  ConsumerState<_LatestFindsRail> createState() => _LatestFindsRailState();
}

class _LatestFindsRailState extends ConsumerState<_LatestFindsRail> {
  // Keep a generous pool of the best finds, then show them in a shuffled
  // order so the rail isn't the same lineup every run.
  static const _poolCap = 18;
  final _rng = math.Random();
  final List<DiscoveredPlace> _display = [];

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _LatestFindsRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.places.length != widget.places.length) _sync();
  }

  void _sync() {
    // Rank by quality (rating, then review volume; OSM places by their
    // notability equivalents) and cap to the best pool.
    final ranked = [...widget.places]..sort((a, b) {
        final byRating = b.rankingRating.compareTo(a.rankingRating);
        if (byRating != 0) return byRating;
        return b.rankingReviewCount.compareTo(a.rankingReviewCount);
      });
    final pool = ranked.take(_poolCap).toList();
    final poolIds = pool.map((p) => p.placeId).toSet();

    // Drop anything that fell out of the top pool as better finds arrived.
    _display.removeWhere((p) => !poolIds.contains(p.placeId));

    final shownIds = _display.map((p) => p.placeId).toSet();
    final fresh = pool.where((p) => !shownIds.contains(p.placeId)).toList();

    if (_display.isEmpty) {
      // First fill: shuffle so each session's lineup differs.
      fresh.shuffle(_rng);
      _display.addAll(fresh);
    } else {
      // Splice new finds in at random spots — lively, without reshuffling
      // (and re-animating) the cards already on screen.
      for (final p in fresh) {
        _display.insert(_rng.nextInt(_display.length + 1), p);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 210,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        scrollDirection: Axis.horizontal,
        itemCount: _display.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, i) {
          return _StreamingPlaceCard(
            key: ValueKey(_display[i].placeId),
            place: _display[i],
          );
        },
      ),
    );
  }
}

class _StreamingPlaceCard extends StatefulWidget {
  const _StreamingPlaceCard({
    super.key,
    required this.place,
  });

  final DiscoveredPlace place;

  @override
  State<_StreamingPlaceCard> createState() => _StreamingPlaceCardState();
}

class _StreamingPlaceCardState extends State<_StreamingPlaceCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entry;

  @override
  void initState() {
    super.initState();
    _entry = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    )..forward();
  }

  @override
  void dispose() {
    _entry.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final p = widget.place;
    // Same canonical URL as the result cards → one download per photo
    // (an OSM place's Commons photo is free); decoded at the card's size
    // below. Too small for a readable credit: the result card and the
    // detail sheet carry it.
    final photoUrl = p.photoUrl;
    final categoryIcon = _iconForCategory(p.category);

    return FadeTransition(
      opacity: CurvedAnimation(parent: _entry, curve: Curves.easeOut),
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0.15, 0),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: _entry, curve: Curves.easeOutCubic)),
        child: Container(
          width: 152,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            color: cs.surfaceContainerLow,
            border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.5)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.06),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 96,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (photoUrl != null)
                      CachedNetworkImage(
                        imageUrl: photoUrl,
                        fit: BoxFit.cover,
                        memCacheWidth:
                            (152 * MediaQuery.devicePixelRatioOf(context))
                                .round(),
                        placeholder: (_, _) => _PhotoFallback(
                          icon: categoryIcon,
                          color: cs.primary,
                        ),
                        errorWidget: (_, _, _) => _PhotoFallback(
                          icon: categoryIcon,
                          color: cs.primary,
                        ),
                      )
                    else
                      _PhotoFallback(icon: categoryIcon, color: cs.primary),
                    Positioned(
                      left: 8,
                      top: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(categoryIcon, color: Colors.white, size: 11),
                            const SizedBox(width: 4),
                            Text(
                              _shortCategory(p.displayCategory),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (p.rating != null)
                      Row(
                        children: [
                          Icon(Icons.star_rounded,
                              size: 13, color: Colors.amber.shade700),
                          const SizedBox(width: 3),
                          Text(
                            p.rating!.toStringAsFixed(1),
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (p.userRatingsTotal != null) ...[
                            const SizedBox(width: 4),
                            Text(
                              '(${_compact(p.userRatingsTotal!)})',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      )
                    else
                      Text(
                        // An unrated OSM place that Wikipedia covers widely.
                        p.isMustVisit ? 'Must visit' : 'New find',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: cs.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PhotoFallback extends StatelessWidget {
  const _PhotoFallback({required this.icon, required this.color});
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            color.withValues(alpha: 0.18),
            color.withValues(alpha: 0.06),
          ],
        ),
      ),
      child: CustomPaint(
        painter: _TopographicPatternPainter(
          color: color.withValues(alpha: 0.08),
        ),
        child: Center(
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 22, color: color.withValues(alpha: 0.6)),
          ),
        ),
      ),
    );
  }
}

/// Paints subtle topographic-style concentric curves for photo fallback cards.
class _TopographicPatternPainter extends CustomPainter {
  _TopographicPatternPainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    // Draw concentric ellipses from center-bottom-right
    final cx = size.width * 0.72;
    final cy = size.height * 0.85;
    for (var i = 1; i <= 6; i++) {
      final rx = i * size.width * 0.14;
      final ry = i * size.height * 0.18;
      canvas.drawOval(
        Rect.fromCenter(center: Offset(cx, cy), width: rx * 2, height: ry * 2),
        paint,
      );
    }

    // A few from top-left for depth
    final cx2 = size.width * 0.15;
    final cy2 = size.height * 0.10;
    for (var i = 1; i <= 3; i++) {
      final rx = i * size.width * 0.12;
      final ry = i * size.height * 0.16;
      canvas.drawOval(
        Rect.fromCenter(center: Offset(cx2, cy2), width: rx * 2, height: ry * 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_TopographicPatternPainter old) => old.color != color;
}

class _CategoryGrid extends StatelessWidget {
  const _CategoryGrid({required this.places});
  final List<DiscoveredPlace> places;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final counts = <String, int>{};
    for (final p in places) {
      counts.update(p.displayCategory, (v) => v + 1, ifAbsent: () => 1);
    }
    final entries = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return SizedBox(
      height: 38,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        itemCount: entries.length,
        separatorBuilder: (context, index) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final e = entries[i];
          final isTop = i < 3;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: cs.primary.withValues(alpha: isTop ? (isDark ? 0.18 : 0.10) : (isDark ? 0.10 : 0.06)),
              borderRadius: BorderRadius.circular(20),
              boxShadow: isTop
                  ? [
                      BoxShadow(
                        color: cs.primary.withValues(alpha: 0.08),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(_iconForDisplayCategory(e.key),
                    size: 13, color: cs.primary),
                const SizedBox(width: 6),
                Text(
                  _shortCategory(e.key),
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                // Per-category tally is dev-only.
                if (kDebugMode) ...[
                  const SizedBox(width: 5),
                  Text(
                    '${e.value}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _WarmupState extends StatelessWidget {
  const _WarmupState({required this.pulse});
  final Animation<double> pulse;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 40, 20, 8),
      child: Column(
        children: [
          AnimatedBuilder(
            animation: pulse,
            builder: (context, _) => Transform.scale(
              scale: 1.0 + pulse.value * 0.06,
              child: Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: cs.primary.withValues(alpha: 0.10),
                ),
                child: Icon(Icons.travel_explore_rounded,
                    color: cs.primary, size: 30),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Warming up the route…',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Pulling photos & ratings — first picks land in a moment.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

String _shortCategory(String displayCategory) {
  if (displayCategory.contains('&')) {
    return displayCategory.split('&').first.trim();
  }
  return displayCategory;
}

String _compact(int n) {
  if (n >= 1000) return '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k';
  return '$n';
}

IconData _iconForCategory(String? category) {
  switch (category) {
    case 'temple':
      return Icons.temple_hindu_rounded;
    case 'landmark':
      return Icons.fort_rounded;
    case 'museum':
      return Icons.museum_rounded;
    case 'park':
      return Icons.park_rounded;
    case 'nature':
      return Icons.landscape_rounded;
    case 'attraction':
      return Icons.attractions_rounded;
    case 'poi':
      return Icons.explore_rounded;
    default:
      return Icons.place_rounded;
  }
}

IconData _iconForDisplayCategory(String displayCategory) {
  switch (displayCategory) {
    case 'Temples & Worship':
      return Icons.temple_hindu_rounded;
    case 'Heritage & Landmarks':
      return Icons.fort_rounded;
    case 'Museums':
      return Icons.museum_rounded;
    case 'Parks & Gardens':
      return Icons.park_rounded;
    case 'Nature & Scenic':
      return Icons.landscape_rounded;
    case 'Attractions':
      return Icons.attractions_rounded;
    case 'Points of Interest':
      return Icons.explore_rounded;
    default:
      return Icons.place_rounded;
  }
}

// ---------------------------------------------------------------------------
// Error view
// ---------------------------------------------------------------------------
class _ErrorView extends StatelessWidget {
  const _ErrorView({
    required this.theme,
    required this.colorScheme,
    required this.error,
    required this.onRetry,
    required this.onBack,
    this.title = 'Something went wrong',
    this.icon = Icons.cloud_off_rounded,
  });
  final ThemeData theme;
  final ColorScheme colorScheme;
  final String error;

  /// Null when a retry cannot help (e.g. the daily quota is used up): the
  /// view then offers only Go back.
  final VoidCallback? onRetry;
  final VoidCallback onBack;
  final String title;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: IconButton(
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
            ),
            const Spacer(),
            Icon(
              icon,
              size: 56,
              color: colorScheme.error.withAlpha(180),
            ),
            const SizedBox(height: 16),
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              error,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 24),
            if (onRetry != null)
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Try Again'),
              )
            else
              FilledButton.icon(
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text('Go back'),
              ),
            const Spacer(),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Glass circle button (back, etc)
// ---------------------------------------------------------------------------
class _GlassCircleButton extends StatelessWidget {
  const _GlassCircleButton({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ClipOval(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Material(
          color: colorScheme.surface.withAlpha(200),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Icon(icon, size: 20, color: colorScheme.onSurface),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Route selector (top-right compact pills)
// ---------------------------------------------------------------------------
class _RouteSelector extends StatelessWidget {
  const _RouteSelector({
    required this.routes,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<RouteOption> routes;
  final int selectedIndex;
  final void Function(int) onSelected;

  static const _colors = [AppTheme.limeGreen, AppTheme.darkGreen, AppTheme.softGreen];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerHigh.withAlpha(200),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: colorScheme.outlineVariant,
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: colorScheme.shadow.withAlpha(30),
                blurRadius: 15,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: List.generate(routes.length, (i) {
                  final isActive = i == selectedIndex;
                  final color = _colors[i % _colors.length];
                  return GestureDetector(
                    onTap: () => onSelected(i),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: isActive
                            ? color.withAlpha(50)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        boxShadow: isActive
                            ? [
                                BoxShadow(
                                  color: color.withAlpha(40),
                                  blurRadius: 8,
                                  offset: const Offset(0, 2),
                                ),
                              ]
                            : null,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 16,
                            height: 4,
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            routes[i].distance,
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: 9.5,
                              fontWeight: isActive
                                  ? FontWeight.w800
                                  : FontWeight.w500,
                              color: isActive
                                  ? AppTheme.darkGreen 
                                  : colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Sheet header with stats
// ---------------------------------------------------------------------------
class _SheetHeader extends StatelessWidget {
  const _SheetHeader({
    required this.selectedCount,
    required this.totalCount,
    required this.estDays,
    required this.exceedsTrip,
    this.tripDays,
    this.route,
  });

  final int selectedCount;
  final int totalCount;
  final int estDays;
  final bool exceedsTrip;
  final int? tripDays;
  final RouteOption? route;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                'Places to Visit',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              const Spacer(),
              if (route != null && route!.summary.isNotEmpty)
                Flexible(
                  child: Text(
                    'via ${route!.summary}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant.withAlpha(140),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          // Stats ribbon
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _StatPill(
                icon: Icons.place_rounded,
                label: '$selectedCount / $totalCount',
                color: AppTheme.darkGreen,
                bgColor: AppTheme.softGreen.withAlpha(150),
              ),
              _StatPill(
                icon: Icons.schedule_rounded,
                label: '~$estDays day${estDays > 1 ? 's' : ''}',
                color: AppTheme.darkGreen,
                bgColor: AppTheme.softGreen.withAlpha(150),
              ),
              if (route != null)
                _StatPill(
                  icon: Icons.straighten_rounded,
                  label: route!.distance,
                  color: colorScheme.onSurfaceVariant,
                  bgColor: colorScheme.surfaceContainerHighest.withAlpha(120),
                ),
              if (exceedsTrip)
                _StatPill(
                  icon: Icons.warning_amber_rounded,
                  label: 'Exceeds ${tripDays}d trip',
                  color: colorScheme.error,
                  bgColor: colorScheme.errorContainer.withAlpha(80),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Stat pill widget
// ---------------------------------------------------------------------------
class _StatPill extends StatelessWidget {
  const _StatPill({
    required this.icon,
    required this.label,
    required this.color,
    required this.bgColor,
  });

  final IconData icon;
  final String label;
  final Color color;
  final Color bgColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: color.withAlpha(40),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: color.withAlpha(10),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
              fontSize: 11,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Capacity warning sheet
// ---------------------------------------------------------------------------
class _CapacityWarningSheet extends StatefulWidget {
  const _CapacityWarningSheet({
    required this.estDays,
    required this.tripDays,
    required this.selectedCount,
    required this.onProceed,
    required this.onDaysChange,
  });

  final int estDays;
  final int tripDays;
  final int selectedCount;
  final VoidCallback onProceed;
  final ValueChanged<int> onDaysChange;

  @override
  State<_CapacityWarningSheet> createState() => _CapacityWarningSheetState();
}

class _CapacityWarningSheetState extends State<_CapacityWarningSheet> {
  late int _days = widget.tripDays;

  void _setDays(int next) {
    final clamped = next.clamp(1, 30);
    if (clamped == _days) return;
    setState(() => _days = clamped);
    widget.onDaysChange(clamped);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final overflowDays = widget.estDays - _days;
    final isOver = overflowDays > 0;

    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: EdgeInsets.fromLTRB(
          24,
          20,
          24,
          MediaQuery.of(context).padding.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Drag handle
            Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.only(bottom: 20),
              decoration: BoxDecoration(
                color: colorScheme.outlineVariant,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            // Status icon — swaps tone once the trip is long enough.
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: isOver
                    ? colorScheme.errorContainer.withAlpha(100)
                    : colorScheme.primaryContainer.withAlpha(120),
                shape: BoxShape.circle,
              ),
              child: Icon(
                isOver
                    ? Icons.event_busy_rounded
                    : Icons.event_available_rounded,
                color: isOver ? colorScheme.error : colorScheme.primary,
                size: 30,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              isOver
                  ? 'Too many stops for $_days day${_days > 1 ? 's' : ''}'
                  : 'You\'re good to go',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 10),
            Text(
              isOver
                  ? 'Your ${widget.selectedCount} selected stops need ~${widget.estDays} days, but your trip is $_days day${_days > 1 ? 's' : ''} — that\'s $overflowDays day${overflowDays > 1 ? 's' : ''} over. Add days below, or generate anyway and let the AI compress the plan.'
                  : 'Your ${widget.selectedCount} stops fit comfortably in $_days days. The plan will have room to breathe.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.55,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            // Stat row — "Trip is" becomes an inline stepper.
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(
                color: isOver
                    ? colorScheme.errorContainer.withAlpha(40)
                    : colorScheme.primaryContainer.withAlpha(40),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: (isOver ? colorScheme.error : colorScheme.primary)
                      .withAlpha(40),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _WarningStatItem(
                      label: 'Selected',
                      value:
                          '${widget.selectedCount} stop${widget.selectedCount > 1 ? 's' : ''}',
                    ),
                  ),
                  Container(
                    width: 1,
                    height: 34,
                    color: colorScheme.outlineVariant,
                  ),
                  Expanded(
                    child: _WarningStatItem(
                      label: 'Needs',
                      value:
                          '~${widget.estDays} day${widget.estDays > 1 ? 's' : ''}',
                    ),
                  ),
                  Container(
                    width: 1,
                    height: 34,
                    color: colorScheme.outlineVariant,
                  ),
                  Expanded(
                    child: _DayStepper(
                      days: _days,
                      canDecrease: _days > 1,
                      canIncrease: _days < 30,
                      valueColor:
                          isOver ? colorScheme.error : colorScheme.primary,
                      onDecrease: () => _setDays(_days - 1),
                      onIncrease: () => _setDays(_days + 1),
                    ),
                  ),
                ],
              ),
            ),
            if (isOver) ...[
              const SizedBox(height: 12),
              // One-tap shortcut to match the AI's recommendation.
              Align(
                alignment: Alignment.center,
                child: TextButton.icon(
                  onPressed: () => _setDays(widget.estDays),
                  icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                  label: Text(
                    'Match ~${widget.estDays} days',
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: colorScheme.primary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text('Adjust Stops'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: widget.onProceed,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      backgroundColor:
                          isOver ? colorScheme.error : colorScheme.primary,
                      foregroundColor:
                          isOver ? colorScheme.onError : colorScheme.onPrimary,
                    ),
                    child: Text(isOver ? 'Generate Anyway' : 'Generate'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DayStepper extends StatelessWidget {
  const _DayStepper({
    required this.days,
    required this.canDecrease,
    required this.canIncrease,
    required this.valueColor,
    required this.onDecrease,
    required this.onIncrease,
  });

  final int days;
  final bool canDecrease;
  final bool canIncrease;
  final Color valueColor;
  final VoidCallback onDecrease;
  final VoidCallback onIncrease;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Trip is',
          style: theme.textTheme.labelSmall?.copyWith(
            color: cs.onSurfaceVariant,
            fontSize: 10,
            letterSpacing: 0.2,
          ),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _StepperButton(
              icon: Icons.remove_rounded,
              enabled: canDecrease,
              onTap: onDecrease,
            ),
            const SizedBox(width: 6),
            SizedBox(
              width: 46,
              child: Text(
                '$days d',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: valueColor,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(width: 6),
            _StepperButton(
              icon: Icons.add_rounded,
              enabled: canIncrease,
              onTap: onIncrease,
            ),
          ],
        ),
      ],
    );
  }
}

class _StepperButton extends StatelessWidget {
  const _StepperButton({
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Opacity(
      opacity: enabled ? 1 : 0.35,
      child: InkResponse(
        onTap: enabled ? onTap : null,
        radius: 18,
        child: Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withAlpha(120),
            shape: BoxShape.circle,
            border: Border.all(color: cs.outlineVariant),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: 14, color: cs.onSurface),
        ),
      ),
    );
  }
}

class _WarningStatItem extends StatelessWidget {
  const _WarningStatItem({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Column(
      children: [
        Text(
          value,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Tourist / Local toggle
// ---------------------------------------------------------------------------
class _SpotToggle extends StatelessWidget {
  const _SpotToggle({required this.isLocal, required this.onChanged});
  final bool isLocal;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = cs.brightness == Brightness.dark;

    return Container(
      width: 164,
      height: 44,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: isDark 
            ? cs.surfaceContainerHighest.withAlpha(80) 
            : cs.surfaceContainerHighest.withAlpha(120),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Stack(
        children: [
          // Animated slider
          AnimatedAlign(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOutCubic,
            alignment: isLocal ? Alignment.centerRight : Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: 0.5,
              child: Container(
                decoration: BoxDecoration(
                  color: isDark ? cs.primary : Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: cs.shadow.withAlpha(50),
                      blurRadius: 4,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // Labels
          // Labels
          Positioned.fill(
            child: Row(
              children: [
                _ToggleItem(
                  label: 'Tourist',
                  icon: Icons.photo_camera_rounded,
                  selected: !isLocal,
                  onTap: () => onChanged(false),
                ),
                _ToggleItem(
                  label: 'Local',
                  icon: Icons.explore_rounded,
                  selected: isLocal,
                  onTap: () => onChanged(true),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ToggleItem extends StatelessWidget {
  const _ToggleItem({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected 
                    ? (cs.brightness == Brightness.dark ? Colors.white : AppTheme.darkGreen) 
                    : cs.onSurfaceVariant.withAlpha(150),
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  fontSize: 11,
                  color: selected 
                      ? (cs.brightness == Brightness.dark ? Colors.white : AppTheme.darkGreen) 
                      : cs.onSurfaceVariant.withAlpha(150),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Place card — premium full-width hero design
// ---------------------------------------------------------------------------
class _PlaceCard extends StatefulWidget {
  const _PlaceCard({
    required this.place,
    required this.onToggle,
    required this.onTap,
    this.routeSummary,
  });

  final DiscoveredPlace place;
  final VoidCallback onToggle;
  final VoidCallback onTap;
  final String? routeSummary;

  @override
  State<_PlaceCard> createState() => _PlaceCardState();
}

class _PlaceCardState extends State<_PlaceCard> {
  Color? _extractedColor;

  @override
  void initState() {
    super.initState();
    _updatePalette();
  }

  @override
  void didUpdateWidget(covariant _PlaceCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.place.photoUrl != widget.place.photoUrl) {
      _updatePalette();
    }
  }

  /// The one photo URL this card uses — for the image AND the palette — the
  /// canonical URL (same as the loading rail / detail sheet), so each place
  /// photo is downloaded and billed once. An OSM place's Commons photo costs
  /// nothing.
  String? get _photoUrl => widget.place.photoUrl;

  Future<void> _updatePalette() async {
    final imageUrl = _photoUrl;
    if (imageUrl == null) return;

    try {
      // PaletteGenerator quantizes every pixel it is given, on the UI
      // isolate; decode a 100 px copy instead of the full 800 px photo. Same
      // URL, so still one download and one disk-cache entry.
      final palette = await PaletteCacheService().getPalette(
        ResizeImage(CachedNetworkImageProvider(imageUrl), width: 100),
        widget.place.placeId,
      );

      if (mounted) {
        setState(() {
          // Choose the most vibrant color, fall back to dominant
          _extractedColor = palette.vibrantColor?.color ?? 
                           palette.darkVibrantColor?.color ?? 
                           palette.dominantColor?.color;
        });
      }
    } catch (_) {
      // Fallback to category tint
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final selected = widget.place.isSelected;
    final isDark = cs.brightness == Brightness.dark;

    return GestureDetector(
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: _getFinalTint(widget.place.category),
          borderRadius: BorderRadius.circular(22),
          boxShadow: [
            BoxShadow(
              color: selected
                  ? AppTheme.darkGreen.withAlpha(isDark ? 50 : 40)
                  : cs.shadow.withAlpha(isDark ? 30 : 12),
              blurRadius: selected ? 18 : 10,
              offset: const Offset(0, 5),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Immersive Image Area ───────────────────────────────────────────
            Stack(
              children: [
                Hero(
                  tag: 'place_photo_${widget.place.placeId}',
                  child: ClipRRect(
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
                    child: SizedBox(
                      height: 125,
                      width: double.infinity,
                      child: _photoUrl != null
                          ? CachedNetworkImage(
                              imageUrl: _photoUrl!,
                              fit: BoxFit.cover,
                              placeholder: (_, _) => _HeroPlaceholder(cs: cs),
                              errorWidget: (_, _, _) => _HeroPlaceholder(cs: cs),
                            )
                          : _HeroPlaceholder(cs: cs),
                    ),
                  ),
                ),
                
                // Top badges (floating over image)
                Positioned(
                  top: 12,
                  left: 12,
                  right: 12,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      _Badge(
                        label: widget.place.displayCategory.toUpperCase(),
                        bg: Colors.black.withAlpha(120),
                        fg: Colors.white,
                        fontSize: 8,
                        letterSpacing: 0.5,
                      ),
                      if (widget.place.priceLevel != null && (widget.place.priceLevel ?? 0) > 0)
                        _Badge(
                          label: '\$' * (widget.place.priceLevel ?? 0),
                          bg: const Color(0xFF2E7D32).withAlpha(200),
                          fg: Colors.white,
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                        ),
                    ],
                  ),
                ),

                // Selection Button (Floating over image corner)
                Positioned(
                  bottom: 10,
                  right: 10,
                  child: GestureDetector(
                    onTap: widget.onToggle,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: selected ? AppTheme.darkGreen : Colors.white.withAlpha(220),
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: cs.shadow.withAlpha(50),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Icon(
                        selected ? Icons.check_rounded : Icons.add_rounded,
                        size: 20,
                        color: selected ? Colors.white : AppTheme.darkGreen,
                      ),
                    ),
                  ),
                ),
              ],
            ),

            // ── Content Area ───────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          widget.place.name,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: cs.onSurface,
                            fontSize: 16,
                            height: 1.2,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (widget.place.rating != null) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm - 2,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.14),
                            borderRadius: AppRadii.brXs,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.star_rounded,
                                size: 12,
                                color: AppTheme.darkGreen,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                (widget.place.rating ?? 0.0).toStringAsFixed(1),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: isDark
                                      ? cs.primary
                                      : AppTheme.darkGreen,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                  // The local-language name under the English one.
                  if (widget.place.localName != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        widget.place.localName!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(
                        Icons.near_me_rounded,
                        size: 12,
                        color: cs.onSurfaceVariant.withAlpha(150),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${widget.place.distanceFromRouteKm.toStringAsFixed(1)} km off route',
                        style: TextStyle(
                          fontSize: 11,
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const Spacer(),
                      if (widget.place.openNow != null)
                        Text(
                          (widget.place.openNow ?? false) ? 'OPEN NOW' : 'CLOSED',
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.5,
                            color: (widget.place.openNow ?? false)
                                ? const Color(0xFF2E7D32)
                                : const Color(0xFFC62828),
                          ),
                        ),
                    ],
                  ),
                  // A Commons photo's licence credit.
                  if (_photoUrl != null && widget.place.photoCredit != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: PhotoCreditLabel(
                        credit: widget.place.photoCredit!,
                        padding: EdgeInsets.zero,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Color _getFinalTint(String? category) {
    if (_extractedColor != null) {
      return _extractedColor!.withValues(alpha: 0.1); // Using new withValues for premium smoothness
    }
    return _getCategoryTint(category);
  }

  Color _getCategoryTint(String? category) {
    switch (category) {
      case 'park':
      case 'nature':
        return AppTheme.softGreen.withAlpha(25);
      case 'temple':
        return const Color(0xFFD97B58).withAlpha(20);
      case 'museum':
        return const Color(0xFF8D7F7D).withAlpha(20);
      case 'attraction':
        return const Color(0xFF6A99A8).withAlpha(20);
      case 'poi':
        return AppTheme.softGreen.withAlpha(20);
      default:
        return Colors.white;
    }
  }
}

// ---------------------------------------------------------------------------
// Small pill badge used inside the place card
// ---------------------------------------------------------------------------
class _Badge extends StatelessWidget {
  const _Badge({
    required this.label,
    required this.bg,
    required this.fg,
    this.fontSize = 10,
    this.fontWeight = FontWeight.w500,
    this.letterSpacing = 0.0,
  });

  final String label;
  final Color bg;
  final Color fg;
  final double fontSize;
  final FontWeight fontWeight;
  final double letterSpacing;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 6, sigmaY: 6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: fontWeight,
              color: fg,
              letterSpacing: letterSpacing,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Hero-sized photo placeholder
// ---------------------------------------------------------------------------
class _HeroPlaceholder extends StatelessWidget {
  const _HeroPlaceholder({required this.cs});
  final ColorScheme cs;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: cs.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.landscape_rounded,
          size: 48,
          color: cs.onSurfaceVariant.withAlpha(50),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Modern plan bar — floating pill at the bottom of the discovery screen
// ---------------------------------------------------------------------------
class _PlanBar extends StatelessWidget {
  const _PlanBar({
    required this.selectedCount,
    required this.onExpand,
    required this.onGenerate,
    this.routeLabel,
    this.exceedsTrip = false,
    this.tripDays,
  });

  final int selectedCount;
  final String? routeLabel;

  /// True when the estimated days for the selection exceed the trip length —
  /// surfaced inline so the user gets ambient warning before tapping Generate.
  final bool exceedsTrip;
  final int? tripDays;
  final VoidCallback onExpand;
  final VoidCallback? onGenerate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasSelection = selectedCount > 0;

    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: colorScheme.shadow.withAlpha(30),
            blurRadius: 24,
            offset: const Offset(0, 6),
          ),
          if (hasSelection)
            BoxShadow(
              color: colorScheme.primary.withAlpha(25),
              blurRadius: 20,
              offset: const Offset(0, 4),
            ),
        ],
        border: Border.all(
          color: hasSelection
              ? colorScheme.primary.withAlpha(40)
              : colorScheme.outlineVariant.withAlpha(60),
          width: 1,
        ),
      ),
      child: IntrinsicHeight(
        child: Row(
          children: [
            // ── Left tap area: count + info ──
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onExpand,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    children: [
                      // Animated count badge
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 300),
                        switchInCurve: Curves.easeOutBack,
                        switchOutCurve: Curves.easeIn,
                        transitionBuilder: (child, anim) => ScaleTransition(
                          scale: anim,
                          child: FadeTransition(opacity: anim, child: child),
                        ),
                        child: Container(
                          key: ValueKey(selectedCount),
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: hasSelection
                                ? colorScheme.primary
                                : colorScheme.surfaceContainerHighest,
                            shape: BoxShape.circle,
                          ),
                          child: Center(
                            child: Text(
                              '$selectedCount',
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: hasSelection
                                    ? colorScheme.onPrimary
                                    : colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 250),
                              child: hasSelection
                                  ? Text(
                                      key: const ValueKey('selected'),
                                      '$selectedCount stop${selectedCount != 1 ? 's' : ''} selected',
                                      style: theme.textTheme.labelLarge?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    )
                                  : Row(
                                      key: const ValueKey('idle'),
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          'Tap',
                                          style: theme.textTheme.labelLarge
                                              ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        const _PulsingPlus(),
                                        const SizedBox(width: 6),
                                        Text(
                                          'to add stops',
                                          style: theme.textTheme.labelLarge
                                              ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                            ),
                            if (exceedsTrip && hasSelection)
                              Row(
                                children: [
                                  Icon(
                                    Icons.warning_amber_rounded,
                                    size: 12,
                                    color: Colors.orange.shade800,
                                  ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      tripDays != null
                                          ? 'Over your $tripDays-day trip'
                                          : 'Exceeds your trip length',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: Colors.orange.shade800,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            else if (routeLabel != null)
                              Text(
                                routeLabel!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                  fontSize: 11,
                                ),
                              ),
                          ],
                        ),
                      ),
                      // Neutral resize affordance — onExpand snaps the sheet to
                      // its middle from either direction, so a directional arrow
                      // would be wrong half the time.
                      Icon(
                        Icons.unfold_more_rounded,
                        size: 20,
                        color: colorScheme.onSurfaceVariant.withAlpha(120),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // ── Divider ──
            Container(
              width: 1,
              height: 48,
              color: colorScheme.outlineVariant.withAlpha(60),
            ),
            // ── Generate button ──
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: FilledButton.icon(
                onPressed: onGenerate,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  disabledBackgroundColor:
                     colorScheme.surfaceContainerHighest,
                  disabledForegroundColor:
                     colorScheme.onSurfaceVariant.withAlpha(100),
                ),
                icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                label: const Text('Generate'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Pulsing "+" chip for the empty-selection hint — mirrors the add button on
// each place card and gently breathes to draw the eye to the affordance.
// ---------------------------------------------------------------------------
class _PulsingPlus extends StatefulWidget {
  const _PulsingPlus();
  @override
  State<_PulsingPlus> createState() => _PulsingPlusState();
}

class _PulsingPlusState extends State<_PulsingPlus>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final val = Curves.easeInOut.transform(_controller.value);
        return Transform.scale(
          scale: 1 + 0.12 * val,
          child: Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: colorScheme.primary,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: colorScheme.primary.withAlpha((val * 110).toInt()),
                  blurRadius: 6 + 6 * val,
                  spreadRadius: 1 * val,
                ),
              ],
            ),
            child: Icon(
              Icons.add_rounded,
              size: 15,
              color: colorScheme.onPrimary,
            ),
          ),
        );
      },
    );
  }
}

// ─── Radius controls (single-destination / city-stay only) ────────────────────

class _RadiusChips extends StatelessWidget {
  const _RadiusChips({
    required this.selected,
    required this.onSelect,
    required this.presets,
  });

  final double selected;
  final void Function(double km) onSelect;
  final List<double> presets;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          decoration: BoxDecoration(
            color: cs.surfaceContainerHigh.withValues(alpha: 0.88),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: 0.5),
            ),
            boxShadow: [
              BoxShadow(
                color: cs.shadow.withValues(alpha: 0.12),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: presets.map((km) {
              final isSelected = (km - selected).abs() < 1;
              return GestureDetector(
                onTap: () => onSelect(km),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: isSelected ? cs.primary : Colors.transparent,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    '${km.toInt()} km',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: isSelected ? cs.onPrimary : cs.onSurface,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }
}

class _RediscoverPill extends StatelessWidget {
  const _RediscoverPill({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return GestureDetector(
      onTap: onTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: cs.primary.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: cs.primary.withValues(alpha: 0.3),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.refresh_rounded, size: 14, color: cs.onPrimary),
                const SizedBox(width: 5),
                Text(
                  'Rediscover',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: cs.onPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
