import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/features/map/data/directions_service.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';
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
  LatLng? _userLocation;
  DirectionsResult? _directionsResult;
  bool _loadingDirections = false;

  static const _defaultCenter = LatLng(12.9716, 77.5946);

  Map<String, BitmapDescriptor> _customMarkerIcons = {};
  bool _markersBuilding = false;

  static const _routeColors = [
    AppTheme.teal,
    AppTheme.terraCotta,
    AppTheme.mustard,
  ];

  @override
  void initState() {
    super.initState();
    _locateUser();
  }

  Future<void> _locateUser() async {
    try {
      final locationService = ref.read(locationServiceProvider);
      final position = await locationService.getCurrentLocation();
      setState(() {
        _userLocation = LatLng(position.latitude, position.longitude);
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _mapController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final stopsAsync = ref.watch(tripStopsProvider(widget.tripId));
    final mapType = ref.watch(mapTypeProvider);
    final showPriceTags = ref.watch(showPriceTagsProvider);
    final selectedRouteIndex = ref.watch(selectedRouteIndexProvider);

    return Scaffold(
      body: stopsAsync.when(
        data: (stops) => _buildMap(
            stops, mapType, showPriceTags, selectedRouteIndex),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 48),
                const SizedBox(height: 12),
                Text('Failed to load stops: $e',
                    textAlign: TextAlign.center),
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
    List<Stop> stops,
    MapType mapType,
    bool showPriceTags,
    int selectedRouteIndex,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final selectedStops = stops.where((s) => s.isSelected).toList();

    final markers = _buildMarkers(stops, showPriceTags);
    final polylines =
        _buildPolylines(selectedRouteIndex);

    final initialTarget =
        stops.isNotEmpty ? LatLng(stops.first.lat, stops.first.lng) : _userLocation ?? _defaultCenter;

    return Stack(
      children: [
        GoogleMap(
          onMapCreated: (controller) {
            _mapController = controller;
            if (stops.isNotEmpty) _fitBounds(stops);
          },
          initialCameraPosition: CameraPosition(
            target: initialTarget,
            zoom: 12,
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
        ),

        SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                _CircleButton(
                  icon: Icons.arrow_back,
                  onPressed: () => Navigator.of(context).pop(),
                ),
                const Spacer(),
                _CircleButton(
                  icon: _mapTypeIcon(mapType),
                  onPressed: _cycleMapType,
                ),
                const SizedBox(width: 8),
                _PriceToggle(
                  isOn: showPriceTags,
                  onToggle: () => ref
                      .read(showPriceTagsProvider.notifier)
                      .state = !showPriceTags,
                ),
              ],
            ),
          ),
        ),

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
                await ref.read(stopRepositoryProvider).toggleStopFavorite(stop.id, newFav);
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
        else ...[
          if (_directionsResult != null &&
              _directionsResult!.hasRoutes)
            Positioned(
              bottom: _showNearbySheet ? 340 : 20,
              left: 0,
              right: 0,
              child: RouteSummaryCard(
                routes: _directionsResult!.routes,
                selectedStops: selectedStops,
              ),
            ),

          Positioned(
            bottom: 80,
            left: 0,
            right: 0,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (!_showNearbySheet)
                      FilledButton.tonal(
                        onPressed: () =>
                            setState(() => _showNearbySheet = true),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.explore, size: 18),
                            SizedBox(width: 8),
                            Text('Discover Nearby'),
                          ],
                        ),
                      ),
                    if (selectedStops.length >= 2 && !_loadingDirections) ...[
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: () =>
                            _fetchDirections(selectedStops),
                        icon: const Icon(Icons.directions),
                        label: const Text('Get Route'),
                      ),
                    ],
                    if (_loadingDirections) ...[
                      const SizedBox(width: 8),
                      const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],

        if (_showNearbySheet)
          Positioned.fill(
            top: MediaQuery.of(context).size.height * 0.45,
            child: NearbyPlacesSheet(
              lat: _userLocation?.latitude ??
                  (stops.isNotEmpty ? stops.first.lat : _defaultCenter.latitude),
              lng: _userLocation?.longitude ??
                  (stops.isNotEmpty ? stops.first.lng : _defaultCenter.longitude),
              userLat: _userLocation?.latitude ?? _defaultCenter.latitude,
              userLng: _userLocation?.longitude ?? _defaultCenter.longitude,
              onAddPlace: _addPlaceAsStop,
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
                  onPressed: () =>
                      setState(() => _showNearbySheet = false),
                ),
              if (_showNearbySheet) const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'locate',
                backgroundColor: colorScheme.primaryContainer,
                foregroundColor: colorScheme.onPrimaryContainer,
                onPressed: _goToUserLocation,
                child: const Icon(Icons.my_location),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _buildCustomMarkers(List<Stop> stops, bool showPriceTags) async {
    if (_markersBuilding) return;
    _markersBuilding = true;

    final dpr = MediaQuery.of(context).devicePixelRatio;
    final newIcons = <String, BitmapDescriptor>{};

    for (final stop in stops) {
      final isSelected = stop.id == _selectedStop?.id;
      final key = '${stop.id}_${isSelected}_$showPriceTags';

      if (_customMarkerIcons.containsKey(key)) {
        newIcons[key] = _customMarkerIcons[key]!;
        continue;
      }

      if (showPriceTags && stop.entryFee > 0) {
        newIcons[key] = await CustomMarkerPainter.createPricePill(
          price: '₹${_formatPrice(stop.entryFee)}',
          isSelected: isSelected,
          devicePixelRatio: dpr,
        );
      } else {
        newIcons[key] = await CustomMarkerPainter.createCategoryPill(
          name: stop.name,
          category: stop.category,
          isSelected: isSelected,
          devicePixelRatio: dpr,
        );
      }
    }

    _customMarkerIcons = newIcons;
    _markersBuilding = false;
    if (mounted) setState(() {});
  }

  String _formatPrice(double price) {
    if (price >= 100000) return '${(price / 100000).toStringAsFixed(1)}L';
    if (price >= 1000) return '${(price / 1000).toStringAsFixed(price >= 10000 ? 0 : 1)}K';
    return price.toStringAsFixed(0);
  }

  Set<Marker> _buildMarkers(List<Stop> stops, bool showPriceTags) {
    _buildCustomMarkers(stops, showPriceTags);

    return stops.map((stop) {
      final isSelected = stop.id == _selectedStop?.id;
      final key = '${stop.id}_${isSelected}_$showPriceTags';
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
        color: _routeColors[index % _routeColors.length]
            .withValues(alpha: isSelected ? 1.0 : 0.35),
        width: isSelected ? 5 : 3,
        patterns: isSelected
            ? []
            : [PatternItem.dash(20), PatternItem.gap(10)],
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
            LatLng(stops.first.lat, stops.first.lng), 14),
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

    _mapController!.animateCamera(
      CameraUpdate.newLatLngBounds(bounds, 60),
    );
  }

  Future<void> _goToUserLocation() async {
    if (_userLocation != null && _mapController != null) {
      _mapController!.animateCamera(
        CameraUpdate.newLatLngZoom(_userLocation!, 15),
      );
      return;
    }
    await _locateUser();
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

  Future<void> _fetchDirections(List<Stop> selectedStops) async {
    if (selectedStops.length < 2) return;

    setState(() => _loadingDirections = true);

    try {
      final service = ref.read(directionsServiceProvider);
      final origin = LatLng(selectedStops.first.lat, selectedStops.first.lng);
      final dest = LatLng(selectedStops.last.lat, selectedStops.last.lng);

      List<LatLng>? waypoints;
      if (selectedStops.length > 2) {
        waypoints = selectedStops
            .sublist(1, selectedStops.length - 1)
            .map((s) => LatLng(s.lat, s.lng))
            .toList();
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to get directions: $e')),
        );
      }
    }
  }

  Future<void> _addPlaceAsStop(Map<String, dynamic> place) async {
    final geometry = place['geometry'] as Map<String, dynamic>?;
    final location = geometry?['location'] as Map<String, dynamic>?;
    if (location == null) return;

    final repo = ref.read(stopRepositoryProvider);
    final stopsResult =
        await ref.read(tripStopsProvider(widget.tripId).future);
    final nextIndex = stopsResult.length;

    final photos = place['photos'] as List?;
    final photoUrls = <String>[];
    if (photos != null) {
      final placesService = ref.read(placesServiceProvider);
      for (final photo in photos.take(3)) {
        final photoRef = (photo as Map<String, dynamic>)['photo_reference'] as String?;
        if (photoRef != null) {
          photoUrls.add(
              placesService.getPlacePhotoUrl(photoReference: photoRef));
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
      photoUrls: photoUrls,
      createdAt: now,
      updatedAt: now,
    );

    await repo.addStop(stop);
    ref.invalidate(tripStopsProvider(widget.tripId));

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${stop.name} added to route')),
      );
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
}

class _CircleButton extends StatelessWidget {
  const _CircleButton({
    required this.icon,
    required this.onPressed,
  });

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
  const _PriceToggle({
    required this.isOn,
    required this.onToggle,
  });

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
