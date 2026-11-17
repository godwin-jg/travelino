import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:image_picker/image_picker.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/core/services/analytics.dart';
import 'package:travelino/core/services/notification_service.dart';
import 'package:travelino/core/ui/notification_priming.dart';
import 'package:travelino/features/ai/presentation/providers/ai_providers.dart';
import 'package:travelino/features/journal/presentation/providers/journal_providers.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/trip/presentation/widgets/meal_reminder_banner.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/features/map/data/directions_service.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/features/map/presentation/widgets/nearby_places_sheet.dart';
import 'package:travelino/features/map/presentation/widgets/route_summary_card.dart';
import 'package:travelino/features/map/presentation/widgets/stop_info_card.dart';
import 'package:travelino/features/map/presentation/utils/custom_marker_painter.dart';
import 'package:travelino/features/navigation/data/stop_visits_repository.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/constants/map_styles.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';
import 'package:travelino/core/providers/profile_currency_provider.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/vehicle.dart';

class MapViewScreen extends ConsumerStatefulWidget {
  const MapViewScreen({super.key, required this.tripId});

  final String tripId;

  @override
  ConsumerState<MapViewScreen> createState() => _MapViewScreenState();
}

class _MapViewScreenState extends ConsumerState<MapViewScreen> {
  GoogleMapController? _mapController;
  bool _hasAutoFitted = false;
  Stop? _selectedStop;
  bool _showNearbySheet = false;

  /// Latest GPS fix. Updated on every stream tick WITHOUT setState (the map
  /// draws the blue dot natively); the screen only rebuilds when the first
  /// fix arrives or [_etaOrigin] moves.
  LatLng? _userLocation;

  /// Throttled origin for the per-stop ETA hints. Each new value is a billed
  /// Distance Matrix request, so it only advances after a real move (see
  /// [_maybeAdvanceEtaOrigin]), never per 10 m GPS tick.
  LatLng? _etaOrigin;
  DateTime? _etaOriginAt;

  /// Whether this screen's route was on top at the last build; the ETA
  /// origin only advances while it is (see build).
  bool _routeIsCurrent = true;
  static const _etaRefreshDistanceKm = 1.5;
  static const _etaRefreshInterval = Duration(minutes: 10);
  static const _etaMinMoveKm = 0.25;

  /// Nearby-sheet search centre, fixed when the sheet opens.
  LatLng? _nearbyCenter;
  bool _nearbyCenterIsGps = false;

  /// Current camera target, tracked without rebuilding.
  LatLng? _cameraTarget;

  /// Serializes optimized-order writes; older pending ones are skipped.
  Future<void> _persistQueue = Future.value();
  int _persistSeq = 0;

  /// Double-tap guards: the status write before drive mode, and the visit
  /// lookup + confirmation dialog before a replan (both await the network
  /// before anything on screen changes).
  bool _startingNavigation = false;
  bool _replanPrompting = false;
  // True once we've confirmed location is unavailable (services off or
  // permission permanently denied) so the origin picker can offer an
  // actionable "enable location" prompt instead of "waiting for GPS fix…".
  bool _locationBlocked = false;
  DirectionsResult? _directionsResult;
  List<Stop>? _optimizedRouteStops;
  bool _loadingDirections = false;

  /// Custom loop origin for single-destination trips. Defaults to null
  /// (meaning "My Location" / GPS fallback to city center).
  LatLng? _loopOriginLatLng;
  String _loopOriginLabel = 'My Location';
  double _currentZoom = 14.5;
  int _lastBuiltZoomLevel = 14;
  Timer? _zoomDebounce;
  final _nearbySheetController = DraggableScrollableController();

  Map<String, BitmapDescriptor> _customMarkerIcons = {};

  /// Monotonically increasing build ID — avoids the race condition where a
  /// slow async marker build overwrites a newer one. Each call to
  /// [_buildCustomMarkers] bumps this; the build only writes back to state
  /// if its ID is still the latest when it finishes.
  int _markerBuildId = 0;

  /// Trip ID we've already scheduled meal notifications for in this screen
  /// lifecycle. Prevents duplicate permission prompts / reschedules when
  /// build runs multiple times.
  String? _mealScheduledTripId;

  static const _routeColors = [
    AppTheme.limeGreen,
    AppTheme.forestGreen,
    AppTheme.terracotta,
  ];

  @override
  void initState() {
    super.initState();
    // Seed from a fix the shared stream may already hold; ref.listen in
    // build only reports later changes.
    final current = ref.read(userLocationProvider);
    if (current != null) {
      _userLocation = current;
      _maybeAdvanceEtaOrigin(current);
    }
  }

  @override
  void dispose() {
    _zoomDebounce?.cancel();
    _mapController?.dispose();
    _nearbySheetController.dispose();
    super.dispose();
  }

  /// Advances [_etaOrigin] only after the user moved > 1.5 km, or > 250 m
  /// once 10 minutes have passed. Returns true when it changed.
  bool _maybeAdvanceEtaOrigin(LatLng position) {
    final anchor = _etaOrigin;
    final anchoredAt = _etaOriginAt;
    final now = DateTime.now();
    if (anchor != null && anchoredAt != null) {
      final movedKm = ref
          .read(locationServiceProvider)
          .calculateDistance(
            anchor.latitude,
            anchor.longitude,
            position.latitude,
            position.longitude,
          );
      final stale = now.difference(anchoredAt) > _etaRefreshInterval;
      if (movedKm < _etaRefreshDistanceKm &&
          !(stale && movedKm >= _etaMinMoveKm)) {
        return false;
      }
    }
    _etaOrigin = position;
    _etaOriginAt = now;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // While another route covers the map (drive mode, journal, …) nobody sees
    // the ETA hints, so the origin doesn't advance and no Distance Matrix
    // request is made. ModalRoute.of rebuilds this screen when it becomes
    // current again, and the origin catches up here.
    final isCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if (isCurrent && !_routeIsCurrent && _userLocation != null) {
      _maybeAdvanceEtaOrigin(_userLocation!);
    }
    _routeIsCurrent = isCurrent;

    // Keep local _userLocation in sync with the shared position stream
    // without rebuilding the map on every 10 m tick (see _userLocation).
    ref.listen(userPositionStreamProvider, (_, next) {
      next.whenData((position) {
        if (!mounted) return;
        final latLng = LatLng(position.latitude, position.longitude);
        final hadFix = _userLocation != null;
        _userLocation = latLng;
        final etaMoved = _routeIsCurrent && _maybeAdvanceEtaOrigin(latLng);
        if (!hadFix || etaMoved) {
          setState(() => _locationBlocked = false);
        }
      });
    });

    final tripAsync = ref.watch(tripDetailProvider(widget.tripId));
    final stopsAsync = ref.watch(tripStopsProvider(widget.tripId));
    final mapType = ref.watch(mapTypeProvider);
    final selectedRouteIndex = ref.watch(selectedRouteIndexProvider);
    final travelEstimatesAsync = ref.watch(
      stopTravelEstimatesProvider((
        tripId: widget.tripId,
        originLat: _etaOrigin?.latitude,
        originLng: _etaOrigin?.longitude,
      )),
    );

    return Scaffold(
      body: stopsAsync.when(
        data: (stops) => tripAsync.when(
          data: (trip) {
            if (trip == null) {
              return const Center(child: Text('Trip not found'));
            }
            // Schedule meal reminders once per trip-open. Runs after the
            // first frame so the permission dialog doesn't overlap with
            // the initial map paint.
            _maybeScheduleMeals(trip);
            final travelEstimates =
                travelEstimatesAsync.valueOrNull ??
                const <String, StopTravelEstimate>{};
            return _buildMap(
              trip,
              stops,
              mapType,
              selectedRouteIndex,
              travelEstimates,
            );
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => _MapErrorBody(
            message: 'Could not load this trip.',
            onRetry: () => ref.invalidate(tripDetailProvider(widget.tripId)),
          ),
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 48),
                const SizedBox(height: 12),
                const Text(
                  'Could not load route stops.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () =>
                      ref.invalidate(tripStopsProvider(widget.tripId)),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMap(
    Trip trip,
    List<Stop> stops,
    MapType mapType,
    int selectedRouteIndex,
    Map<String, StopTravelEstimate> travelEstimates,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final profileCurrency = ref.watch(profileCurrencyProvider);
    final tripCurrency = trip.currency ?? profileCurrency;
    final selectedStops = stops.where((s) => s.isSelected).toList()
      ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

    final markers = _buildMarkers(
      stops,
      travelEstimates,
      tripCurrency: tripCurrency,
      profileCurrency: profileCurrency,
    );
    final polylines = _buildPolylines(selectedRouteIndex);

    final tripStartLatLng = (trip.startLat != 0.0 || trip.startLng != 0.0)
        ? LatLng(trip.startLat, trip.startLng)
        : null;
    final initialTarget = stops.isNotEmpty
        ? LatLng(stops.first.lat, stops.first.lng)
        : _userLocation ?? tripStartLatLng ?? const LatLng(20.5937, 78.9629);

    return Stack(
      children: [
        RepaintBoundary(
          child: GoogleMap(
            onMapCreated: (controller) {
              _mapController = controller;
              if (!_hasAutoFitted) {
                _hasAutoFitted = true;
                Future.delayed(const Duration(milliseconds: 400), () {
                  if (mounted) _fitBounds(selectedStops, trip);
                });
              }
            },
            initialCameraPosition: CameraPosition(
              target: initialTarget,
              zoom: 14.5,
            ),
            style: MapStyles.retroPaper,
            mapType: mapType,
            markers: markers,
            polylines: polylines,
            circles: trip.isSingleDestination
                ? {
                    Circle(
                      circleId: const CircleId('search_radius'),
                      center: LatLng(trip.endLat, trip.endLng),
                      radius: 30000,
                      fillColor: colorScheme.primary.withValues(alpha: 0.15),
                      strokeColor: colorScheme.primary.withValues(alpha: 0.4),
                      strokeWidth: 2,
                    ),
                  }
                : const <Circle>{},
            myLocationEnabled: true,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: false,
            compassEnabled: true,
            onTap: (_) => setState(() => _selectedStop = null),
            onCameraMove: (position) {
              _cameraTarget = position.target;
              _currentZoom = position.zoom;
              final newZoomInt = _currentZoom.floor();
              if (newZoomInt != _lastBuiltZoomLevel &&
                  newZoomInt >= 10 &&
                  newZoomInt <= 16) {
                _zoomDebounce?.cancel();
                _zoomDebounce = Timer(const Duration(milliseconds: 150), () {
                  if (mounted) {
                    setState(() => _lastBuiltZoomLevel = newZoomInt);
                  }
                });
              }
            },
          ),
        ),

        SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              children: [
                Row(
                  children: [
                    _CircleButton(
                      icon: Icons.arrow_back,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const Spacer(),
                    // Plan switcher — only visible when this trip has a saved
                    // AI plan. Lets the user hop back to the itinerary view
                    // without going through the trip detail screen.
                    if (ref
                            .watch(tripDetailProvider(widget.tripId))
                            .valueOrNull
                            ?.aiItinerary !=
                        null) ...[
                      _CircleButton(
                        icon: Icons.auto_awesome,
                        onPressed: () =>
                            popOrGo(context, '/trip/${widget.tripId}'),
                      ),
                      const SizedBox(width: 8),
                    ],
                    _CircleButton(
                      icon: _mapTypeIcon(mapType),
                      onPressed: _cycleMapType,
                    ),
                  ],
                ),
                // Trip progress chip — shows live stop count + next stop
                // distance. Only renders when we have selected stops AND
                // a loaded trip, so it disappears cleanly on discover-only
                // map sessions.
                if (selectedStops.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _TripProgressChip(tripId: widget.tripId, stops: stops),
                ],
              ],
            ),
          ),
        ),

        // ── "Starting from" chip for single destination loop routing ────
        if (!_showNearbySheet &&
            _selectedStop == null &&
            trip.isSingleDestination &&
            selectedStops.isNotEmpty &&
            _directionsResult?.hasRoutes != true)
          Positioned(
            bottom: 82,
            left: 16,
            right: 16,
            child: Align(
              alignment: Alignment.centerLeft,
              child: GestureDetector(
                onTap: () => _showLoopOriginPicker(trip, stops, selectedStops),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.surface,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: colorScheme.outlineVariant.withAlpha(120),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withAlpha(20),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.trip_origin_rounded,
                        size: 14,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Starting from: $_loopOriginLabel',
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: colorScheme.onSurface,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.expand_more_rounded,
                        size: 16,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

        // ── Action buttons (Explore Nearby + Get Route) ──────────────────
        // Fade out when route summary is visible or nearby sheet is open.
        if (!_showNearbySheet && _selectedStop == null)
          Positioned(
            bottom: 30,
            left: 16,
            right: 16,
            child: AnimatedOpacity(
              opacity: (_directionsResult?.hasRoutes == true) ? 0.0 : 1.0,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              child: IgnorePointer(
                ignoring: _directionsResult?.hasRoutes == true,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  child:
                      (selectedStops.length >= 2 ||
                          (trip.isSingleDestination &&
                              selectedStops.isNotEmpty))
                      ? Row(
                          key: const ValueKey('with_route'),
                          children: [
                            _buildDiscoverNearbyButton(trip, stops),
                            const SizedBox(width: 8),
                            Expanded(
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 200),
                                child: _loadingDirections
                                    ? const SizedBox(
                                        key: ValueKey('loading'),
                                        height: 44,
                                        child: Center(
                                          child: SizedBox(
                                            width: 20,
                                            height: 20,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2.5,
                                            ),
                                          ),
                                        ),
                                      )
                                    : SizedBox(
                                        key: const ValueKey('route'),
                                        width: double.infinity,
                                        child: _buildGetRouteButton(
                                          trip,
                                          selectedStops,
                                        ),
                                      ),
                              ),
                            ),
                          ],
                        )
                      : SizedBox(
                          key: const ValueKey('only_nearby'),
                          width: double.infinity,
                          child: _buildDiscoverNearbyButton(trip, stops),
                        ),
                ),
              ),
            ),
          ),

        // ── Route summary sheet (fades in over action buttons) ────────────
        if (!_showNearbySheet && _selectedStop == null)
          Positioned.fill(
            child: AnimatedOpacity(
              opacity: (_directionsResult?.hasRoutes == true) ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOut,
              child: IgnorePointer(
                ignoring: _directionsResult?.hasRoutes != true,
                child:
                    (_directionsResult != null && _directionsResult!.hasRoutes)
                    ? RouteSummaryCard(
                        routes: _directionsResult!.routes,
                        selectedStops: _optimizedRouteStops ?? selectedStops,
                        primaryAction: _buildPrimaryNavigationButton(
                          _optimizedRouteStops ?? selectedStops,
                        ),
                        currencyCode: tripCurrency,
                        profileCurrencyCode: profileCurrency,
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),

        // ── Stop info card (slides in from bottom) ────────────────────────
        if (!_showNearbySheet && _selectedStop != null)
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: StopInfoCard(
              stop: _selectedStop!,
              isInRoute: _selectedStop!.isSelected,
              currencyCode: tripCurrency,
              profileCurrencyCode: profileCurrency,
              onToggleRoute: () => _toggleStopRoute(_selectedStop!),
              onGetDetails: () {
                context.push(
                  '/trip/${widget.tripId}/landmark-qa',
                  extra: {'stop': _selectedStop!},
                );
              },
              onToggleFavorite: () => _toggleStopFavorite(_selectedStop!),
              onDismiss: () => setState(() => _selectedStop = null),
            ),
          ),

        // Meal banner before bottom sheets so SOS / Explore sheets are not
        // covered by the banner when it is visible.
        MealReminderBanner(
          bottomOffset: _selectedStop != null ? 240 : 96,
          onTap: () => _openNearbySheet(trip, stops),
        ),

        if (_showNearbySheet && _nearbyCenter != null)
          Positioned.fill(
            child: NearbyPlacesSheet(
              lat: _nearbyCenter!.latitude,
              lng: _nearbyCenter!.longitude,
              // Distances from the user when searching around them,
              // otherwise from the search centre.
              userLat: _nearbyCenterIsGps && _userLocation != null
                  ? _userLocation!.latitude
                  : _nearbyCenter!.latitude,
              userLng: _nearbyCenterIsGps && _userLocation != null
                  ? _userLocation!.longitude
                  : _nearbyCenter!.longitude,
              addedPlaceIds: stops
                  .map((s) => s.placeId)
                  .whereType<String>()
                  .toSet(),
              onAddPlace: _addPlaceAsStop,
              onClose: () => setState(() {
                _showNearbySheet = false;
                _selectedStop = null;
              }),
            ),
          ),

        // ── Map control FABs — always visible, positioned above active sheet ──
        Builder(
          builder: (context) {
            final screenH = MediaQuery.of(context).size.height;
            final hasRoute = _directionsResult?.hasRoutes == true;

            final child = Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FloatingActionButton.small(
                  heroTag: 'locate',
                  backgroundColor: colorScheme.surface,
                  foregroundColor: colorScheme.onSurface,
                  elevation: 3,
                  onPressed: _goToUserLocation,
                  child: const Icon(Icons.my_location_rounded, size: 20),
                ),
                const SizedBox(height: 8),
                if (stops.isNotEmpty || trip.isSingleDestination)
                  FloatingActionButton.small(
                    heroTag: 'fit_route',
                    backgroundColor: colorScheme.surface,
                    foregroundColor: colorScheme.onSurface,
                    elevation: 3,
                    onPressed: () => _fitBounds(
                      selectedStops.isNotEmpty ? selectedStops : stops,
                      trip,
                    ),
                    child: const Icon(Icons.zoom_out_map_rounded, size: 20),
                  ),
              ],
            );

            if (_showNearbySheet) {
              return AnimatedBuilder(
                animation: _nearbySheetController,
                builder: (context, child) {
                  final sheetSize = _nearbySheetController.isAttached
                      ? _nearbySheetController.size
                      : 0.45;
                  final fabBottom = screenH * sheetSize + 16.0;

                  return Positioned(
                    bottom: fabBottom,
                    right: 16,
                    child: child!,
                  );
                },
                child: child,
              );
            }

            final fabBottom = _selectedStop != null
                ? 250.0
                : hasRoute
                ? screenH * 0.37
                : 100.0;

            return Positioned(bottom: fabBottom, right: 16, child: child);
          },
        ),
      ],
    );
  }

  Future<void> _buildCustomMarkers(
    List<Stop> stops,
    Map<String, StopTravelEstimate> travelEstimates, {
    String tripCurrency = 'USD',
    String profileCurrency = 'USD',
  }) async {
    final buildId = ++_markerBuildId;

    final dpr = MediaQuery.of(context).devicePixelRatio;
    final newIcons = <String, BitmapDescriptor>{};

    for (final stop in stops) {
      // Bail early if a newer build was kicked off while we were awaiting.
      if (buildId != _markerBuildId) return;

      final isSelected = stop.id == _selectedStop?.id;
      final showLabel = _shouldShowMarkerLabel(isSelected);
      if (!showLabel) continue;
      final scale = _getMarkerScale(_currentZoom);
      final estimate = travelEstimates[stop.id];
      final key = _markerCacheKey(
        stop,
        isSelected,
        estimate,
        scale,
        tripCurrency: tripCurrency,
        profileCurrency: profileCurrency,
      );

      if (_customMarkerIcons.containsKey(key)) {
        newIcons[key] = _customMarkerIcons[key]!;
        continue;
      }

      newIcons[key] = await CustomMarkerPainter.createCategoryPill(
        name: stop.name,
        category: stop.category,
        subtitle: scale < 0.6
            ? null
            : _buildMarkerSubtitle(
                stop,
                estimate,
                isSelected: isSelected,
                tripCurrency: tripCurrency,
                profileCurrency: profileCurrency,
              ),
        isSelected: isSelected,
        devicePixelRatio: dpr,
        scale: scale,
      );
    }

    // Only apply this build if it's still the latest request.
    if (buildId != _markerBuildId) return;

    _customMarkerIcons = newIcons;
    if (mounted) setState(() {});
  }

  String _formatDurationCompact(String durationText) {
    final hourMatch = RegExp(r'(\d+)\s*h').firstMatch(durationText);
    final minMatch = RegExp(r'(\d+)\s*m').firstMatch(durationText);
    final h = hourMatch == null ? 0 : int.parse(hourMatch.group(1)!);
    final m = minMatch == null ? 0 : int.parse(minMatch.group(1)!);
    if (h > 0) return m > 0 ? '${h}h ${m}m' : '${h}h';
    return '${m}m';
  }

  String? _buildMarkerSubtitle(
    Stop stop,
    StopTravelEstimate? estimate, {
    required bool isSelected,
    String tripCurrency = 'USD',
    String profileCurrency = 'USD',
  }) {
    // Keep the map clean: show rich meta on selected marker, and only show
    // minimal ETA for others at very high zoom.
    final shouldShowAnyMeta = isSelected || _currentZoom >= 16.0;
    if (!shouldShowAnyMeta) return null;

    final parts = <String>[];
    if (estimate != null) {
      parts.add(_formatDurationCompact(estimate.durationText));
    }
    if (stop.entryFee > 0) {
      parts.add(
        formatPrice(
          stop.entryFee,
          currencyCode: tripCurrency,
          profileCurrencyCode: profileCurrency,
        ),
      );
    }
    if (parts.isEmpty) return null;
    // Keep delimiter stable so labels look consistent across markers.
    return parts.join('  ·  ');
  }

  Set<Marker> _buildMarkers(
    List<Stop> stops,
    Map<String, StopTravelEstimate> travelEstimates, {
    String tripCurrency = 'USD',
    String profileCurrency = 'USD',
  }) {
    _buildCustomMarkers(
      stops,
      travelEstimates,
      tripCurrency: tripCurrency,
      profileCurrency: profileCurrency,
    );

    return stops.map((stop) {
      final isSelected = stop.id == _selectedStop?.id;
      final showLabel = _shouldShowMarkerLabel(isSelected);
      final scale = _getMarkerScale(_currentZoom);
      final estimate = travelEstimates[stop.id];
      // Same currencies as _buildCustomMarkers, or paid stops' keys never
      // match and fall back to the default pin.
      final key = _markerCacheKey(
        stop,
        isSelected,
        estimate,
        scale,
        tripCurrency: tripCurrency,
        profileCurrency: profileCurrency,
      );
      final icon = _customMarkerIcons[key];

      return Marker(
        markerId: MarkerId(stop.id),
        position: LatLng(stop.lat, stop.lng),
        icon: showLabel
            ? (icon ?? BitmapDescriptor.defaultMarker)
            : BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
        zIndexInt: isSelected ? 2 : (stop.isSelected ? 1 : 0),
        alpha: stop.isSelected ? 1.0 : 0.5,
        onTap: () => setState(() => _selectedStop = stop),
      );
    }).toSet();
  }

  bool _shouldShowMarkerLabel(bool isSelected) {
    if (isSelected) return true;
    return _currentZoom >= 15.2;
  }

  String _markerCacheKey(
    Stop stop,
    bool isSelected,
    StopTravelEstimate? estimate,
    double scale, {
    String tripCurrency = 'USD',
    String profileCurrency = 'USD',
  }) {
    final subtitle =
        _buildMarkerSubtitle(
          stop,
          estimate,
          isSelected: isSelected,
          tripCurrency: tripCurrency,
          profileCurrency: profileCurrency,
        ) ??
        '';
    final etaBucket = estimate == null ? 0 : (estimate.durationMinutes ~/ 5);
    return '${stop.id}_${isSelected}_${subtitle.hashCode}_${etaBucket}_${stop.name.hashCode}_${(scale * 10).toInt()}';
  }

  double _getMarkerScale(double zoom) {
    if (zoom >= 15) return 1.0;
    if (zoom >= 13) return 0.8;
    if (zoom >= 11) return 0.6;
    return 0.45;
  }

  Set<Polyline> _buildPolylines(int selectedRouteIndex) {
    if (_directionsResult == null || !_directionsResult!.hasRoutes) {
      return {};
    }

    return _directionsResult!.routes.asMap().entries.map((entry) {
      final index = entry.key;
      final route = entry.value;
      final isSelected = index == selectedRouteIndex;

      return Polyline(
        polylineId: PolylineId('route_$index'),
        points: route.polylinePoints,
        color: _routeColors[index % _routeColors.length].withValues(
          alpha: isSelected ? 1.0 : 0.35,
        ),
        width: isSelected ? 5 : 3,
        patterns: isSelected ? [] : [PatternItem.dash(20), PatternItem.gap(10)],
      );
    }).toSet();
  }

  void _cycleMapType() {
    final current = ref.read(mapTypeProvider);
    final next = switch (current) {
      MapType.normal => MapType.satellite,
      MapType.satellite => MapType.terrain,
      _ => MapType.normal,
    };
    ref.read(mapTypeProvider.notifier).state = next;
  }

  IconData _mapTypeIcon(MapType type) {
    return switch (type) {
      MapType.satellite => Icons.satellite_alt,
      MapType.terrain => Icons.terrain,
      _ => Icons.map_outlined,
    };
  }

  Future<void> _fitBounds(List<Stop> stops, [Trip? trip]) async {
    if (_mapController == null) return;

    if (stops.isEmpty) {
      if (trip != null && trip.isSingleDestination) {
        final center = LatLng(trip.endLat, trip.endLng);
        // Approx conversion: 1 degree latitude = 111km
        final radiusDegrees = 30000 / 111000;
        final bounds = LatLngBounds(
          southwest: LatLng(
            center.latitude - radiusDegrees,
            center.longitude - radiusDegrees,
          ),
          northeast: LatLng(
            center.latitude + radiusDegrees,
            center.longitude + radiusDegrees,
          ),
        );
        _mapController!.animateCamera(CameraUpdate.newLatLngBounds(bounds, 40));
      }
      return;
    }

    if (stops.length == 1) {
      _mapController!.animateCamera(
        CameraUpdate.newLatLngZoom(
          LatLng(stops.first.lat, stops.first.lng),
          14,
        ),
      );
      return;
    }

    var south = stops.first.lat;
    var north = stops.first.lat;
    var west = stops.first.lng;
    var east = stops.first.lng;

    for (final stop in stops) {
      if (stop.lat < south) south = stop.lat;
      if (stop.lat > north) north = stop.lat;
      if (stop.lng < west) west = stop.lng;
      if (stop.lng > east) east = stop.lng;
    }

    final bounds = LatLngBounds(
      southwest: LatLng(south, west),
      northeast: LatLng(north, east),
    );

    _mapController!.animateCamera(CameraUpdate.newLatLngBounds(bounds, 40));
  }

  /// Schedule meal reminders for [trip] unless we've already done so for
  /// this trip in this screen lifetime. Skips trips with no start date, or
  /// that are already completed, so we don't fire alerts for old plans.
  void _maybeScheduleMeals(Trip trip) {
    if (_mealScheduledTripId == trip.id) return;
    if (trip.startedAt == null || trip.completedAt != null) return;

    _mealScheduledTripId = trip.id;
    // Defer until after the frame so permission dialogs don't collide with
    // the initial map paint / camera animation.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        await ensureNotificationPermission(context);
        if (!mounted) return;
        await NotificationService.instance.scheduleMealReminders(
          tripId: trip.id,
          startDate: trip.startedAt!,
          durationDays: trip.durationDays ?? 1,
        );
      } catch (e) {
        debugPrint('[MapViewScreen] meal scheduling failed: $e');
      }
    });
  }

  Future<void> _goToUserLocation() async {
    // The shared stream keeps _userLocation updated in the background.
    // If we don't have a fix yet, do a one-shot request as a fallback
    // so the button still feels responsive on first tap.
    if (_userLocation == null) {
      final service = ref.read(locationServiceProvider);
      try {
        final position = await service.getCurrentLocation();
        if (!mounted) return;
        final latLng = LatLng(position.latitude, position.longitude);
        setState(() {
          _userLocation = latLng;
          _locationBlocked = false;
          _maybeAdvanceEtaOrigin(latLng);
        });
      } catch (_) {
        // Couldn't get a fix. Work out whether it's a transient miss or a
        // hard block (services off / permanently denied) and, if blocked,
        // tell the user how to fix it.
        final blocked = await service.isLocationBlocked();
        if (!mounted) return;
        setState(() => _locationBlocked = blocked);
        if (blocked) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text(
                'Location is off. Enable it to start from your position.',
              ),
              action: SnackBarAction(
                label: 'Settings',
                onPressed: () => service.openAppSettings(),
              ),
            ),
          );
        }
        return;
      }
    }
    if (_userLocation != null && _mapController != null) {
      _mapController!.animateCamera(
        CameraUpdate.newLatLngZoom(_userLocation!, 15),
      );
    }
  }

  /// Adds the stop card's stop to the route or removes it.
  ///
  /// This and [_toggleStopFavorite] run from fire-and-forget taps, so they
  /// handle their own errors. The container outlives this State: a write
  /// that lands after the user left the map still refreshes the stop list
  /// that drive mode, trip detail and home read.
  Future<void> _toggleStopRoute(Stop stop) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final repo = ref.read(stopRepositoryProvider);
    final newSelected = !stop.isSelected;
    try {
      await repo.toggleStopSelection(stop.id, newSelected);
    } catch (e) {
      debugPrint('[MapViewScreen] route toggle for ${stop.id} failed: $e');
      if (mounted) {
        context.showErrorToast(
          newSelected
              ? "Couldn't add ${stop.name} to the route. Check your "
                  'connection and try again.'
              : "Couldn't remove ${stop.name} from the route. Check your "
                  'connection and try again.',
        );
      }
      return;
    }
    container.invalidate(tripStopsProvider(widget.tripId));
    if (!mounted) return;
    setState(() {
      // The card may show another stop (or none) by now.
      final current = _selectedStop;
      if (current != null && current.id == stop.id) {
        _selectedStop = current.copyWith(isSelected: newSelected);
      }
      _directionsResult = null;
      _optimizedRouteStops = null;
    });
  }

  Future<void> _toggleStopFavorite(Stop stop) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final repo = ref.read(stopRepositoryProvider);
    final newFavorite = !stop.isFavorite;
    try {
      await repo.toggleStopFavorite(stop.id, newFavorite);
    } catch (e) {
      debugPrint('[MapViewScreen] favorite toggle for ${stop.id} failed: $e');
      if (mounted) {
        context.showErrorToast(
          newFavorite
              ? "Couldn't save ${stop.name} as a favorite. Check your "
                  'connection and try again.'
              : "Couldn't remove ${stop.name} from favorites. Check your "
                  'connection and try again.',
        );
      }
      return;
    }
    container.invalidate(tripStopsProvider(widget.tripId));
    if (!mounted) return;
    final current = _selectedStop;
    if (current != null && current.id == stop.id) {
      setState(
        () => _selectedStop = current.copyWith(isFavorite: newFavorite),
      );
    }
  }

  Future<void> _fetchDirections(Trip trip, List<Stop> selectedStops) async {
    if (selectedStops.isEmpty) return;

    setState(() {
      _loadingDirections = true;
      _optimizedRouteStops = null;
    });

    late LatLng origin;
    late LatLng dest;
    var waypointStops = selectedStops.toList();
    var routeSelectedStops = selectedStops.toList();

    try {
      final service = ref.read(directionsServiceProvider);

      var useFirstStopAsOrigin = false;
      var useLastStopAsDestination = false;

      if (trip.isSingleDestination) {
        // Optimal loop: use custom origin if set, else GPS, else city center.
        final loopStart = _effectiveLoopOrigin(trip);
        origin = loopStart;
        dest = loopStart;
        useFirstStopAsOrigin = false;
        useLastStopAsDestination = false;

        final originStopIndex = waypointStops.indexWhere(
          (stop) => _isSamePoint(LatLng(stop.lat, stop.lng), loopStart),
        );
        if (originStopIndex >= 0) {
          final originStop = waypointStops.removeAt(originStopIndex);
          routeSelectedStops = [
            originStop,
            ...selectedStops.where((stop) => stop.id != originStop.id),
          ];
          useFirstStopAsOrigin = true;
        }
      } else {
        useFirstStopAsOrigin = trip.startLat == 0.0 && trip.startLng == 0.0;
        useLastStopAsDestination = trip.endLat == 0.0 && trip.endLng == 0.0;
        origin = useFirstStopAsOrigin
            ? LatLng(selectedStops.first.lat, selectedStops.first.lng)
            : LatLng(trip.startLat, trip.startLng);

        dest = useLastStopAsDestination
            ? LatLng(selectedStops.last.lat, selectedStops.last.lng)
            : LatLng(trip.endLat, trip.endLng);

        if (useFirstStopAsOrigin && waypointStops.isNotEmpty) {
          waypointStops = waypointStops.sublist(1);
        }
        if (useLastStopAsDestination && waypointStops.isNotEmpty) {
          waypointStops = waypointStops.sublist(0, waypointStops.length - 1);
        }
      }

      var waypoints = waypointStops.map((s) => LatLng(s.lat, s.lng)).toList();

      // Keep within max 25 limits by evenly sampling if over limit
      if (waypoints.length > 25) {
        final originalCount = waypoints.length;
        final step = waypoints.length / 25.0;
        final sampledIndexes = List.generate(25, (i) => (i * step).floor());
        waypoints = sampledIndexes.map((i) => waypoints[i]).toList();
        waypointStops = sampledIndexes.map((i) => waypointStops[i]).toList();
        if (mounted) {
          context.showInfoToast(
            'Showing 25 of $originalCount stops due to map limits. '
            'All stops are saved to your plan.',
          );
        }
      }

      final result = await service.getDirections(
        origin: origin,
        destination: dest,
        waypoints: waypoints,
      );
      if (!mounted) return;
      final optimizedStops = _optimizedStopsFromDirections(
        result,
        selectedStops: routeSelectedStops,
        waypointStops: waypointStops,
        useFirstStopAsOrigin: useFirstStopAsOrigin,
        useLastStopAsDestination: useLastStopAsDestination,
      );
      if (optimizedStops != null) {
        unawaited(_persistOptimizedStopOrder(optimizedStops));
      }

      setState(() {
        _directionsResult = result;
        _optimizedRouteStops = optimizedStops;
        _loadingDirections = false;
      });

      ref.read(selectedRouteIndexProvider.notifier).state = 0;
    } on ZeroResultsException {
      if (!mounted) return;
      setState(() => _loadingDirections = false);
      // Find which stop(s) have no road access with a few cached probes,
      // then name them in the error so the user knows exactly what to remove.
      if (waypointStops.isEmpty) {
        context.showErrorToast(
          'No road route between your start and destination.',
        );
        return;
      }
      final service = ref.read(directionsServiceProvider);
      final bad = await _findUnroutableStops(
        origin,
        dest,
        waypointStops,
        service,
      );
      if (!mounted) return;
      if (bad == null) {
        context.showErrorToast(
          'No road route between your start and destination.',
        );
      } else if (bad.isEmpty) {
        // Individual stops all routed — combination/order is the problem.
        context.showErrorToast(
          'No route connecting all stops in this order. '
          'Try removing a stop or changing the sequence.',
        );
      } else {
        final names = bad.map((s) => '"${s.name}"').join(', ');
        context.showErrorToast(
          'Can\'t find a road route via $names. '
          '${bad.length == 1 ? "It" : "They"} may be in a restricted or trail-only area. '
          'Try removing ${bad.length == 1 ? "it" : "them"} from your stops.',
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingDirections = false);
      final msg = e.toString().replaceFirst('Exception: ', '');
      context.showErrorToast(msg);
    }
  }

  /// After a ZERO_RESULTS for the whole route, finds the stop(s) with no road
  /// access by bisecting [stops] with cheap reachability probes
  /// ([DirectionsService.canRoute]: no optimisation, cached both ways, so a
  /// retry is free). One bad stop among 25 costs ~10 probes instead of 25,
  /// and the total is capped. Returns null when start → destination itself
  /// is unroutable, and an empty list when every half routes on its own.
  Future<List<Stop>?> _findUnroutableStops(
    LatLng origin,
    LatLng dest,
    List<Stop> stops,
    DirectionsService service,
  ) async {
    const maxProbes = 12;
    var probes = 0;
    final bad = <Stop>{};

    // true = routable, false = ZERO_RESULTS, null = unknown (cap / error).
    Future<bool?> probe(List<Stop> group) async {
      if (probes >= maxProbes) return null;
      probes++;
      try {
        return await service.canRoute(
          origin: origin,
          destination: dest,
          waypoints: [for (final s in group) LatLng(s.lat, s.lng)],
        );
      } catch (_) {
        return null; // other errors — don't blame these stops
      }
    }

    Future<void> bisect(List<Stop> group) async {
      if (group.length == 1) {
        bad.add(group.single);
        return;
      }
      final mid = group.length ~/ 2;
      final halves = [group.sublist(0, mid), group.sublist(mid)];
      final results = await Future.wait(halves.map(probe));
      await Future.wait([
        for (var i = 0; i < halves.length; i++)
          if (results[i] == false) bisect(halves[i]),
      ]);
    }

    if (!_isSamePoint(origin, dest) && await probe(const []) == false) {
      return null;
    }
    // The full set is already known to fail; split it straight away.
    await bisect(stops);
    return stops.where(bad.contains).toList();
  }

  List<Stop>? _optimizedStopsFromDirections(
    DirectionsResult result, {
    required List<Stop> selectedStops,
    required List<Stop> waypointStops,
    required bool useFirstStopAsOrigin,
    required bool useLastStopAsDestination,
  }) {
    if (!result.hasRoutes) return null;
    final order = result.routes.first.waypointOrder;
    if (order.isEmpty || waypointStops.isEmpty) return null;

    final optimized = <Stop>[];
    if (useFirstStopAsOrigin && selectedStops.isNotEmpty) {
      optimized.add(selectedStops.first);
    }
    for (final index in order) {
      if (index >= 0 && index < waypointStops.length) {
        optimized.add(waypointStops[index]);
      }
    }
    if (useLastStopAsDestination && selectedStops.length > 1) {
      optimized.add(selectedStops.last);
    }
    return optimized.length == selectedStops.length ? optimized : null;
  }

  LatLng _effectiveLoopOrigin(Trip trip) {
    return _loopOriginLatLng ??
        _userLocation ??
        LatLng(trip.endLat, trip.endLng);
  }

  /// Sets a fixed loop origin (city center or a saved place) and immediately
  /// re-routes from it so the picker selection takes visible effect.
  void _selectLoopOrigin(
    Trip trip,
    List<Stop> selectedStops,
    LatLng origin,
    String label,
  ) {
    setState(() {
      _loopOriginLatLng = origin;
      _loopOriginLabel = label;
      _directionsResult = null;
    });
    unawaited(_fetchDirections(trip, selectedStops));
  }

  /// Selects "My Location" as the loop origin. Fetches a GPS fix first (which
  /// surfaces the permission/enable prompt if blocked) so the route is built
  /// from the real position rather than the city-center fallback.
  Future<void> _selectMyLocationOrigin(
    Trip trip,
    List<Stop> selectedStops,
  ) async {
    setState(() {
      _loopOriginLatLng = null;
      _loopOriginLabel = 'My Location';
      _directionsResult = null;
    });
    if (_userLocation == null) {
      await _goToUserLocation();
    }
    if (!mounted) return;
    await _fetchDirections(trip, selectedStops);
  }

  String _effectiveLoopOriginLabel(Trip trip) {
    if (_loopOriginLatLng != null) return _loopOriginLabel;
    return _userLocation != null ? 'My Location' : trip.endLocationName;
  }

  bool _isSamePoint(LatLng a, LatLng b) {
    return (a.latitude - b.latitude).abs() < 0.00001 &&
        (a.longitude - b.longitude).abs() < 0.00001;
  }

  /// Saves the optimized order. Writes are serialized and a request that a
  /// newer "View Route" superseded is skipped, so overlapping taps can't
  /// interleave; an unchanged order isn't written at all.
  Future<void> _persistOptimizedStopOrder(List<Stop> optimizedStops) {
    final seq = ++_persistSeq;
    // The container outlives this State, so the write still lands (and
    // other screens refresh) if the user leaves the map meanwhile.
    final container = ProviderScope.containerOf(context, listen: false);
    return _persistQueue = _persistQueue.then((_) async {
      if (seq != _persistSeq) return;
      try {
        final repo = container.read(stopRepositoryProvider);
        final allStops = await repo.getStopsForTrip(widget.tripId);
        // Fresh rows only — a stop deleted meanwhile must not be written.
        final byId = {for (final stop in allStops) stop.id: stop};
        final optimized = [
          for (final stop in optimizedStops)
            if (byId[stop.id] != null) byId[stop.id]!,
        ];
        final selectedIds = {for (final stop in optimized) stop.id};
        final reordered = <Stop>[];
        var cursor = 0;
        for (final stop in allStops) {
          if (!selectedIds.contains(stop.id)) {
            reordered.add(stop);
            continue;
          }
          reordered.add(optimized[cursor]);
          cursor++;
        }
        var unchanged = true;
        for (var i = 0; i < reordered.length; i++) {
          if (reordered[i].id != allStops[i].id ||
              allStops[i].orderIndex != i) {
            unchanged = false;
            break;
          }
        }
        if (unchanged) return;
        await repo.reorderStops(widget.tripId, reordered);
        container.invalidate(tripStopsProvider(widget.tripId));
      } catch (e) {
        debugPrint('[MapViewScreen] saving optimized order failed: $e');
        if (mounted) {
          context.showErrorToast(
            "Couldn't save the optimized stop order. The route shown is "
            'still correct.',
          );
        }
      }
    });
  }

  /// Adds a Nearby place to the trip. Returns false (after telling the user)
  /// if it couldn't be saved, so the sheet can undo its "Added" state.
  Future<bool> _addPlaceAsStop(Map<String, dynamic> place) async {
    final geometry = place['geometry'] as Map<String, dynamic>?;
    final location = geometry?['location'] as Map<String, dynamic>?;
    final lat = (location?['lat'] as num?)?.toDouble();
    final lng = (location?['lng'] as num?)?.toDouble();
    final name = place['name'] as String? ?? 'Unknown';
    if (lat == null || lng == null) {
      context.showErrorToast("Couldn't add $name: its location is missing.");
      return false;
    }

    final container = ProviderScope.containerOf(context, listen: false);
    final repo = ref.read(stopRepositoryProvider);
    final placesService = ref.read(placesServiceProvider);
    try {
      final stopsResult =
          await ref.read(tripStopsProvider(widget.tripId).future);
      // max + 1, not count: deletions leave gaps, so the count can equal an
      // existing stop's index.
      final nextIndex =
          stopsResult.fold<int>(-1, (m, s) => math.max(m, s.orderIndex)) + 1;

      // Key-less canonical URLs (safe to store). The first one is the URL the
      // Nearby list showed, so it's already in the image cache. An OSM
      // place stores its Commons photo (no Google cost) and its `osm:` id.
      final isOsm = OsmPlaceMaps.isOsm(place);
      final osmImage = isOsm ? OsmPlaceMaps.imageUrl(place) : null;
      final photos = place['photos'] as List?;
      final photoUrls = <String>[?osmImage];
      if (photos != null && photoUrls.isEmpty) {
        for (final photo in photos.take(3)) {
          final photoRef = (photo as Map?)?['photo_reference'] as String?;
          if (photoRef != null) {
            photoUrls.add(
              placesService.getPlacePhotoUrl(photoReference: photoRef),
            );
          }
        }
      }

      final now = DateTime.now();
      final stop = Stop(
        id: '',
        tripId: widget.tripId,
        placeId: place['place_id'] as String?,
        name: name,
        lat: lat,
        lng: lng,
        category:
            isOsm ? OsmPlaceMaps.stopCategory(place) : _extractCategory(place),
        entryFee: 0,
        vibeTags: const [],
        isHiddenGem: false,
        isSelected: true,
        orderIndex: nextIndex,
        reviewCount: (place['user_ratings_total'] as num?)?.toInt(),
        averageRating: (place['rating'] as num?)?.toDouble(),
        openingHours: place['opening_hours'] as Map<String, dynamic>?,
        photoUrls: photoUrls,
        createdAt: now,
        updatedAt: now,
      );

      await repo.addStop(stop);
      Analytics.placeAdded(
        tripId: widget.tripId,
        source: 'discovery',
        placeName: stop.name,
        category: stop.category,
      );
      container.invalidate(tripStopsProvider(widget.tripId));

      if (mounted) {
        context.showSuccessToast('${stop.name} added to route');
      }
      return true;
    } catch (e) {
      debugPrint('[MapViewScreen] add place failed: $e');
      if (mounted) {
        context.showErrorToast(
          "Couldn't add $name. Check your connection and try again.",
        );
      }
      return false;
    }
  }

  String? _extractCategory(Map<String, dynamic> place) {
    final types = place['types'] as List?;
    if (types == null || types.isEmpty) return null;
    final typeSet = types.cast<String>().toSet();
    const mapping = {
      'hindu_temple': 'temple',
      'temple': 'temple',
      'church': 'temple',
      'mosque': 'temple',
      'place_of_worship': 'temple',
      'museum': 'museum',
      'restaurant': 'restaurant',
      'food': 'restaurant',
      'lodging': 'hotel',
      'gas_station': 'petrol_station',
      'park': 'park',
      'shopping_mall': 'market',
      'market': 'market',
      'natural_feature': 'viewpoint',
      'point_of_interest': 'viewpoint',
    };
    for (final entry in mapping.entries) {
      if (typeSet.contains(entry.key)) return entry.value;
    }
    return 'other';
  }

  /// Shows a compact bottom sheet letting the user pick the starting point
  /// for their single-destination loop route.
  void _showLoopOriginPicker(
    Trip trip,
    List<Stop> allStops,
    List<Stop> selectedStops,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final cityCenter = LatLng(trip.endLat, trip.endLng);

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        return Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.5,
          ),
          decoration: BoxDecoration(
            color: colorScheme.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Drag handle
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 4),
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colorScheme.onSurfaceVariant.withAlpha(100),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.trip_origin_rounded,
                      size: 20,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'Start your loop from',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  children: [
                    // Option 1: My Location
                    _OriginOptionTile(
                      icon: Icons.my_location_rounded,
                      iconColor: Colors.blue,
                      title: 'My Location',
                      subtitle: _userLocation != null
                          ? 'GPS available'
                          : _locationBlocked
                          ? 'Location off — tap to enable'
                          : 'Waiting for GPS fix…',
                      isSelected: _loopOriginLatLng == null,
                      onTap: () {
                        Navigator.pop(ctx);
                        unawaited(
                          _selectMyLocationOrigin(trip, selectedStops),
                        );
                      },
                    ),
                    // Option 2: City Center
                    _OriginOptionTile(
                      icon: Icons.location_city_rounded,
                      iconColor: Colors.deepPurple,
                      title: trip.endLocationName,
                      subtitle: 'City center',
                      isSelected: _loopOriginLatLng == cityCenter,
                      onTap: () {
                        Navigator.pop(ctx);
                        _selectLoopOrigin(
                          trip,
                          selectedStops,
                          cityCenter,
                          trip.endLocationName,
                        );
                      },
                    ),
                    // Option 3+: Saved stops
                    if (selectedStops.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(
                          left: 20,
                          top: 12,
                          bottom: 4,
                        ),
                        child: Text(
                          'OR START FROM A SAVED PLACE',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ),
                      ...selectedStops.map((stop) {
                        final stopLatLng = LatLng(stop.lat, stop.lng);
                        return _OriginOptionTile(
                          icon: Icons.place_rounded,
                          iconColor: colorScheme.tertiary,
                          title: stop.name,
                          subtitle: stop.category != null
                              ? stop.category![0].toUpperCase() +
                                    stop.category!.substring(1)
                              : 'Place',
                          isSelected: _loopOriginLatLng == stopLatLng,
                          onTap: () {
                            Navigator.pop(ctx);
                            _selectLoopOrigin(
                              trip,
                              selectedStops,
                              stopLatLng,
                              stop.name,
                            );
                          },
                        );
                      }),
                    ],
                  ],
                ),
              ),
              SizedBox(height: MediaQuery.of(ctx).padding.bottom + 8),
            ],
          ),
        );
      },
    );
  }

  Future<void> _startNavigation() async {
    if (_startingNavigation) return;
    final status =
        ref.read(tripDetailProvider(widget.tripId)).valueOrNull?.status;
    // Resuming an active (or finished) trip changes no status, so it needs
    // no network round-trip and works offline on the road.
    if (status != 'active' && status != 'completed') {
      setState(() => _startingNavigation = true);
      final bool ok;
      try {
        ok = await ref
            .read(tripPlanningProvider(widget.tripId).notifier)
            .updateTripStatus('active');
      } finally {
        if (mounted) {
          setState(() => _startingNavigation = false);
        } else {
          _startingNavigation = false;
        }
      }
      if (!mounted) return;
      if (!ok) {
        context.showErrorToast(
          "Couldn't start the trip. Check your connection and try again.",
        );
        return;
      }
    }
    final trip = ref.read(tripDetailProvider(widget.tripId)).valueOrNull;
    // 'fromMap' lets drive mode's "View map" pop back here instead of
    // stacking another map + drive screen on every round trip.
    if (trip != null && trip.isSingleDestination) {
      final origin = _effectiveLoopOrigin(trip);
      context.push(
        '/trip/${widget.tripId}/drive',
        extra: <String, dynamic>{
          'fromMap': true,
          'loopOriginLat': origin.latitude,
          'loopOriginLng': origin.longitude,
          'loopOriginLabel': _effectiveLoopOriginLabel(trip),
        },
      );
      return;
    }
    context.push(
      '/trip/${widget.tripId}/drive',
      extra: <String, dynamic>{'fromMap': true},
    );
  }

  /// Opens the Nearby sheet with its search centre fixed for the session
  /// (re-searching per GPS tick reset the list and billed a search per km):
  /// the user's position when they're on the trip — inside the bounding box
  /// of its stops / start / end padded by ~25 km, which also covers highway
  /// stretches between stops — otherwise the area the map is showing, so
  /// planning a Goa trip from Bengaluru doesn't list Bengaluru places.
  void _openNearbySheet(Trip trip, List<Stop> stops) {
    final tripPoints = <LatLng>[
      for (final s in stops) LatLng(s.lat, s.lng),
      if (trip.startLat != 0.0 || trip.startLng != 0.0)
        LatLng(trip.startLat, trip.startLng),
      if (trip.endLat != 0.0 || trip.endLng != 0.0)
        LatLng(trip.endLat, trip.endLng),
    ];
    final user = _userLocation;
    var useGps = false;
    if (user != null) {
      if (tripPoints.isEmpty) {
        useGps = true;
      } else {
        const padDeg = 0.25; // ~25 km
        final lats = tripPoints.map((p) => p.latitude);
        final lngs = tripPoints.map((p) => p.longitude);
        useGps = user.latitude >= lats.reduce(math.min) - padDeg &&
            user.latitude <= lats.reduce(math.max) + padDeg &&
            user.longitude >= lngs.reduce(math.min) - padDeg &&
            user.longitude <= lngs.reduce(math.max) + padDeg;
      }
    }
    final center = useGps
        ? user!
        : _cameraTarget ??
            (tripPoints.isNotEmpty
                ? tripPoints.first
                : user ?? const LatLng(20.5937, 78.9629));
    setState(() {
      _nearbyCenter = center;
      _nearbyCenterIsGps = useGps;
      _showNearbySheet = true;
      _selectedStop = null;
    });
  }

  Widget _buildDiscoverNearbyButton(Trip trip, List<Stop> stops) {
    final colorScheme = Theme.of(context).colorScheme;
    return OutlinedButton.icon(
      onPressed: () => _openNearbySheet(trip, stops),
      style: OutlinedButton.styleFrom(
        backgroundColor: colorScheme.surface,
        foregroundColor: colorScheme.onSurface,
        elevation: 3,
        shadowColor: Colors.black.withAlpha(60),
        side: BorderSide(color: colorScheme.outlineVariant),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      icon: const Icon(Icons.explore_rounded, size: 18),
      label: const Text('Nearby'),
    );
  }

  Widget _buildGetRouteButton(Trip trip, List<Stop> selectedStops) {
    return FilledButton.icon(
      onPressed: () => _fetchDirections(trip, selectedStops),
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      icon: const Icon(Icons.directions_rounded),
      label: const Text('View Route'),
    );
  }

  /// [routeStops] is in route order (the optimized order when available) —
  /// it is deliberately not re-sorted by the stale pre-optimization
  /// orderIndex.
  Widget _buildPrimaryNavigationButton(List<Stop> routeStops) {
    final colorScheme = Theme.of(context).colorScheme;
    final replanState = ref.watch(replanProvider(widget.tripId));
    final trip = ref.watch(tripDetailProvider(widget.tripId)).valueOrNull;
    final selected = routeStops.where((s) => s.isSelected).toList();
    // Uses the throttled local fix rather than watching the location
    // provider, which would rebuild the whole map on every GPS tick.
    final canReplan =
        _userLocation != null && trip != null && selected.isNotEmpty;

    Future<void> triggerReplan() async {
      final currentTrip = trip;
      if (currentTrip == null || _userLocation == null) return;
      // Until replan() runs, replanState.isLoading is still false, so a
      // second tap during the visit lookup would stack another dialog.
      if (_replanPrompting) return;
      _replanPrompting = true;
      try {
        await _confirmAndReplan(currentTrip, selected);
      } finally {
        _replanPrompting = false;
      }
    }

    final btnShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
    );

    return Row(
      children: [
        if (canReplan) ...[
          OutlinedButton.icon(
            onPressed: replanState.isLoading ? null : triggerReplan,
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              shape: btnShape,
            ),
            icon: replanState.isLoading
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Replan Route'),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: FilledButton.icon(
            onPressed: _startingNavigation ? null : _startNavigation,
            style: FilledButton.styleFrom(
              backgroundColor: colorScheme.primary,
              foregroundColor: colorScheme.onPrimary,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: btnShape,
              elevation: 2,
            ),
            icon: _startingNavigation
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colorScheme.onSurface.withAlpha(150),
                    ),
                  )
                : const Icon(Icons.navigation_rounded),
            label: const Text(
              'Start Driving',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
            ),
          ),
        ),
      ],
    );
  }

  /// The trip's own vehicle; the first saved one only when the trip has none
  /// or it can't be found (e.g. deleted since). Null when vehicles can't load.
  Future<Vehicle?> _tripVehicle(Trip trip) async {
    List<Vehicle> vehicles;
    try {
      vehicles = await ref.read(vehiclesProvider.future);
    } catch (e) {
      debugPrint('Replan: vehicles unavailable: $e');
      return null;
    }
    if (vehicles.isEmpty) return null;
    return vehicles.where((v) => v.id == trip.vehicleId).firstOrNull ??
        vehicles.first;
  }

  Future<void> _confirmAndReplan(Trip currentTrip, List<Stop> selected) async {
    final visitsRepo = ref.read(stopVisitsRepositoryProvider);
    final notifier = ref.read(replanProvider(widget.tripId).notifier);
    final vehicleFuture = _tripVehicle(currentTrip);

    // Remaining = stops not marked visited (drive mode / stop_visits), in
    // route order. Proximity alone can't tell what was visited: on a loop
    // from the hotel the nearest stop is usually the last one.
    final visited = await visitsRepo.loadVisited(
      widget.tripId,
      [for (final s in selected) s.id],
    );
    final vehicle = await vehicleFuture;
    if (!mounted) return;
    final remaining =
        selected.where((s) => !visited.contains(s.id)).toList();
    if (remaining.isEmpty) {
      context.showInfoToast('Every stop is already marked visited.');
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Replan from here?'),
        content: Text(
          'Your current plan will be replaced with a new one that starts '
          'from your location and covers the ${remaining.length} '
          "stop${remaining.length == 1 ? '' : 's'} you haven't marked "
          'visited.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Replan'),
          ),
        ],
      ),
    );
    final currentPos = _userLocation;
    if (confirmed != true || !mounted || currentPos == null) return;
    unawaited(
      notifier.replan(
        trip: currentTrip,
        remainingStops: remaining,
        currentPos: currentPos,
        vehicle: vehicle,
      ),
    );
  }
}

class _MapErrorBody extends StatelessWidget {
  const _MapErrorBody({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 48),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}

class _CircleButton extends StatelessWidget {
  const _CircleButton({required this.icon, required this.onPressed});

  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 4,
      shape: const CircleBorder(),
      color: colorScheme.surface,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Icon(icon, size: 22, color: colorScheme.onSurface),
        ),
      ),
    );
  }
}

/// Compact live-progress pill that sits under the map's top bar. Shows
/// "N of M" on the left, the next stop + distance, and a "Replan" button
/// that regenerates the AI itinerary from the user's current GPS position.
class _TripProgressChip extends ConsumerWidget {
  const _TripProgressChip({required this.tripId, required this.stops});

  final String tripId;
  final List<Stop> stops;

  /// [stopId] must be the stops-table UUID (journal_entries.stop_id is a
  /// UUID FK to stops.id) — never the Google place_id.
  Future<void> _addNoteForStop(BuildContext context, WidgetRef ref, String title, String stopId) async {
    final controller = TextEditingController();
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Add Note for $title',
              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
            const SizedBox(height: 16),
            TextField(
              onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
              controller: controller,
              autofocus: true,
              maxLines: 4,
              decoration: InputDecoration(
                hintText: 'What\'s happening here?',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                if (controller.text.trim().isNotEmpty) {
                  Navigator.pop(ctx, controller.text.trim());
                }
              },
              child: const Text('Save Note'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();

    if (result != null && result.isNotEmpty && context.mounted) {
      try {
        await ref.read(journalNotifierProvider.notifier).addNote(
              tripId: tripId,
              content: result,
              stopIdFuture: Future.value(stopId),
            );
        if (context.mounted) {
          context.showSuccessToast('Note added to journal');
        }
      } catch (e) {
        if (context.mounted) {
          context.showErrorToast('Could not save note: $e');
        }
      }
    }
  }

  Future<void> _takePhotoForStop(BuildContext context, WidgetRef ref, String stopId) async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt),
              title: const Text('Take Photo'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('Choose from Gallery'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );

    if (source == null) return;

    final picker = ImagePicker();
    final image = await picker.pickImage(
      source: source,
      maxWidth: 1920,
      maxHeight: 1920,
      imageQuality: 85,
      // Skips the photo-library metadata request on iOS. It does NOT strip
      // EXIF (image_picker_android ignores it and copies GPS tags into the
      // resized file): JournalRepository.uploadPhoto removes the metadata
      // before the photo goes to the public bucket.
      requestFullMetadata: false,
    );

    if (image == null || !context.mounted) return;
    // Read before the await (ref throws once this chip is gone), so the
    // upload still happens if the map closes while the photo is read.
    final journal = ref.read(journalNotifierProvider.notifier);

    try {
      final bytes = await image.readAsBytes();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final fileName = 'photo_$timestamp.jpg';

      await journal.addPhotoEntry(
            tripId: tripId,
            bytes: bytes,
            fileName: fileName,
            stopId: stopId,
          );

      if (context.mounted) {
        context.showSuccessToast('Photo added to journal');
      }
    } catch (e) {
      if (context.mounted) {
        context.showErrorToast('Failed to upload photo: $e');
      }
    }
  }

  void _showQuickActions(BuildContext context, WidgetRef ref, Stop? stop) {
    if (stop == null) return;
    
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.place_rounded, size: 16, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      stop.name,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.edit_note_rounded),
              title: const Text('Log Note'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _addNoteForStop(context, ref, stop.name, stop.id);
              },
            ),
            ListTile(
              leading: const Icon(Icons.add_a_photo_outlined),
              title: const Text('Add Photo'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _takePhotoForStop(context, ref, stop.id);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tripAsync = ref.watch(tripDetailProvider(tripId));
    final trip = tripAsync.valueOrNull;
    if (trip == null) return const SizedBox.shrink();

    final progress = ref.watch(
      tripProgressProvider((trip: trip, stops: stops)),
    );
    if (progress.totalStops == 0) return const SizedBox.shrink();

    // React to replan completion / errors with a snackbar.
    ref.listen(replanProvider(tripId), (_, next) {
      if (!context.mounted) return;
      if (next.completed) {
        context.showSuccessToast('Plan updated from your current position');
        ref.read(replanProvider(tripId).notifier).reset();
      } else if (next.hasError) {
        context.showErrorToast('Replan failed: ${next.error}');
        ref.read(replanProvider(tripId).notifier).reset();
      }
    });

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final nextStopText = progress.nextStop?.name ?? 'Trip complete';
    final distText = progress.distanceToNextKm != null
        ? _formatKmShort(progress.distanceToNextKm!)
        : null;

    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(16),
      color: colorScheme.surface,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _showQuickActions(context, ref, progress.nextStop),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.route_rounded, size: 16, color: colorScheme.primary),
                  const SizedBox(width: 6),
                  Text(
                    '${progress.visitedStops} of ${progress.totalStops}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '→ $nextStopText',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (distText != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      distText,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                  const SizedBox(width: 6),
                  Icon(Icons.expand_more_rounded, size: 16, color: colorScheme.onSurfaceVariant.withAlpha(150)),
                  const SizedBox(width: 2),
                  // Complete Trip — shown once all stops are visited.
                  if (progress.progressFraction >= 1.0 && trip.status == 'active')
                    GestureDetector(
                      onTap: () async {
                        final ok = await ref
                            .read(tripPlanningProvider(tripId).notifier)
                            .updateTripStatus('completed');
                        if (!context.mounted) return;
                        if (!ok) {
                          context.showErrorToast(
                            "Couldn't complete the trip. Check your "
                            'connection and try again.',
                          );
                          return;
                        }
                        context.go('/trip/$tripId/summary');
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.darkGreen,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.check_rounded,
                              size: 12,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              'Complete',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: progress.progressFraction,
                  minHeight: 4,
                  backgroundColor: colorScheme.surfaceContainerHighest,
                  valueColor: AlwaysStoppedAnimation<Color>(AppTheme.limeGreen),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatKmShort(double km) {
    if (km < 1) return '${(km * 1000).round()} m';
    if (km < 10) return '${km.toStringAsFixed(1)} km';
    return '${km.round()} km';
  }
}

/// A tile used in the loop-origin picker bottom sheet.
class _OriginOptionTile extends StatelessWidget {
  const _OriginOptionTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.isSelected,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 2),
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: iconColor.withAlpha(25),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, size: 18, color: iconColor),
      ),
      title: Text(
        title,
        style: theme.textTheme.bodyMedium?.copyWith(
          fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        subtitle,
        style: theme.textTheme.bodySmall?.copyWith(
          color: colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: isSelected
          ? Icon(
              Icons.check_circle_rounded,
              size: 20,
              color: colorScheme.primary,
            )
          : null,
      onTap: onTap,
    );
  }
}
