import 'dart:math';
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:travelino/core/services/palette_cache_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/constants/map_styles.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/ui/ui.dart';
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
  String _searchQuery = '';
  String? _activeCategory;
  final _sheetController = DraggableScrollableController();
  GoogleMapController? _mapController;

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
    WidgetsBinding.instance.addPostFrameCallback((_) => _startDiscovery());
  }

  @override
  void dispose() {
    PaintingBinding.instance.imageCache.clear();
    PlacesService.clearAllCaches();
    ref.read(selectedPlacesProvider(widget.trip.id).notifier).setPlaces([]);
    ref.read(routeDiscoveryProvider(widget.trip.id).notifier).clear();
    _mapController?.dispose();
    super.dispose();
  }

  void _fitBounds(RouteDiscoveryResult result, int index) {
    if (_mapController == null || result.routes.isEmpty) return;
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

    if (n != null && s != null && e != null && w != null) {
      _mapController!.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: LatLng(s, w),
            northeast: LatLng(n, e),
          ),
          80,
        ),
      );
    }
  }

  void _startDiscovery() {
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
        );
  }

  List<DiscoveredPlace> _existingStopsAsPlaces() {
    // Waypoints the user already added on the previous screen are pre-selected
    // — they explicitly chose those. Discovered suggestions start deselected.
    return widget.stops
        .where((s) => s.isSelected)
        .map(
          (s) => DiscoveredPlace(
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
          ),
        )
        .toList();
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
      ),
    );
  }

  void _navigateToGenerator(
    RouteDiscoveryResult result,
    List<DiscoveredPlace> selectedPlaces,
    int selectedRouteIdx,
  ) {
    if (mounted) {
      context.push('/trip/${widget.trip.id}/generate', extra: {
        'trip': widget.trip,
        'stops': widget.stops,
        'vehicle': widget.vehicle,
        'discoveryResult': result,
        'selectedPlaces': selectedPlaces,
        'selectedRouteIndex': selectedRouteIdx,
        'vibeTags': widget.trip.vibeTags,
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final discoveryState = ref.watch(routeDiscoveryProvider(widget.trip.id));
    final selectedRouteIdx = ref.watch(selectedRouteIndexProvider(widget.trip.id));
    final places = ref.watch(selectedPlacesProvider(widget.trip.id));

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

          // Auto-zoom to route when data arrives or route changes
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _fitBounds(result, selectedRouteIdx);
          });

          if (places.isEmpty && result.places.isNotEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              final existingPlaces = _existingStopsAsPlaces();
              final combined = [...existingPlaces, ...result.places];
              ref.read(selectedPlacesProvider(widget.trip.id).notifier).setPlaces(combined);
            });
          }

          final displayPlaces = places.isNotEmpty ? places : result.places;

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
          final estDays = selectedRoute != null
              ? _estimateDays(displayPlaces, selectedRoute)
              : 1;
          final exceedsTrip =
              widget.trip.durationDays != null &&
              estDays > (widget.trip.durationDays ?? 0);

          final center = LatLng(
            (widget.trip.startLat + widget.trip.endLat) / 2,
            (widget.trip.startLng + widget.trip.endLng) / 2,
          );

          return Stack(
            children: [
              // Map
              RepaintBoundary(
                child: GoogleMap(
                  initialCameraPosition: CameraPosition(target: center, zoom: 7),
                  onMapCreated: (ctl) {
                    _mapController = ctl;
                    _fitBounds(result, selectedRouteIdx);
                  },
                  style: MapStyles.retroPaper,
                  polylines: _buildPolylines(result, selectedRouteIdx),
                  markers: _buildMarkers(displayPlaces, selectedRouteIdx),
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

              // Route selector pills (top-right)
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

              // Bottom sheet
              DraggableScrollableSheet(
                controller: _sheetController,
                initialChildSize: 0.45,
                minChildSize: 0.15,
                maxChildSize: 0.88,
                snap: true,
                snapSizes: const [0.15, 0.45, 0.88],
                builder: (context, scrollController) {
                  return Container(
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
                            tripDays: widget.trip.durationDays,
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
                                    'Try a different route or filter',
                                    style: theme.textTheme.bodySmall?.copyWith(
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

                        const SliverToBoxAdapter(child: SizedBox(height: 100)),
                      ],
                    ),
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
                              tripDays: widget.trip.durationDays!,
                              selectedCount: selected.length,
                              onProceed: () {
                                Navigator.of(context).pop();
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
    final a =
        0.5 -
        cos((widget.trip.endLat - widget.trip.startLat) * p) / 2 +
        cos(widget.trip.startLat * p) *
            cos(widget.trip.endLat * p) *
            (1 - cos((widget.trip.endLng - widget.trip.startLng) * p)) /
            2;
    final distanceKm = 12742 * asin(sqrt(a));

    // Estimate based on actual work: probes × search types × avg call time,
    // divided by concurrency cap. With smart pagination, avg call is ~1.2s
    // (dense probes paginate at ~2.8s, sparse skip page 2 at ~0.4s).
    // Formula: ceil(distKm/50) * 8 types * 1.2s / 5 concurrent ≈ probes * 1.9s
    final numProbes = (distanceKm / 50).ceil().clamp(1, 30);
    setState(() {
      _estimatedSeconds = (numProbes * 2 + 5).clamp(8, 90);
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
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: widget.colorScheme.surfaceContainerHighest.withAlpha(
                    100,
                  ),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.timer_outlined,
                          size: 16,
                          color: widget.colorScheme.primary,
                        ),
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
                          value: (_secondsPassed / _estimatedSeconds).clamp(
                            0.0,
                            0.95,
                          ),
                          backgroundColor: widget.colorScheme.outlineVariant
                              .withAlpha(50),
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
            Icon(
              Icons.cloud_off_rounded,
              size: 56,
              color: colorScheme.error.withAlpha(180),
            ),
            const SizedBox(height: 16),
            Text('Something went wrong', style: theme.textTheme.titleMedium),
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
class _CapacityWarningSheet extends StatelessWidget {
  const _CapacityWarningSheet({
    required this.estDays,
    required this.tripDays,
    required this.selectedCount,
    required this.onProceed,
  });

  final int estDays;
  final int tripDays;
  final int selectedCount;
  final VoidCallback onProceed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final overflowDays = estDays - tripDays;

    return Container(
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
          // Warning icon
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colorScheme.errorContainer.withAlpha(100),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.event_busy_rounded,
              color: colorScheme.error,
              size: 30,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Too many stops for $tripDays day${tripDays > 1 ? 's' : ''}',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 10),
          Text(
            'Your $selectedCount selected stops need ~$estDays days, but your trip is $tripDays day${tripDays > 1 ? 's' : ''} — that\'s $overflowDays day${overflowDays > 1 ? 's' : ''} over. The AI will try its best, but some stops may be rushed or skipped.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              height: 1.55,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          // Stat row
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: colorScheme.errorContainer.withAlpha(40),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: colorScheme.error.withAlpha(40),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _WarningStatItem(
                  label: 'Selected',
                  value: '$selectedCount stop${selectedCount > 1 ? 's' : ''}',
                ),
                Container(
                  width: 1,
                  height: 34,
                  color: colorScheme.outlineVariant,
                ),
                _WarningStatItem(
                  label: 'Needs',
                  value: '~$estDays day${estDays > 1 ? 's' : ''}',
                ),
                Container(
                  width: 1,
                  height: 34,
                  color: colorScheme.outlineVariant,
                ),
                _WarningStatItem(
                  label: 'Trip is',
                  value: '$tripDays day${tripDays > 1 ? 's' : ''}',
                  valueColor: colorScheme.error,
                ),
              ],
            ),
          ),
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
                  onPressed: onProceed,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    backgroundColor: colorScheme.error,
                    foregroundColor: colorScheme.onError,
                  ),
                  child: const Text('Generate Anyway'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WarningStatItem extends StatelessWidget {
  const _WarningStatItem({
    required this.label,
    required this.value,
    this.valueColor,
  });

  final String label;
  final String value;
  final Color? valueColor;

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
            color: valueColor ?? colorScheme.onSurface,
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
    if (oldWidget.place.photoReference != widget.place.photoReference) {
      _updatePalette();
    }
  }

  Future<void> _updatePalette() async {
    if (widget.place.photoReference == null) return;

    final imageUrl = PlacesService().getPlacePhotoUrl(
      photoReference: widget.place.photoReference!,
      maxWidth: 100, // Small for fast processing
    );

    try {
      final palette = await PaletteCacheService().getPalette(
        NetworkImage(imageUrl),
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
                      child: widget.place.photoReference != null
                          ? CachedNetworkImage(
                              imageUrl: PlacesService().getPlacePhotoUrl(
                                photoReference: widget.place.photoReference ?? '',
                                maxWidth: 600,
                              ),
                              fit: BoxFit.cover,
                              memCacheWidth: 600,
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
  });

  final int selectedCount;
  final String? routeLabel;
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
      child: Row(
        children: [
          // ── Left tap area: count + info ──
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onExpand,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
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
                                : Text.rich(
                                    key: const ValueKey('idle'),
                                    TextSpan(
                                      style: theme.textTheme.labelLarge?.copyWith(
                                        fontWeight: FontWeight.w600,
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                      children: [
                                        const TextSpan(text: 'Tap '),
                                        TextSpan(
                                          text: '+',
                                          style: TextStyle(
                                            color: colorScheme.primary,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                        const TextSpan(text: ' to add stops'),
                                      ],
                                    ),
                                  ),
                          ),
                          if (routeLabel != null)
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
                    Icon(
                      Icons.keyboard_arrow_down_rounded,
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
    );
  }
}

// ---------------------------------------------------------------------------
// Anime-style animated text for empty selection state
// ---------------------------------------------------------------------------
class _AnimeAwaitingText extends StatefulWidget {
  const _AnimeAwaitingText();
  @override
  State<_AnimeAwaitingText> createState() => _AnimeAwaitingTextState();
}

class _AnimeAwaitingTextState extends State<_AnimeAwaitingText>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1200))
      ..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final val = _controller.value;
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(
              'SELECT PLACES',
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w900,
                fontStyle: FontStyle.italic,
                letterSpacing: 1.2,
                color: Color.lerp(
                  colorScheme.onSurfaceVariant,
                  colorScheme.primary,
                  val,
                ),
                shadows: [
                  Shadow(
                    color: colorScheme.primary.withAlpha((val * 80).toInt()),
                    blurRadius: 8 * val,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
