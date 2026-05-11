import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:intl/intl.dart';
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
import 'package:travelino/features/map/presentation/widgets/emergency_stops_sheet.dart';
import 'package:travelino/features/map/presentation/widgets/nearby_places_sheet.dart';
import 'package:travelino/features/map/presentation/widgets/route_summary_card.dart';
import 'package:travelino/features/map/presentation/widgets/stop_info_card.dart';
import 'package:travelino/features/map/presentation/utils/custom_marker_painter.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/constants/map_styles.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/shared/models/stop.dart';

class MapViewScreen extends ConsumerStatefulWidget {
  const MapViewScreen({super.key, required this.tripId});

  final String tripId;

  @override
  ConsumerState<MapViewScreen> createState() => _MapViewScreenState();
}

class _MapViewScreenState extends ConsumerState<MapViewScreen> {
  GoogleMapController? _mapController;
  Stop? _selectedStop;
  bool _showNearbySheet = false;
  bool _showEmergencySheet = false;
  LatLng? _userLocation;
  DirectionsResult? _directionsResult;
  bool _loadingDirections = false;
  double _currentZoom = 14.5;
  int _lastBuiltZoomLevel = 14;

  static const _defaultCenter = LatLng(12.9716, 77.5946);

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
    _mapController?.dispose();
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
    final showPriceTags = ref.watch(showPriceTagsProvider);
    final selectedRouteIndex = ref.watch(selectedRouteIndexProvider);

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
            final selectedStops = stops.where((s) => s.isSelected).toList()..sort((a,b) => a.orderIndex.compareTo(b.orderIndex));
            final arrivalTimes = ref.watch(estimatedArrivalTimesProvider((
              trip: trip,
              stops: selectedStops,
              departureTime: trip.startedAt ?? DateTime.now(),
            )));
            final arrivalMap = <String, DateTime>{};
            for (var i = 0; i < selectedStops.length && i < arrivalTimes.length; i++) {
              arrivalMap[selectedStops[i].id] = arrivalTimes[i];
            }
            return _buildMap(
              trip,
              stops,
              mapType,
              showPriceTags,
              selectedRouteIndex,
              arrivalMap,
            );
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text('Failed to load trip: $e')),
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
                Text('Failed to load stops: $e', textAlign: TextAlign.center),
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
    bool showPriceTags,
    int selectedRouteIndex,
    Map<String, DateTime> arrivalMap,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final selectedStops = stops.where((s) => s.isSelected).toList()
      ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

    final markers = _buildMarkers(stops, showPriceTags, arrivalMap);
    final polylines = _buildPolylines(selectedRouteIndex);

    final initialTarget = stops.isNotEmpty
        ? LatLng(stops.first.lat, stops.first.lng)
        : _userLocation ?? _defaultCenter;

    return Stack(
      children: [
        RepaintBoundary(
          child: GoogleMap(
            onMapCreated: (controller) {
              _mapController = controller;
              // We start with the 'zoomed in' view from initialCameraPosition
              // Instead of immediately fitting bounds which can be too zoomed out.
            },
            initialCameraPosition: CameraPosition(
              target: initialTarget,
              zoom: 14.5, // Much more 'zoomed in' feel as requested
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
              final newZoom = position.zoom;
              final newZoomInt = newZoom.floor();
              if (newZoomInt != _lastBuiltZoomLevel && (newZoomInt >= 10 && newZoomInt <= 16)) {
                setState(() {
                  _currentZoom = newZoom;
                  _lastBuiltZoomLevel = newZoomInt;
                  // This will trigger a marker rebuild via _buildMarkers in build()
                });
              } else {
                _currentZoom = newZoom;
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
                    _SOSButton(
                      onPressed: () => setState(() {
                        _showEmergencySheet = !_showEmergencySheet;
                        if (_showEmergencySheet) _showNearbySheet = false;
                      }),
                    ),
                    const SizedBox(width: 8),
                    _CircleButton(
                      icon: _mapTypeIcon(mapType),
                      onPressed: _cycleMapType,
                    ),
                    const SizedBox(width: 8),
                    _PriceToggle(
                      isOn: showPriceTags,
                      onToggle: () =>
                          ref.read(showPriceTagsProvider.notifier).state =
                              !showPriceTags,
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

          if (!_showNearbySheet && !_showEmergencySheet) ...[
            if (_selectedStop != null)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: StopInfoCard(
                  stop: _selectedStop!,
                  isInRoute: _selectedStop!.isSelected,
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
              )
            else if (_directionsResult != null && _directionsResult!.hasRoutes)
              Positioned.fill(
                child: RouteSummaryCard(
                  routes: _directionsResult!.routes,
                  selectedStops: selectedStops,
                  primaryAction: _buildPrimaryNavigationButton(selectedStops),
                ),
              )
            else
              Positioned(
                bottom: 30,
                left: 16,
                right: 16,
                child: Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: _buildDiscoverNearbyButton(),
                    ),
                    if (selectedStops.length >= 2 && !_loadingDirections) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 3,
                        child: _buildGetRouteButton(trip, selectedStops),
                      ),
                    ],
                    if (_loadingDirections) ...[
                      const SizedBox(width: 12),
                      const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                    ],
                  ],
                ),
              ),
          ],

        if (_showNearbySheet)
          Positioned.fill(
            child: NearbyPlacesSheet(
              lat: _userLocation?.latitude ?? (stops.isNotEmpty ? stops.first.lat : _defaultCenter.latitude),
              lng: _userLocation?.longitude ?? (stops.isNotEmpty ? stops.first.lng : _defaultCenter.longitude),
              userLat: _userLocation?.latitude ?? _defaultCenter.latitude,
              userLng: _userLocation?.longitude ?? _defaultCenter.longitude,
              onAddPlace: _addPlaceAsStop,
            ),
          ),

        if (_showEmergencySheet)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: EmergencyStopsSheet(
              userLat: _userLocation?.latitude ?? (stops.isNotEmpty ? stops.first.lat : _defaultCenter.latitude),
              userLng: _userLocation?.longitude ?? (stops.isNotEmpty ? stops.first.lng : _defaultCenter.longitude),
              onAddPlace: _addPlaceAsStop,
              onClose: () => setState(() => _showEmergencySheet = false),
            ),
          ),

        Positioned(
          bottom: _selectedStop != null ? 280 : 140,
          right: 16,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_showNearbySheet)
                _CircleButton(
                  icon: Icons.close,
                  onPressed: () => setState(() => _showNearbySheet = false),
                ),
              if (_showEmergencySheet)
                _CircleButton(
                  icon: Icons.close,
                  onPressed: () => setState(() => _showEmergencySheet = false),
                ),
              if (_showNearbySheet) const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'locate',
                backgroundColor: colorScheme.primaryContainer,
                foregroundColor: colorScheme.onPrimaryContainer,
                onPressed: _goToUserLocation,
                child: const Icon(Icons.my_location),
              ),
              const SizedBox(height: 8),
              if (selectedStops.length >= 2)
                FloatingActionButton.small(
                  heroTag: 'fit_route',
                  backgroundColor: colorScheme.secondaryContainer,
                  foregroundColor: colorScheme.onSecondaryContainer,
                  onPressed: () => _fitBounds(selectedStops),
                  child: const Icon(Icons.zoom_out_map_rounded),
                ),
            ],
          ),
        ),

        // In-app meal banner — the Swiggy-style complement to scheduled
        // OS notifications. Sits above any route summary card / bottom
        // sheet so the reminder is visible while the user is using the map.
        MealReminderBanner(
          bottomOffset: _selectedStop != null ? 240 : 96,
          onTap: () => setState(() => _showNearbySheet = true),
        ),
      ],
    );
  }

  Future<void> _buildCustomMarkers(List<Stop> stops, bool showPriceTags, Map<String, DateTime> arrivalMap) async {
    final buildId = ++_markerBuildId;

    final dpr = MediaQuery.of(context).devicePixelRatio;
    final newIcons = <String, BitmapDescriptor>{};

    for (final stop in stops) {
      // Bail early if a newer build was kicked off while we were awaiting.
      if (buildId != _markerBuildId) return;

      final isSelected = stop.id == _selectedStop?.id;
      final arrivalTime = arrivalMap[stop.id];
      final scale = _getMarkerScale(_currentZoom);
      final key = _markerCacheKey(stop, isSelected, showPriceTags, arrivalTime, scale);

      if (_customMarkerIcons.containsKey(key)) {
        newIcons[key] = _customMarkerIcons[key]!;
        continue;
      }

      newIcons[key] = await CustomMarkerPainter.createCategoryPill(
        name: stop.name,
        category: stop.category,
        subtitle: scale < 0.7 ? null : _buildMarkerSubtitle(stop, showPriceTags, arrivalTime),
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

  String _formatPrice(double price) {
    if (price >= 100000) return '${(price / 100000).toStringAsFixed(1)}L';
    if (price >= 1000) {
      return '${(price / 1000).toStringAsFixed(price >= 10000 ? 0 : 1)}K';
    }
    return price.toStringAsFixed(0);
  }

  String? _buildMarkerSubtitle(Stop stop, bool showPriceTags, DateTime? arrivalTime) {
    final parts = <String>[];
    if (arrivalTime != null) {
      parts.add(DateFormat('h:mm a').format(arrivalTime));
    }
    if (showPriceTags && stop.entryFee > 0) {
      parts.add('₹${_formatPrice(stop.entryFee)}');
    }
    if (parts.isEmpty) return null;
    return parts.join('  ·  ');
  }


  Set<Marker> _buildMarkers(List<Stop> stops, bool showPriceTags, Map<String, DateTime> arrivalMap) {
    _buildCustomMarkers(stops, showPriceTags, arrivalMap);

    return stops.map((stop) {
      final isSelected = stop.id == _selectedStop?.id;
      final arrivalTime = arrivalMap[stop.id];
      final scale = _getMarkerScale(_currentZoom);
      final key = _markerCacheKey(stop, isSelected, showPriceTags, arrivalTime, scale);
      final icon = _customMarkerIcons[key];

      return Marker(
        markerId: MarkerId(stop.id),
        position: LatLng(stop.lat, stop.lng),
        icon: icon ?? BitmapDescriptor.defaultMarker,
        zIndexInt: isSelected ? 2 : (stop.isSelected ? 1 : 0),
        alpha: stop.isSelected ? 1.0 : 0.5,
        onTap: () => setState(() => _selectedStop = stop),
      );
    }).toSet();
  }

  String _markerCacheKey(Stop stop, bool isSelected, bool showPriceTags, DateTime? arrivalTime, double scale) {
    final subtitle = _buildMarkerSubtitle(stop, showPriceTags, arrivalTime) ?? '';
    return '${stop.id}_${isSelected}_${showPriceTags}_${subtitle.hashCode}_${stop.name.hashCode}_${(scale * 10).toInt()}';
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
    });
  }

  Future<void> _fetchDirections(Trip trip, List<Stop> selectedStops) async {
    if (selectedStops.isEmpty) return;

    setState(() => _loadingDirections = true);

    try {
      final service = ref.read(directionsServiceProvider);
      
      // If trip start coordinates are strictly 0.0, use the first stop as origin.
      final origin = (trip.startLat == 0.0 && trip.startLng == 0.0) 
          ? LatLng(selectedStops.first.lat, selectedStops.first.lng) 
          : LatLng(trip.startLat, trip.startLng);
          
      final dest = (trip.endLat == 0.0 && trip.endLng == 0.0)
          ? LatLng(selectedStops.last.lat, selectedStops.last.lng)
          : LatLng(trip.endLat, trip.endLng);
          
      var waypoints = selectedStops.map((s) => LatLng(s.lat, s.lng)).toList();
      
      // Keep within max 25 limits by evenly sampling if over limit
      if (waypoints.length > 25) {
        final step = waypoints.length / 25.0;
        waypoints = List.generate(25, (i) => waypoints[(i * step).floor()]);
      }

      final result = await service.getDirections(
        origin: origin,
        destination: dest,
        waypoints: waypoints,
      );

      setState(() {
        _directionsResult = result;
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
    return FilledButton.tonal(
      onPressed: () => setState(() {
        _showNearbySheet = true;
        _showEmergencySheet = false;
      }),
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      child: const Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.explore_rounded, size: 18),
          SizedBox(width: 8),
          Flexible(child: Text('Explore Nearby', overflow: TextOverflow.ellipsis)),
        ],
      ),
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
    return Row(
      children: [
        if (!_showNearbySheet)
          _CircleButton(
            icon: Icons.explore_rounded,
            onPressed: () => setState(() {
              _showNearbySheet = true;
              _showEmergencySheet = false;
            }),
          ),
        if (!_showNearbySheet) const SizedBox(width: 12),
        Expanded(
          child: FilledButton.icon(
            onPressed: _startNavigation,
            style: FilledButton.styleFrom(
              backgroundColor: colorScheme.primary,
              foregroundColor: colorScheme.onPrimary,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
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

class _PriceToggle extends StatelessWidget {
  const _PriceToggle({required this.isOn, required this.onToggle});

  final bool isOn;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 4,
      shape: const StadiumBorder(),
      color: isOn ? colorScheme.primaryContainer : colorScheme.surface,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onToggle,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.sell_outlined,
                size: 18,
                color: isOn
                    ? colorScheme.onPrimaryContainer
                    : colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 4),
              Text(
                '₹',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: isOn
                      ? colorScheme.onPrimaryContainer
                      : colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Red SOS button for emergency stops — visually distinct from the neutral
/// circle buttons so it stands out in driving conditions.
class _SOSButton extends StatelessWidget {
  const _SOSButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 4,
      shape: const CircleBorder(),
      color: const Color(0xFFB71C1C),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: const Padding(
          padding: EdgeInsets.all(10),
          child: Icon(Icons.sos_rounded, size: 22, color: Colors.white),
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

    final replanState = ref.watch(replanProvider(tripId));
    final userPos = ref.watch(userLocationProvider);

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

    // Remaining unvisited stops — the ones Gemini should plan around.
    final selected = stops.where((s) => s.isSelected).toList()
      ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
    final remaining = progress.nextStopIndex != null
        ? selected.sublist(progress.nextStopIndex!)
        : <Stop>[];

    void triggerReplan() {
      if (userPos == null || remaining.isEmpty) return;
      final vehiclesAsync = ref.read(vehiclesProvider);
      final vehicle = vehiclesAsync.valueOrNull?.isNotEmpty == true
          ? vehiclesAsync.value!.first
          : null;
      ref.read(replanProvider(tripId).notifier).replan(
            trip: trip,
            remainingStops: remaining,
            currentPos: userPos,
            vehicle: vehicle,
          );
    }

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
                  )
                // Replan button — hidden when no GPS fix or nothing remaining.
                else if (remaining.isNotEmpty && userPos != null)
                  replanState.isLoading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : GestureDetector(
                          onTap: triggerReplan,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: AppTheme.darkGreen.withAlpha(20),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: AppTheme.darkGreen.withAlpha(60),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.refresh_rounded,
                                    size: 12, color: AppTheme.darkGreen),
                                const SizedBox(width: 3),
                                Text(
                                  'Replan',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: AppTheme.darkGreen,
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
