import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/constants/map_styles.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/presentation/providers/route_discovery_providers.dart';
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
  final _sheetController = DraggableScrollableController();

  static const _routeColors = [
    AppTheme.teal,
    AppTheme.terraCotta,
    AppTheme.mustard,
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startDiscovery());
  }

  void _startDiscovery() {
    ref.read(routeDiscoveryProvider.notifier).discover(
          origin: LatLng(widget.trip.startLat, widget.trip.startLng),
          destination: LatLng(widget.trip.endLat, widget.trip.endLng),
          waypoints: widget.stops
              .where((s) => s.isSelected)
              .map((s) => LatLng(s.lat, s.lng))
              .toList(),
        );
  }

  Set<Polyline> _buildPolylines(RouteDiscoveryResult result, int selectedIdx) {
    final polylines = <Polyline>{};
    for (final route in result.routes) {
      final isSelected = route.index == selectedIdx;
      polylines.add(Polyline(
        polylineId: PolylineId('route_${route.index}'),
        points: route.polylinePoints,
        color: isSelected
            ? _routeColors[route.index % _routeColors.length]
            : _routeColors[route.index % _routeColors.length].withAlpha(80),
        width: isSelected ? 5 : 3,
        patterns: isSelected ? [] : [PatternItem.dash(10), PatternItem.gap(6)],
        zIndex: isSelected ? 2 : 1,
      ));
    }
    return polylines;
  }

  Set<Marker> _buildMarkers(List<DiscoveredPlace> places) {
    return places.map((p) {
      return Marker(
        markerId: MarkerId(p.placeId),
        position: LatLng(p.lat, p.lng),
        icon: BitmapDescriptor.defaultMarkerWithHue(
          p.isSelected
              ? BitmapDescriptor.hueGreen
              : BitmapDescriptor.hueRed,
        ),
        alpha: p.isSelected ? 1.0 : 0.5,
        infoWindow: InfoWindow(title: p.name),
      );
    }).toSet();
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
        loading: () => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: colorScheme.primary),
              const SizedBox(height: 20),
              Text(
                'Discovering places along your route...',
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Finding routes & tourist spots',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant.withAlpha(160),
                ),
              ),
            ],
          ),
        ),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline_rounded, size: 56, color: colorScheme.error),
                const SizedBox(height: 16),
                Text('Failed to discover routes', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                Text(e.toString(), style: theme.textTheme.bodySmall, textAlign: TextAlign.center),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _startDiscovery,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        data: (result) {
          if (result == null) {
            return const Center(child: CircularProgressIndicator());
          }

          // Initialize places on first load
          if (places.isEmpty && result.places.isNotEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              ref.read(selectedPlacesProvider.notifier).setPlaces(result.places);
            });
          }

          final displayPlaces = places.isNotEmpty ? places : result.places;
          final selectedCount = displayPlaces.where((p) => p.isSelected).length;

          // Filter to show places on selected route first
          final sortedPlaces = [...displayPlaces]..sort((a, b) {
              final aOnRoute = a.onRouteIndices.contains(selectedRouteIdx);
              final bOnRoute = b.onRouteIndices.contains(selectedRouteIdx);
              if (aOnRoute && !bOnRoute) return -1;
              if (!aOnRoute && bOnRoute) return 1;
              if (a.isSelected && !b.isSelected) return -1;
              if (!a.isSelected && b.isSelected) return 1;
              return (b.rating ?? 0).compareTo(a.rating ?? 0);
            });

          final center = LatLng(
            (widget.trip.startLat + widget.trip.endLat) / 2,
            (widget.trip.startLng + widget.trip.endLng) / 2,
          );

          return Stack(
            children: [
              GoogleMap(
                initialCameraPosition: CameraPosition(target: center, zoom: 7),
                onMapCreated: (_) {},
                style: MapStyles.retroPaper,
                polylines: _buildPolylines(result, selectedRouteIdx),
                markers: _buildMarkers(displayPlaces),
                myLocationEnabled: true,
                myLocationButtonEnabled: false,
                zoomControlsEnabled: false,
                mapToolbarEnabled: false,
                padding: const EdgeInsets.only(bottom: 300),
              ),

              // Back button
              Positioned(
                top: MediaQuery.of(context).padding.top + 8,
                left: 12,
                child: CircleAvatar(
                  backgroundColor: colorScheme.surface,
                  child: IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, size: 20),
                    onPressed: () => context.pop(),
                  ),
                ),
              ),

              // Bottom sheet
              DraggableScrollableSheet(
                controller: _sheetController,
                initialChildSize: 0.42,
                minChildSize: 0.15,
                maxChildSize: 0.85,
                builder: (context, scrollController) {
                  return Container(
                    decoration: BoxDecoration(
                      color: colorScheme.surface,
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withAlpha(20),
                          blurRadius: 12,
                          offset: const Offset(0, -4),
                        ),
                      ],
                    ),
                    child: Column(
                      children: [
                        // Handle
                        Padding(
                          padding: const EdgeInsets.only(top: 10, bottom: 6),
                          child: Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: colorScheme.outlineVariant,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),

                        // Route chips
                        SizedBox(
                          height: 44,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            itemCount: result.routes.length,
                            separatorBuilder: (context, index) => const SizedBox(width: 8),
                            itemBuilder: (context, i) {
                              final route = result.routes[i];
                              final isActive = i == selectedRouteIdx;
                              final color = _routeColors[i % _routeColors.length];
                              return ChoiceChip(
                                selected: isActive,
                                selectedColor: color.withAlpha(30),
                                side: BorderSide(
                                  color: isActive ? color : colorScheme.outlineVariant,
                                ),
                                label: Text(
                                  '${route.summary.isNotEmpty ? route.summary : "Route ${i + 1}"} · ${route.distance} · ${route.duration}',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: isActive ? color : colorScheme.onSurfaceVariant,
                                    fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                                  ),
                                ),
                                onSelected: (_) {
                                  ref.read(selectedRouteIndexProvider.notifier).state = i;
                                },
                              );
                            },
                          ),
                        ),

                        // Places header
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                          child: Row(
                            children: [
                              Text(
                                'Tourist Places Along Route',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                '$selectedCount selected',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),

                        // Place list
                        Expanded(
                          child: ListView.builder(
                            controller: scrollController,
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                            itemCount: sortedPlaces.length,
                            itemBuilder: (context, index) {
                              final place = sortedPlaces[index];
                              final isOnSelectedRoute =
                                  place.onRouteIndices.contains(selectedRouteIdx);
                              return _PlaceListTile(
                                place: place,
                                isOnSelectedRoute: isOnSelectedRoute,
                                onToggle: () {
                                  ref
                                      .read(selectedPlacesProvider.notifier)
                                      .togglePlace(place.placeId);
                                },
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),

              // Bottom action bar
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: EdgeInsets.fromLTRB(
                    20, 12, 20, MediaQuery.of(context).padding.bottom + 12,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.surface,
                    border: Border(
                      top: BorderSide(color: colorScheme.outlineVariant.withAlpha(60)),
                    ),
                  ),
                  child: FilledButton.icon(
                    onPressed: selectedCount > 0
                        ? () {
                            final selected = ref
                                .read(selectedPlacesProvider.notifier)
                                .selectedPlaces;
                            _navigateToGenerator(result, selected, selectedRouteIdx);
                          }
                        : null,
                    icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                    label: Text(
                      selectedCount > 0
                          ? 'Generate Plan with $selectedCount stops'
                          : 'Select places to continue',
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

class _PlaceListTile extends StatelessWidget {
  const _PlaceListTile({
    required this.place,
    required this.isOnSelectedRoute,
    required this.onToggle,
  });

  final DiscoveredPlace place;
  final bool isOnSelectedRoute;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final opacity = isOnSelectedRoute ? 1.0 : 0.5;

    return Opacity(
      opacity: opacity,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: place.isSelected
              ? colorScheme.primaryContainer.withAlpha(40)
              : colorScheme.surfaceContainerLow,
          border: Border.all(
            color: place.isSelected
                ? colorScheme.primary.withAlpha(60)
                : colorScheme.outlineVariant.withAlpha(60),
          ),
        ),
        child: InkWell(
          onTap: onToggle,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                // Photo or icon
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    color: colorScheme.primaryContainer.withAlpha(80),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: place.photoReference != null
                      ? Image.network(
                          PlacesService().getPlacePhotoUrl(
                            photoReference: place.photoReference!,
                            maxWidth: 120,
                          ),
                          fit: BoxFit.cover,
                          errorBuilder: (ctx, err, stack) => Icon(
                            Icons.place_rounded,
                            color: colorScheme.primary,
                          ),
                        )
                      : Icon(
                          _categoryIcon(place.category),
                          color: colorScheme.primary,
                          size: 24,
                        ),
                ),
                const SizedBox(width: 12),

                // Info
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              place.name,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (place.isMustVisit)
                            Container(
                              margin: const EdgeInsets.only(left: 6),
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFF9800).withAlpha(20),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                'MUST VISIT',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontSize: 8,
                                  fontWeight: FontWeight.w800,
                                  color: const Color(0xFFFF9800),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          if (place.rating != null) ...[
                            Icon(Icons.star_rounded, size: 14, color: const Color(0xFFFFC107)),
                            const SizedBox(width: 2),
                            Text(
                              place.rating!.toStringAsFixed(1),
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (place.userRatingsTotal != null)
                              Text(
                                ' (${_formatCount(place.userRatingsTotal!)})',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant.withAlpha(160),
                                ),
                              ),
                            const SizedBox(width: 10),
                          ],
                          if (place.category != null)
                            Text(
                              place.category!,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          const Spacer(),
                          Text(
                            '${place.distanceFromRouteKm.toStringAsFixed(0)} km off route',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant.withAlpha(160),
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),

                // Checkbox
                Checkbox(
                  value: place.isSelected,
                  onChanged: (_) => onToggle(),
                  activeColor: colorScheme.primary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  IconData _categoryIcon(String? category) {
    switch (category) {
      case 'temple':
        return Icons.temple_hindu_rounded;
      case 'museum':
        return Icons.museum_rounded;
      case 'park':
        return Icons.park_rounded;
      case 'nature':
        return Icons.landscape_rounded;
      case 'attraction':
        return Icons.attractions_rounded;
      default:
        return Icons.place_rounded;
    }
  }

  String _formatCount(int count) {
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}k';
    return count.toString();
  }
}
