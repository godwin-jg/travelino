import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/core/services/notification_service.dart';
import 'package:travelino/features/ai/presentation/providers/ai_providers.dart';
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
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/constants/map_styles.dart';
import 'package:travelino/core/providers/profile_currency_provider.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/shared/models/stop.dart';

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
  LatLng? _userLocation;
  DirectionsResult? _directionsResult;
  List<Stop>? _optimizedRouteStops;
  bool _loadingDirections = false;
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
  }

  @override
  void dispose() {
    _zoomDebounce?.cancel();
    _mapController?.dispose();
    _nearbySheetController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Keep local _userLocation in sync with the shared position stream.
    // Using ref.listen rather than watch so the rebuild only happens when
    // setState flips, keeping marker rebuild work off the GPS hot path.
    ref.listen(userPositionStreamProvider, (_, next) {
      next.whenData((position) {
        final latLng = LatLng(position.latitude, position.longitude);
        if (_userLocation != latLng && mounted) {
          setState(() => _userLocation = latLng);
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
        originLat: _userLocation?.latitude,
        originLng: _userLocation?.longitude,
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
            final travelEstimates = travelEstimatesAsync.valueOrNull ?? const <String, StopTravelEstimate>{};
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

    final markers = _buildMarkers(stops, travelEstimates, tripCurrency: tripCurrency, profileCurrency: profileCurrency);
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
                  if (mounted) _fitBounds(selectedStops);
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
            myLocationEnabled: true,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: false,
            compassEnabled: true,
            onTap: (_) => setState(() => _selectedStop = null),
            onCameraMove: (position) {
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
                            context.push('/trip/${widget.tripId}/plan'),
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
                    child: (selectedStops.length >= 2)
                        ? Row(
                            key: const ValueKey('with_route'),
                            children: [
                              _buildDiscoverNearbyButton(),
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
                                                  strokeWidth: 2.5),
                                            ),
                                          ),
                                        )
                                      : SizedBox(
                                          key: const ValueKey('route'),
                                          width: double.infinity,
                                          child: _buildGetRouteButton(
                                              trip, selectedStops),
                                        ),
                                ),
                              ),
                            ],
                          )
                        : SizedBox(
                            key: const ValueKey('only_nearby'),
                            width: double.infinity,
                            child: _buildDiscoverNearbyButton(),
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
                  child: (_directionsResult != null &&
                          _directionsResult!.hasRoutes)
                      ? RouteSummaryCard(
                          routes: _directionsResult!.routes,
                          selectedStops:
                              _optimizedRouteStops ?? selectedStops,
                          primaryAction:
                              _buildPrimaryNavigationButton(selectedStops),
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
                onToggleFavorite: () async {
                  final stop = _selectedStop!;
                  final newFav = !stop.isFavorite;
                  await ref
                      .read(stopRepositoryProvider)
                      .toggleStopFavorite(stop.id, newFav);
                  ref.invalidate(tripStopsProvider(widget.tripId));
                  if (mounted) {
                    setState(() {
                      _selectedStop = stop.copyWith(isFavorite: newFav);
                    });
                  }
                },
                onDismiss: () => setState(() => _selectedStop = null),
              ),
            ),

        // Meal banner before bottom sheets so SOS / Explore sheets are not
        // covered by the banner when it is visible.
        MealReminderBanner(
          bottomOffset: _selectedStop != null ? 240 : 96,
          onTap: () => setState(() {
            _showNearbySheet = true;
            _selectedStop = null;
          }),
        ),

        if (_showNearbySheet)
          Positioned.fill(
            child: NearbyPlacesSheet(
              lat: _userLocation?.latitude ?? (stops.isNotEmpty ? stops.first.lat : trip.startLat),
              lng: _userLocation?.longitude ?? (stops.isNotEmpty ? stops.first.lng : trip.startLng),
              userLat: _userLocation?.latitude ?? trip.startLat,
              userLng: _userLocation?.longitude ?? trip.startLng,
              onAddPlace: _addPlaceAsStop,
              controller: _nearbySheetController,
              onClose: () => setState(() {
                _showNearbySheet = false;
                _selectedStop = null;
              }),
            ),
          ),

        // ── Map control FABs — always visible, positioned above active sheet ──
        Builder(builder: (context) {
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
              if (stops.isNotEmpty)
                FloatingActionButton.small(
                  heroTag: 'fit_route',
                  backgroundColor: colorScheme.surface,
                  foregroundColor: colorScheme.onSurface,
                  elevation: 3,
                  onPressed: () => _fitBounds(
                      selectedStops.isNotEmpty ? selectedStops : stops),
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

          return Positioned(
            bottom: fabBottom,
            right: 16,
            child: child,
          );
        }),

      ],
    );
  }

  Future<void> _buildCustomMarkers(
    List<Stop> stops,
    Map<String, StopTravelEstimate> travelEstimates, {
    String tripCurrency = 'INR',
    String profileCurrency = 'INR',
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
    String tripCurrency = 'INR',
    String profileCurrency = 'INR',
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
      parts.add(formatPrice(stop.entryFee, currencyCode: tripCurrency, profileCurrencyCode: profileCurrency));
    }
    if (parts.isEmpty) return null;
    // Keep delimiter stable so labels look consistent across markers.
    return parts.join('  ·  ');
  }


  Set<Marker> _buildMarkers(
    List<Stop> stops,
    Map<String, StopTravelEstimate> travelEstimates, {
    String tripCurrency = 'INR',
    String profileCurrency = 'INR',
  }) {
    _buildCustomMarkers(stops, travelEstimates, tripCurrency: tripCurrency, profileCurrency: profileCurrency);

    return stops.map((stop) {
      final isSelected = stop.id == _selectedStop?.id;
      final showLabel = _shouldShowMarkerLabel(isSelected);
      final scale = _getMarkerScale(_currentZoom);
      final estimate = travelEstimates[stop.id];
      final key = _markerCacheKey(
        stop,
        isSelected,
        estimate,
        scale,
      );
      final icon = _customMarkerIcons[key];

      return Marker(
        markerId: MarkerId(stop.id),
        position: LatLng(stop.lat, stop.lng),
        icon: showLabel
            ? (icon ?? BitmapDescriptor.defaultMarker)
            : BitmapDescriptor.defaultMarkerWithHue(
                BitmapDescriptor.hueAzure,
              ),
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
    String tripCurrency = 'INR',
    String profileCurrency = 'INR',
  }) {
    final subtitle = _buildMarkerSubtitle(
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

  Future<void> _fitBounds(List<Stop> stops) async {
    if (stops.isEmpty || _mapController == null) return;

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
        await NotificationService.instance.requestPermissions();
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
      try {
        final service = ref.read(locationServiceProvider);
        final position = await service.getCurrentLocation();
        if (!mounted) return;
        setState(() {
          _userLocation = LatLng(position.latitude, position.longitude);
        });
      } catch (_) {
        return;
      }
    }
    if (_userLocation != null && _mapController != null) {
      _mapController!.animateCamera(
        CameraUpdate.newLatLngZoom(_userLocation!, 15),
      );
    }
  }

  Future<void> _toggleStopRoute(Stop stop) async {
    final repo = ref.read(stopRepositoryProvider);
    final newSelected = !stop.isSelected;
    await repo.toggleStopSelection(stop.id, newSelected);
    ref.invalidate(tripStopsProvider(widget.tripId));
    setState(() {
      _selectedStop = stop.copyWith(isSelected: newSelected);
      _directionsResult = null;
      _optimizedRouteStops = null;
    });
  }

  Future<void> _fetchDirections(Trip trip, List<Stop> selectedStops) async {
    if (selectedStops.isEmpty) return;

    setState(() {
      _loadingDirections = true;
      _optimizedRouteStops = null;
    });

    try {
      final service = ref.read(directionsServiceProvider);
      
      // If trip start coordinates are strictly 0.0, use the first stop as origin.
      final useFirstStopAsOrigin = trip.startLat == 0.0 && trip.startLng == 0.0;
      final useLastStopAsDestination = trip.endLat == 0.0 && trip.endLng == 0.0;
      final origin = useFirstStopAsOrigin
          ? LatLng(selectedStops.first.lat, selectedStops.first.lng)
          : LatLng(trip.startLat, trip.startLng);
          
      final dest = useLastStopAsDestination
          ? LatLng(selectedStops.last.lat, selectedStops.last.lng)
          : LatLng(trip.endLat, trip.endLng);
          
      var waypointStops = selectedStops.toList();
      if (useFirstStopAsOrigin && waypointStops.isNotEmpty) {
        waypointStops = waypointStops.sublist(1);
      }
      if (useLastStopAsDestination && waypointStops.isNotEmpty) {
        waypointStops = waypointStops.sublist(0, waypointStops.length - 1);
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
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Showing 25 of $originalCount stops due to map limits. '
                'All stops are saved to your plan.',
              ),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
            ),
          );
        }
      }

      final result = await service.getDirections(
        origin: origin,
        destination: dest,
        waypoints: waypoints,
      );
      final optimizedStops = _optimizedStopsFromDirections(
        result,
        selectedStops: selectedStops,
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
    } catch (e) {
      setState(() => _loadingDirections = false);
      if (mounted) {
        final msg = e.toString().replaceFirst('Exception: ', '');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(msg),
            behavior: SnackBarBehavior.floating,
            backgroundColor: Theme.of(context).colorScheme.error,
          )
        );
      }
    }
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

  Future<void> _persistOptimizedStopOrder(List<Stop> optimizedStops) async {
    try {
      final repo = ref.read(stopRepositoryProvider);
      final allStops = await repo.getStopsForTrip(widget.tripId);
      final optimizedById = {
        for (final stop in optimizedStops) stop.id: stop,
      };
      final selectedIds = optimizedById.keys.toSet();
      final reordered = <Stop>[];
      var cursor = 0;
      for (final stop in allStops) {
        if (!selectedIds.contains(stop.id)) {
          reordered.add(stop);
          continue;
        }
        reordered.add(optimizedStops[cursor]);
        cursor++;
      }
      await repo.reorderStops(widget.tripId, reordered);
      ref.invalidate(tripStopsProvider(widget.tripId));
    } catch (_) {
      // Non-fatal: the visible route still follows the optimized order.
    }
  }

  Future<void> _addPlaceAsStop(Map<String, dynamic> place) async {
    final geometry = place['geometry'] as Map<String, dynamic>?;
    final location = geometry?['location'] as Map<String, dynamic>?;
    if (location == null) return;

    final repo = ref.read(stopRepositoryProvider);
    final stopsResult = await ref.read(tripStopsProvider(widget.tripId).future);
    final nextIndex = stopsResult.length;

    final photos = place['photos'] as List?;
    final photoUrls = <String>[];
    if (photos != null) {
      final placesService = ref.read(placesServiceProvider);
      for (final photo in photos.take(3)) {
        final photoRef =
            (photo as Map<String, dynamic>)['photo_reference'] as String?;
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
      name: place['name'] as String? ?? 'Unknown',
      lat: (location['lat'] as num).toDouble(),
      lng: (location['lng'] as num).toDouble(),
      category: _extractCategory(place),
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
    ref.invalidate(tripStopsProvider(widget.tripId));

    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${stop.name} added to route')));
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

  void _startNavigation() {
    ref
        .read(tripPlanningProvider(widget.tripId).notifier)
        .updateTripStatus('active');
    context.push('/trip/${widget.tripId}/drive');
  }

  Widget _buildDiscoverNearbyButton() {
    final colorScheme = Theme.of(context).colorScheme;
    return OutlinedButton.icon(
      onPressed: () => setState(() {
        _showNearbySheet = true;
        _selectedStop = null;
      }),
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

  Widget _buildPrimaryNavigationButton(List<Stop> selectedStops) {
    final colorScheme = Theme.of(context).colorScheme;
    final replanState = ref.watch(replanProvider(widget.tripId));
    final userPos = ref.watch(userLocationProvider);
    final tripAsync = ref.watch(tripDetailProvider(widget.tripId));
    final trip = tripAsync.valueOrNull;

    final progress = trip != null
        ? ref.watch(tripProgressProvider((trip: trip, stops: selectedStops)))
        : null;
    final selected = selectedStops.where((s) => s.isSelected).toList()
      ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
    final remaining = progress?.nextStopIndex != null
        ? selected.sublist(progress!.nextStopIndex!)
        : <Stop>[];
    final canReplan = userPos != null && remaining.isNotEmpty;

    void triggerReplan() {
      if (!canReplan || trip == null) return;
      final vehiclesAsync = ref.read(vehiclesProvider);
      final vehicle = vehiclesAsync.valueOrNull?.isNotEmpty == true
          ? vehiclesAsync.value!.first
          : null;
      ref.read(replanProvider(widget.tripId).notifier).replan(
            trip: trip,
            remainingStops: remaining,
            currentPos: userPos,
            vehicle: vehicle,
          );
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
            onPressed: _startNavigation,
            style: FilledButton.styleFrom(
              backgroundColor: colorScheme.primary,
              foregroundColor: colorScheme.onPrimary,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: btnShape,
              elevation: 2,
            ),
            icon: const Icon(Icons.navigation_rounded),
            label: const Text(
              'Start Driving',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
            ),
          ),
        ),
      ],
    );
  }
}

class _MapErrorBody extends StatelessWidget {
  const _MapErrorBody({
    required this.message,
    required this.onRetry,
  });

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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tripAsync = ref.watch(tripDetailProvider(tripId));
    final trip = tripAsync.valueOrNull;
    if (trip == null) return const SizedBox.shrink();

    final progress =
        ref.watch(tripProgressProvider((trip: trip, stops: stops)));
    if (progress.totalStops == 0) return const SizedBox.shrink();

    // React to replan completion / errors with a snackbar.
    ref.listen(replanProvider(tripId), (_, next) {
      if (!context.mounted) return;
      if (next.completed) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Plan updated from your current position')),
        );
        ref.read(replanProvider(tripId).notifier).reset();
      } else if (next.hasError) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Replan failed: ${next.error}')),
        );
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
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.route_rounded,
                    size: 16, color: colorScheme.primary),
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
                const SizedBox(width: 8),
                // Complete Trip — shown once all stops are visited.
                if (progress.progressFraction >= 1.0 && trip.status == 'active')
                  GestureDetector(
                    onTap: () {
                      ref
                          .read(tripPlanningProvider(tripId).notifier)
                          .updateTripStatus('completed');
                      context.go('/trip/$tripId/summary');
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppTheme.darkGreen,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.check_rounded,
                              size: 12, color: Colors.white),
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
                valueColor: AlwaysStoppedAnimation<Color>(
                  AppTheme.limeGreen,
                ),
              ),
            ),
          ],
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
