import 'dart:math';
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/constants/map_styles.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/presentation/providers/route_discovery_providers.dart';
import 'package:travelino/features/ai/presentation/widgets/place_detail_sheet.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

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
  final _vibeSelections = <String>{};
  String _searchQuery = '';
  String? _activeCategory;

  static const _routeColors = [
    AppTheme.teal,
    AppTheme.terraCotta,
    AppTheme.mustard,
  ];

  static const _vibeOptions = [
    'Adventure',
    'Spiritual',
    'Scenic',
    'Foodie',
    'Budget',
    'Offbeat',
  ];

  static const _categoryIcons = <String, IconData>{
    'Temples & Worship': Icons.temple_hindu_rounded,
    'Museums': Icons.museum_rounded,
    'Parks & Gardens': Icons.park_rounded,
    'Nature & Waterfalls': Icons.landscape_rounded,
    'Attractions': Icons.attractions_rounded,
    'Points of Interest': Icons.explore_rounded,
    'Other Places': Icons.place_rounded,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startDiscovery());
  }

  @override
  void dispose() {
    PaintingBinding.instance.imageCache.clear();
    PlacesService.clearAllCaches();
    ref.read(selectedPlacesProvider.notifier).setPlaces([]);
    ref.read(routeDiscoveryProvider.notifier).clear();
    super.dispose();
  }

  void _startDiscovery() {
    ref.read(selectedPlacesProvider.notifier).setPlaces([]);
    ref.read(selectedRouteIndexProvider.notifier).state = 0;
    ref.read(routeDiscoveryProvider.notifier).discover(
          origin: LatLng(widget.trip.startLat, widget.trip.startLng),
          destination: LatLng(widget.trip.endLat, widget.trip.endLng),
          waypoints: widget.stops
              .where((s) => s.isSelected)
              .map((s) => LatLng(s.lat, s.lng))
              .toList(),
        );
  }

  List<DiscoveredPlace> _existingStopsAsPlaces() {
    return widget.stops
        .where((s) => s.isSelected)
        .map((s) => DiscoveredPlace(
              placeId: 'existing_${s.id}',
              name: s.name,
              lat: s.lat,
              lng: s.lng,
              category: s.category,
              rating: s.averageRating,
              userRatingsTotal: s.reviewCount,
              onRouteIndices: [0, 1, 2],
              distanceFromRouteKm: 0,
              isSelected: true,
            ))
        .toList();
  }

  Set<Polyline> _buildPolylines(RouteDiscoveryResult result, int selectedIdx) {
    return result.routes.map((route) {
      final isSelected = route.index == selectedIdx;
      return Polyline(
        polylineId: PolylineId('route_${route.index}'),
        points: route.polylinePoints,
        color: isSelected
            ? _routeColors[route.index % _routeColors.length]
            : _routeColors[route.index % _routeColors.length].withAlpha(80),
        width: isSelected ? 5 : 3,
        patterns:
            isSelected ? [] : [PatternItem.dash(10), PatternItem.gap(6)],
        zIndex: isSelected ? 2 : 1,
      );
    }).toSet();
  }

  Set<Marker> _buildMarkers(List<DiscoveredPlace> places) {
    return places
        .where((p) => p.isSelected)
        .map((p) => Marker(
              markerId: MarkerId(p.placeId),
              position: LatLng(p.lat, p.lng),
              icon: BitmapDescriptor.defaultMarkerWithHue(
                BitmapDescriptor.hueGreen,
              ),
              infoWindow: InfoWindow(title: p.name),
            ))
        .toSet();
  }

  int _estimateDays(List<DiscoveredPlace> places, RouteOption route) {
    final selectedCount = places.where((p) => p.isSelected).length;
    const avgStopMinutes = 45;
    final totalMinutes =
        route.durationMinutes + (selectedCount * avgStopMinutes);
    final totalHours = totalMinutes / 60.0;
    return (totalHours / 10).ceil().clamp(1, 30);
  }

  void _navigateToGenerator(
    RouteDiscoveryResult result,
    List<DiscoveredPlace> selectedPlaces,
    int selectedRouteIdx,
  ) {
    context.push(
      '/trip/${widget.trip.id}/generate',
      extra: {
        'trip': widget.trip,
        'stops': widget.stops,
        'vehicle': widget.vehicle,
        'discoveryResult': result,
        'selectedPlaces': selectedPlaces,
        'selectedRouteIndex': selectedRouteIdx,
        'vibeTags': _vibeSelections.toList(),
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final discoveryState = ref.watch(routeDiscoveryProvider);
    final selectedRouteIdx = ref.watch(selectedRouteIndexProvider);
    final places = ref.watch(selectedPlacesProvider);

    return Scaffold(
      body: discoveryState.when(
        loading: () => _LoadingView(
          trip: widget.trip,
          theme: theme,
          colorScheme: colorScheme,
          onCancel: () => context.pop(),
        ),
        error: (e, _) => _ErrorView(
          theme: theme,
          colorScheme: colorScheme,
          error: e.toString(),
          onRetry: _startDiscovery,
          onBack: () => context.pop(),
        ),
        data: (result) {
          if (result == null) {
            return const Center(child: CircularProgressIndicator());
          }

          if (places.isEmpty && result.places.isNotEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              final existingPlaces = _existingStopsAsPlaces();
              final combined = [...existingPlaces, ...result.places];
              ref.read(selectedPlacesProvider.notifier).setPlaces(combined);
            });
          }

          final displayPlaces = places.isNotEmpty ? places : result.places;
          final selectedCount =
              displayPlaces.where((p) => p.isSelected).length;
          final totalCount = displayPlaces
              .where((p) => p.onRouteIndices.contains(selectedRouteIdx))
              .length;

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
            ..sort((a, b) =>
                categoryCounts[b]!.compareTo(categoryCounts[a]!));

          // Sort filtered places by popularity
          filteredPlaces
              .sort((a, b) => b.popularityScore.compareTo(a.popularityScore));

          final selectedRoute = result.routes.isNotEmpty
              ? result.routes[
                  selectedRouteIdx.clamp(0, result.routes.length - 1)]
              : null;
          final estDays = selectedRoute != null
              ? _estimateDays(displayPlaces, selectedRoute)
              : 1;
          final exceedsTrip = widget.trip.durationDays != null &&
              estDays > widget.trip.durationDays!;

          final center = LatLng(
            (widget.trip.startLat + widget.trip.endLat) / 2,
            (widget.trip.startLng + widget.trip.endLng) / 2,
          );

          return Stack(
            children: [
              // Map
              GoogleMap(
                initialCameraPosition:
                    CameraPosition(target: center, zoom: 7),
                onMapCreated: (_) {},
                style: MapStyles.retroPaper,
                polylines: _buildPolylines(result, selectedRouteIdx),
                markers: _buildMarkers(displayPlaces),
                myLocationEnabled: true,
                myLocationButtonEnabled: false,
                zoomControlsEnabled: false,
                mapToolbarEnabled: false,
                padding: const EdgeInsets.only(bottom: 340),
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

              // Route selector pills (top-right)
              if (result.routes.length > 1)
                Positioned(
                  top: MediaQuery.of(context).padding.top + 8,
                  right: 12,
                  child: _RouteSelector(
                    routes: result.routes,
                    selectedIndex: selectedRouteIdx,
                    onSelected: (i) => ref
                        .read(selectedRouteIndexProvider.notifier)
                        .state = i,
                  ),
                ),

              // Bottom sheet
              DraggableScrollableSheet(
                initialChildSize: 0.45,
                minChildSize: 0.12,
                maxChildSize: 0.88,
                snap: true,
                snapSizes: const [0.12, 0.45, 0.88],
                builder: (context, scrollController) {
                  return Container(
                    decoration: BoxDecoration(
                      color: colorScheme.surface,
                      borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(24)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withAlpha(25),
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
                              padding: const EdgeInsets.only(top: 10, bottom: 4),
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
                            tripDays: widget.trip.durationDays,
                            route: selectedRoute,
                          ),
                        ),

                        // Search + Tourist/Local toggle
                        SliverToBoxAdapter(
                          child: Padding(
                            padding:
                                const EdgeInsets.fromLTRB(16, 8, 16, 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: SizedBox(
                                    height: 40,
                                    child: TextField(
                                      onChanged: (v) =>
                                          setState(() => _searchQuery = v),
                                      decoration: InputDecoration(
                                        hintText: 'Search places...',
                                        hintStyle:
                                            theme.textTheme.bodySmall?.copyWith(
                                          color: colorScheme.onSurfaceVariant
                                              .withAlpha(120),
                                        ),
                                        prefixIcon: Icon(
                                          Icons.search_rounded,
                                          size: 18,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                        filled: true,
                                        fillColor: colorScheme
                                            .surfaceContainerHighest
                                            .withAlpha(80),
                                        border: OutlineInputBorder(
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          borderSide: BorderSide.none,
                                        ),
                                        enabledBorder: OutlineInputBorder(
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          borderSide: BorderSide.none,
                                        ),
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                                horizontal: 12),
                                        isDense: true,
                                      ),
                                      style: theme.textTheme.bodySmall,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                _SpotToggle(
                                  isLocal: _showLocalSpots,
                                  onChanged: (v) =>
                                      setState(() => _showLocalSpots = v),
                                ),
                              ],
                            ),
                          ),
                        ),

                        // Category filter chips
                        SliverToBoxAdapter(
                          child: SizedBox(
                            height: 42,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 4),
                              itemCount: sortedCategoryNames.length + 1,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(width: 6),
                              itemBuilder: (context, i) {
                                if (i == 0) {
                                  final isActive = _activeCategory == null;
                                  return _CategoryChip(
                                    label: 'All',
                                    count: allOnRoute.length,
                                    icon: Icons.apps_rounded,
                                    isActive: isActive,
                                    onTap: () => setState(
                                        () => _activeCategory = null),
                                  );
                                }
                                final cat = sortedCategoryNames[i - 1];
                                final isActive = _activeCategory == cat;
                                return _CategoryChip(
                                  label: cat,
                                  count: categoryCounts[cat]!,
                                  icon: _categoryIcons[cat] ??
                                      Icons.place_rounded,
                                  isActive: isActive,
                                  onTap: () => setState(
                                      () => _activeCategory = isActive ? null : cat),
                                );
                              },
                            ),
                          ),
                        ),

                        // Places list
                        if (filteredPlaces.isEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: 48, horizontal: 32),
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
                                    style:
                                        theme.textTheme.bodyMedium?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Try a different route or filter',
                                    style:
                                        theme.textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onSurfaceVariant
                                          .withAlpha(120),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 4),
                            sliver: SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final place = filteredPlaces[index];
                                  return Padding(
                                    padding:
                                        const EdgeInsets.only(bottom: 8),
                                    child: _PlaceCard(
                                      place: place,
                                      onToggle: () => ref
                                          .read(selectedPlacesProvider
                                              .notifier)
                                          .togglePlace(place.placeId),
                                      onTap: () {
                                        showModalBottomSheet(
                                          context: context,
                                          isScrollControlled: true,
                                          backgroundColor:
                                              Colors.transparent,
                                          builder: (_) => PlaceDetailSheet(
                                              place: place),
                                        );
                                      },
                                    ),
                                  );
                                },
                                childCount: filteredPlaces.length,
                                addAutomaticKeepAlives: false,
                              ),
                            ),
                          ),

                        // Vibe tags
                        SliverToBoxAdapter(
                          child: Padding(
                            padding:
                                const EdgeInsets.fromLTRB(16, 12, 16, 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(Icons.auto_awesome_rounded,
                                        size: 14,
                                        color: colorScheme.primary),
                                    const SizedBox(width: 6),
                                    Text(
                                      'Trip Vibe',
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      'optional',
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                        color: colorScheme.onSurfaceVariant
                                            .withAlpha(120),
                                        fontStyle: FontStyle.italic,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: _vibeOptions.map((vibe) {
                                    final isVSelected =
                                        _vibeSelections.contains(vibe);
                                    return FilterChip(
                                      label: Text(
                                        vibe,
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                          color: isVSelected
                                              ? colorScheme.primary
                                              : colorScheme
                                                  .onSurfaceVariant,
                                          fontWeight: isVSelected
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                        ),
                                      ),
                                      selected: isVSelected,
                                      onSelected: (v) {
                                        setState(() {
                                          if (v) {
                                            _vibeSelections.add(vibe);
                                          } else {
                                            _vibeSelections.remove(vibe);
                                          }
                                        });
                                      },
                                      showCheckmark: false,
                                      visualDensity: VisualDensity.compact,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      side: BorderSide.none,
                                      backgroundColor: colorScheme.surfaceContainerHighest.withAlpha(120),
                                      selectedColor: colorScheme.primary.withAlpha(35),
                                      elevation: 0,
                                      shadowColor: Colors.transparent,
                                    );
                                  }).toList(),
                                ),
                              ],
                            ),
                          ),
                        ),

                        const SliverToBoxAdapter(
                            child: SizedBox(height: 100)),
                      ],
                    ),
                  );
                },
              ),

              // Bottom CTA
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ClipRect(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                    child: Container(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        12,
                        20,
                        MediaQuery.of(context).padding.bottom + 12,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.surface.withAlpha(230),
                        border: Border(
                          top: BorderSide(
                            color: colorScheme.outlineVariant.withAlpha(60),
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          // Summary column
                          Expanded(
                            child: Column(
                              crossAxisAlignment:
                                  CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '$selectedCount stop${selectedCount != 1 ? 's' : ''} selected',
                                  style: theme.textTheme.titleSmall
                                      ?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (selectedRoute != null)
                                  Text(
                                    '${selectedRoute.distance} · ~$estDays day${estDays > 1 ? 's' : ''}',
                                    style: theme.textTheme.bodySmall
                                        ?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          FilledButton.icon(
                            onPressed: selectedCount > 0
                                ? () {
                                    final selected = ref
                                        .read(selectedPlacesProvider
                                            .notifier)
                                        .selectedPlaces;
                                    _navigateToGenerator(
                                        result, selected, selectedRouteIdx);
                                  }
                                : null,
                            icon: const Icon(
                                Icons.auto_awesome_rounded,
                                size: 18),
                            label: const Text('Generate Plan'),
                          ),
                        ],
                      ),
                    ),
                  ),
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
// Loading view
// ---------------------------------------------------------------------------
class _LoadingView extends StatefulWidget {
  const _LoadingView({
    required this.trip,
    required this.theme,
    required this.colorScheme,
    required this.onCancel,
  });
  final Trip trip;
  final ThemeData theme;
  final ColorScheme colorScheme;
  final VoidCallback onCancel;

  @override
  State<_LoadingView> createState() => _LoadingViewState();
}

class _LoadingViewState extends State<_LoadingView>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulseController;
  int _messageIndex = 0;
  bool _showCancelOptions = false;
  int _estimatedSeconds = 10;
  int _secondsPassed = 0;
  
  final List<String> _engagingMessages = [
    'Plotting the perfect course...',
    'Finding hidden gems nearby...',
    'Searching for scenic spots...',
    'Locating popular temples & parks...',
    'Checking out local favorites...',
    'Calculating optimal paths...',
    'Almost there, sorting the best stops...',
  ];

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat(reverse: true);

    _calculateEstimation();
    _startMessageCycle();
  }

  void _calculateEstimation() {
    // Rough straight-line distance
    final p = 0.017453292519943295;
    final a = 0.5 -
        cos((widget.trip.endLat - widget.trip.startLat) * p) / 2 +
        cos(widget.trip.startLat * p) *
            cos(widget.trip.endLat * p) *
            (1 - cos((widget.trip.endLng - widget.trip.startLng) * p)) /
            2;
    final distanceKm = 12742 * asin(sqrt(a));

    // Base time + roughly 1 second per 50km
    setState(() {
      _estimatedSeconds = 3 + (distanceKm / 50).ceil();
      // Cap at reasonable maximums
      if (_estimatedSeconds > 60) _estimatedSeconds = 60;
    });
  }

  void _startMessageCycle() {
    Future.doWhile(() async {
      await Future.delayed(const Duration(seconds: 1));
      if (!mounted) return false;
      
      setState(() {
        _secondsPassed++;
        if (_secondsPassed % 3 == 0) {
          _messageIndex = (_messageIndex + 1) % _engagingMessages.length;
        }
        if (_secondsPassed > 5) {
          _showCancelOptions = true;
        }
      });
      return true;
    });
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: widget.colorScheme.surface,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        leading: _showCancelOptions
            ? IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: widget.onCancel,
              )
            : null,
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: _pulseController,
                builder: (context, child) {
                  return Transform.scale(
                    scale: 1.0 + (_pulseController.value * 0.1),
                    child: child,
                  );
                },
                child: Container(
                  width: 80,
                  height: 80,
                  decoration: BoxDecoration(
                    color: widget.colorScheme.primaryContainer.withAlpha(100),
                    shape: BoxShape.circle,
                  ),
                  child: Center(
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: CircularProgressIndicator(
                        color: widget.colorScheme.primary,
                        strokeWidth: 4,
                        strokeCap: StrokeCap.round,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 32),
              Text(
                'Discovering your route',
                style: widget.theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 500),
                child: Text(
                  _engagingMessages[_messageIndex],
                  key: ValueKey(_messageIndex),
                  style: widget.theme.textTheme.bodyMedium?.copyWith(
                    color: widget.colorScheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: 32),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: widget.colorScheme.surfaceContainerHighest.withAlpha(100),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.timer_outlined, 
                            size: 16, 
                            color: widget.colorScheme.primary),
                        const SizedBox(width: 8),
                        Text(
                          _secondsPassed < _estimatedSeconds
                              ? 'Estimated time: ~${_estimatedSeconds}s'
                              : 'Taking longer than usual...',
                          style: widget.theme.textTheme.labelMedium?.copyWith(
                            color: widget.colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    if (_secondsPassed > 0) ...[
                      const SizedBox(height: 12),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: (_secondsPassed / _estimatedSeconds).clamp(0.0, 0.95),
                          backgroundColor: widget.colorScheme.outlineVariant.withAlpha(50),
                          color: widget.colorScheme.primary,
                          minHeight: 4,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (_showCancelOptions) ...[
                const SizedBox(height: 32),
                TextButton.icon(
                  onPressed: widget.onCancel,
                  icon: const Icon(Icons.arrow_back_rounded, size: 18),
                  label: const Text('Go back & try later'),
                  style: TextButton.styleFrom(
                    foregroundColor: widget.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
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
  });
  final ThemeData theme;
  final ColorScheme colorScheme;
  final String error;
  final VoidCallback onRetry;
  final VoidCallback onBack;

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
            Icon(Icons.cloud_off_rounded,
                size: 56, color: colorScheme.error.withAlpha(180)),
            const SizedBox(height: 16),
            Text('Something went wrong',
                style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              error,
              style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant),
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Try Again'),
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

  static const _colors = [AppTheme.teal, AppTheme.terraCotta, AppTheme.mustard];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: colorScheme.surface.withAlpha(210),
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: colorScheme.shadow.withAlpha(25),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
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
                      horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: isActive ? color.withAlpha(50) : Colors.transparent,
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
                        width: 12,
                        height: 3,
                        decoration: BoxDecoration(
                          color: color,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        routes[i].distance,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 9,
                          fontWeight:
                              isActive ? FontWeight.w700 : FontWeight.w500,
                          color: isActive
                              ? color
                              : colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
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
              if (route != null)
                Flexible(
                  child: Text(
                    route!.summary.isNotEmpty
                        ? 'via ${route!.summary}'
                        : '',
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
                color: colorScheme.primary,
                bgColor: colorScheme.primaryContainer.withAlpha(80),
              ),
              _StatPill(
                icon: Icons.schedule_rounded,
                label: '~$estDays day${estDays > 1 ? 's' : ''}',
                color: colorScheme.primary,
                bgColor: colorScheme.primaryContainer.withAlpha(80),
              ),
              if (route != null)
                _StatPill(
                  icon: Icons.straighten_rounded,
                  label: route!.distance,
                  color: colorScheme.onSurfaceVariant,
                  bgColor:
                      colorScheme.surfaceContainerHighest.withAlpha(120),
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                  fontSize: 11,
                ),
          ),
        ],
      ),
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
    final colorScheme = theme.colorScheme;

    return Container(
      height: 40,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withAlpha(80),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ToggleTab(
            label: 'Tourist',
            icon: Icons.photo_camera_rounded,
            isActive: !isLocal,
            onTap: () => onChanged(false),
          ),
          _ToggleTab(
            label: 'Local',
            icon: Icons.explore_rounded,
            isActive: isLocal,
            onTap: () => onChanged(true),
          ),
        ],
      ),
    );
  }
}

class _ToggleTab extends StatelessWidget {
  const _ToggleTab({
    required this.label,
    required this.icon,
    required this.isActive,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool isActive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: isActive ? colorScheme.primary.withAlpha(30) : colorScheme.surfaceContainerHighest.withAlpha(100),
          borderRadius: BorderRadius.circular(10),
          boxShadow: isActive
              ? [
                  BoxShadow(
                    color: colorScheme.primary.withAlpha(35),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13,
              color: isActive
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant.withAlpha(140),
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                fontSize: 11,
                fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                color: isActive
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant.withAlpha(140),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Category filter chip (Google Maps-style)
// ---------------------------------------------------------------------------
class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    required this.label,
    required this.count,
    required this.icon,
    required this.isActive,
    required this.onTap,
  });

  final String label;
  final int count;
  final IconData icon;
  final bool isActive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isActive
              ? colorScheme.primary.withAlpha(30)
              : colorScheme.surfaceContainerHighest.withAlpha(80),
          borderRadius: BorderRadius.circular(20),
          boxShadow: isActive
              ? [
                  BoxShadow(
                    color: colorScheme.primary.withAlpha(40),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: isActive
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 5),
            Text(
              label == 'All' ? 'All' : _shortLabel(label),
              style: theme.textTheme.labelSmall?.copyWith(
                fontSize: 11,
                fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                color: isActive
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 4),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: isActive
                    ? colorScheme.primary.withAlpha(30)
                    : colorScheme.onSurfaceVariant.withAlpha(20),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '$count',
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: isActive
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _shortLabel(String full) {
    if (full.contains('&')) return full.split('&').first.trim();
    return full;
  }
}

// ---------------------------------------------------------------------------
// Place card — clean minimal design
// ---------------------------------------------------------------------------
class _PlaceCard extends StatelessWidget {
  const _PlaceCard({
    required this.place,
    required this.onToggle,
    required this.onTap,
  });

  final DiscoveredPlace place;
  final VoidCallback onToggle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final selected = place.isSelected;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: selected
              ? colorScheme.primaryContainer.withAlpha(30)
              : colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              // Photo with selection overlay
              Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      width: 64,
                      height: 64,
                      child: place.photoReference != null
                          ? CachedNetworkImage(
                              imageUrl: PlacesService().getPlacePhotoUrl(
                                photoReference: place.photoReference!,
                                maxWidth: 120,
                              ),
                              fit: BoxFit.cover,
                              memCacheWidth: 128,
                              memCacheHeight: 128,
                              placeholder: (_, __) => Container(
                                color: colorScheme.surfaceContainerHighest,
                              ),
                              errorWidget: (_, __, ___) =>
                                  _PhotoPlaceholder(colorScheme: colorScheme),
                            )
                          : _PhotoPlaceholder(colorScheme: colorScheme),
                    ),
                  ),
                  // Selected check on image
                  if (selected)
                    Positioned(
                      top: 4,
                      left: 4,
                      child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: colorScheme.primary,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.check_rounded,
                          size: 12,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),

              const SizedBox(width: 10),

              // Info
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // Name + must visit
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            place.name,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: colorScheme.onSurface,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (place.isMustVisit) ...[
                          const SizedBox(width: 5),
                          Icon(Icons.auto_awesome_rounded,
                              size: 12, color: AppTheme.mustard),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    // Rating + distance
                    Row(
                      children: [
                        if (place.rating != null) ...[
                          Icon(Icons.star_rounded,
                              size: 12,
                              color: const Color(0xFFFFC107)),
                          const SizedBox(width: 2),
                          Text(
                            place.rating!.toStringAsFixed(1),
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          if (place.userRatingsTotal != null) ...[
                            const SizedBox(width: 1),
                            Text(
                              '(${_formatCount(place.userRatingsTotal!)})',
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontSize: 9,
                                color: colorScheme.onSurfaceVariant
                                    .withAlpha(120),
                              ),
                            ),
                          ],
                          _dot(colorScheme),
                        ],
                        Text(
                          '${place.distanceFromRouteKm.toStringAsFixed(0)} km away',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10,
                            color:
                                colorScheme.onSurfaceVariant.withAlpha(160),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              // Toggle — minimal pill
              GestureDetector(
                onTap: onToggle,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 4, vertical: 8),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: selected
                          ? colorScheme.primary
                          : colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      selected ? 'Added' : 'Add',
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: selected
                            ? Colors.white
                            : colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dot(ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Container(
        width: 3,
        height: 3,
        decoration: BoxDecoration(
          color: cs.onSurfaceVariant.withAlpha(100),
          shape: BoxShape.circle,
        ),
      ),
    );
  }

  String _formatCount(int count) {
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}k';
    return count.toString();
  }
}

// ---------------------------------------------------------------------------
// Photo placeholder
// ---------------------------------------------------------------------------
class _PhotoPlaceholder extends StatelessWidget {
  const _PhotoPlaceholder({required this.colorScheme});
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: colorScheme.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.landscape_rounded,
          size: 22,
          color: colorScheme.onSurfaceVariant.withAlpha(60),
        ),
      ),
    );
  }
}
