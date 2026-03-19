import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/home/presentation/widgets/place_search_bar.dart';
import 'package:travelino/features/home/presentation/widgets/trip_card.dart';
import 'package:travelino/shared/widgets/compass_loading_indicator.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  String? _startName;
  String? _startPlaceId;
  double? _startLat;
  double? _startLng;

  String? _endName;
  String? _endPlaceId;
  double? _endLat;
  double? _endLng;

  List<({String name, String? placeId, double? lat, double? lng})> _waypoints =
      [];

  bool get _hasBothLocations => _startName != null && _endName != null;

  @override
  void initState() {
    super.initState();
    // Do not auto-fill start: show "From where?" so user can type or tap location icon
  }

  Future<void> _tryGetCurrentLocation() async {
    // Update UI immediately so "Current Location" appears right away
    if (mounted) {
      setState(() {
        _startName = 'Current Location';
        _startLat = null;
        _startLng = null;
      });
    }
    try {
      final locationService = ref.read(locationServiceProvider);
      final position = await locationService.getCurrentLocation();
      if (mounted) {
        setState(() {
          _startLat = position.latitude;
          _startLng = position.longitude;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _startName = null;
          _startLat = null;
          _startLng = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not get location. Enter a place manually.'),
          ),
        );
      }
    }
  }

  bool get _canPlanTrip =>
      _hasBothLocations &&
      (_startName != 'Current Location' ||
          (_startLat != null && _startLng != null));

  void _resetLocations() {
    setState(() {
      _startName = null;
      _startPlaceId = null;
      _startLat = null;
      _startLng = null;
      _endName = null;
      _endPlaceId = null;
      _endLat = null;
      _endLng = null;
      _waypoints = [];
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final recentTrips = ref.watch(recentTripsProvider);
    final placesService = ref.watch(placesServiceProvider);

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          // Minimal App Bar
          SliverAppBar(
            floating: true,
            snap: true,
            backgroundColor: colorScheme.surface,
            surfaceTintColor: Colors.transparent,
            title: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: colorScheme.secondary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.explore_rounded,
                    size: 18,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  'Travelino',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                  ),
                ),
              ],
            ),
            actions: [
              GestureDetector(
                onTap: () => context.push('/profile'),
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.person_rounded,
                    size: 20,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 16),
            ],
          ),

          // Hero Search Section
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Plan your next trip',
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Pick your start and destination to begin.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 20),
                  _SearchCard(
                    startName: _startName,
                    endName: _endName,
                    waypoints: _waypoints,
                    hasBothLocations: _hasBothLocations,
                    canPlanTrip: _canPlanTrip,
                    isStartResolvingLocation:
                        _startName == 'Current Location' &&
                        (_startLat == null || _startLng == null),
                    placesService: placesService,
                    onUseMyLocation: _tryGetCurrentLocation,
                    onStartSelected: (name, placeId, lat, lng) {
                      setState(() {
                        _startName = name;
                        _startPlaceId = placeId;
                        _startLat = lat;
                        _startLng = lng;
                      });
                    },
                    onEndSelected: (name, placeId, lat, lng) {
                      setState(() {
                        _endName = name;
                        _endPlaceId = placeId;
                        _endLat = lat;
                        _endLng = lng;
                      });
                    },
                    onClearStart: _resetLocations,
                    onClearEnd: () {
                      setState(() {
                        _endName = null;
                        _endPlaceId = null;
                        _endLat = null;
                        _endLng = null;
                        _waypoints = [];
                      });
                    },
                    onAddWaypoint: (name, placeId, lat, lng) {
                      setState(() {
                        _waypoints = [
                          ..._waypoints,
                          (name: name, placeId: placeId, lat: lat, lng: lng),
                        ];
                      });
                    },
                    onRemoveWaypoint: (index) {
                      setState(() {
                        _waypoints = [
                          ..._waypoints.sublist(0, index),
                          ..._waypoints.sublist(index + 1),
                        ];
                      });
                    },
                    onPlanTrip: () {
                      context.push(
                        '/trip/create',
                        extra: {
                          'startName': _startName,
                          'startPlaceId': _startPlaceId,
                          'startLat': _startLat,
                          'startLng': _startLng,
                          'endName': _endName,
                          'endPlaceId': _endPlaceId,
                          'endLat': _endLat,
                          'endLng': _endLng,
                          'waypoints': _waypoints
                              .map(
                                (w) => {
                                  'name': w.name,
                                  'placeId': w.placeId,
                                  'lat': w.lat,
                                  'lng': w.lng,
                                },
                              )
                              .toList(),
                        },
                      );
                    },
                  ),
                  const SizedBox(height: 32),
                ],
              ),
            ),
          ),

          // Places slideshow
          SliverToBoxAdapter(
            child: ref
                .watch(allTripPhotosProvider)
                .when(
                  data: (photos) {
                    if (photos.length < 2) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 24),
                      child: _PlacesSlideshow(photos: photos),
                    );
                  },
                  loading: () => const SizedBox.shrink(),
                  error: (_, __) => const SizedBox.shrink(),
                ),
          ),

          // Section Header
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Your Trips',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Past and upcoming adventures',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 16)),

          // Trip List
          recentTrips.when(
            data: (trips) {
              if (trips.isEmpty) {
                return SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(40),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 80,
                            height: 80,
                            decoration: BoxDecoration(
                              color: colorScheme.primary.withAlpha(30),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.luggage_outlined,
                              size: 36,
                              color: colorScheme.primary,
                            ),
                          ),
                          const SizedBox(height: 20),
                          Text(
                            'No adventures yet',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Enter a route above to\ndiscover stops and build your plan',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }

              return SliverPadding(
                padding: const EdgeInsets.only(bottom: 100),
                sliver: SliverList.builder(
                  itemCount: trips.length,
                  itemBuilder: (context, index) {
                    final trip = trips[index];
                    return TweenAnimationBuilder<double>(
                      key: ValueKey(trip.id),
                      tween: Tween(begin: 0, end: 1),
                      duration: Duration(milliseconds: 400 + (index.clamp(0, 6) * 80)),
                      curve: Curves.easeOutCubic,
                      builder: (context, value, child) {
                        return Opacity(
                          opacity: value,
                          child: Transform.translate(
                            offset: Offset(0, 24 * (1 - value)),
                            child: child,
                          ),
                        );
                      },
                      child: TripCard(
                        trip: trip,
                        onTap: () => context.push('/trip/${trip.id}'),
                      ),
                    );
                  },
                ),
              );
            },
            loading: () => const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CompassLoadingIndicator()),
            ),
            error: (err, _) => SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.cloud_off_rounded,
                      size: 48,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Couldn\'t load trips',
                      style: theme.textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: () => ref.invalidate(recentTripsProvider),
                      child: const Text('Try again'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SearchCard extends StatefulWidget {
  const _SearchCard({
    required this.startName,
    required this.endName,
    required this.waypoints,
    required this.hasBothLocations,
    required this.canPlanTrip,
    this.isStartResolvingLocation = false,
    required this.placesService,
    required this.onStartSelected,
    required this.onEndSelected,
    required this.onClearStart,
    required this.onClearEnd,
    required this.onAddWaypoint,
    required this.onRemoveWaypoint,
    required this.onPlanTrip,
    this.onUseMyLocation,
  });

  final String? startName;
  final String? endName;
  final List<({String name, String? placeId, double? lat, double? lng})>
  waypoints;
  final bool hasBothLocations;
  final bool canPlanTrip;
  final bool isStartResolvingLocation;
  final PlacesService placesService;
  final void Function(String, String, double?, double?) onStartSelected;
  final void Function(String, String, double?, double?) onEndSelected;
  final VoidCallback onClearStart;
  final VoidCallback onClearEnd;
  final void Function(String, String?, double?, double?) onAddWaypoint;
  final void Function(int) onRemoveWaypoint;
  final VoidCallback onPlanTrip;
  final VoidCallback? onUseMyLocation;

  @override
  State<_SearchCard> createState() => _SearchCardState();
}

class _SearchCardState extends State<_SearchCard> {
  bool _addingWaypoint = false;

  @override
  void didUpdateWidget(covariant _SearchCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final canKeepAdding = widget.hasBothLocations;
    if (!canKeepAdding && _addingWaypoint) {
      setState(() => _addingWaypoint = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasStart = widget.startName != null;
    final hasEnd = widget.endName != null;
    final canAddWaypoint = widget.hasBothLocations;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colorScheme.outlineVariant),
        boxShadow: [
          BoxShadow(
            color: colorScheme.shadow.withAlpha(10),
            blurRadius: 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 12),
          const _FieldLabel(icon: Icons.trip_origin_rounded, text: 'From'),
          const SizedBox(height: 6),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            child: hasStart
                ? _SelectedLocationTile(
                    key: const ValueKey('start_selected'),
                    icon: Icons.trip_origin_rounded,
                    iconColor: colorScheme.secondary,
                    label: widget.startName!,
                    onClear: widget.onClearStart,
                    trailing: widget.isStartResolvingLocation
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colorScheme.primary,
                            ),
                          )
                        : null,
                  )
                : PlaceSearchBar(
                    key: const ValueKey('start_search'),
                    placesService: widget.placesService,
                    hintText: 'Search start location',
                    showLocationButton: true,
                    onUseMyLocation: widget.onUseMyLocation,
                    onPlaceSelected: widget.onStartSelected,
                    flat: true,
                  ),
          ),
          const SizedBox(height: 12),
          const _FieldLabel(icon: Icons.flag_rounded, text: 'To'),
          const SizedBox(height: 6),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            child: !hasStart
                ? Container(
                    key: const ValueKey('end_disabled'),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.surfaceContainerHighest.withAlpha(70),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: colorScheme.outlineVariant.withAlpha(170),
                      ),
                    ),
                    child: Text(
                      'Select your start location first',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : hasEnd
                ? _SelectedLocationTile(
                    key: const ValueKey('end_selected'),
                    icon: Icons.flag_rounded,
                    iconColor: colorScheme.tertiary,
                    label: widget.endName!,
                    onClear: widget.onClearEnd,
                  )
                : PlaceSearchBar(
                    key: const ValueKey('end_search'),
                    placesService: widget.placesService,
                    hintText: 'Search destination',
                    onPlaceSelected: widget.onEndSelected,
                    flat: true,
                  ),
          ),
          if (widget.waypoints.isNotEmpty) ...[
            const SizedBox(height: 12),
            const _FieldLabel(icon: Icons.alt_route_rounded, text: 'Stops'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (int i = 0; i < widget.waypoints.length; i++)
                  InputChip(
                    label: Text(
                      widget.waypoints[i].name,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onDeleted: () => widget.onRemoveWaypoint(i),
                    deleteIcon: const Icon(Icons.close_rounded, size: 16),
                  ),
              ],
            ),
          ],
          if (canAddWaypoint) ...[
            const SizedBox(height: 12),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: _addingWaypoint
                  ? Column(
                      key: const ValueKey('waypoint_search'),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const _FieldLabel(
                          icon: Icons.add_road_rounded,
                          text: 'Add stop',
                        ),
                        const SizedBox(height: 6),
                        PlaceSearchBar(
                          placesService: widget.placesService,
                          hintText: 'Search a stop on your route',
                          onPlaceSelected: (name, placeId, lat, lng) {
                            widget.onAddWaypoint(name, placeId, lat, lng);
                            setState(() => _addingWaypoint = false);
                          },
                          flat: true,
                        ),
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: () =>
                                setState(() => _addingWaypoint = false),
                            child: const Text('Cancel'),
                          ),
                        ),
                      ],
                    )
                  : Align(
                      key: const ValueKey('waypoint_btn'),
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _addingWaypoint = true),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('Add stop'),
                      ),
                    ),
            ),
          ],
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            height: 50,
            child: FilledButton.icon(
              onPressed: widget.canPlanTrip ? widget.onPlanTrip : null,
              icon: const Icon(Icons.travel_explore_rounded, size: 20),
              label: const Text('Find Places on Route'),
            ),
          ),
        ],
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 16, color: colorScheme.onSurfaceVariant),
        const SizedBox(width: 6),
        Text(
          text,
          style: theme.textTheme.labelLarge?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _SelectedLocationTile extends StatelessWidget {
  const _SelectedLocationTile({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.onClear,
    this.trailing,
  });

  final IconData icon;
  final Color iconColor;
  final String label;
  final VoidCallback onClear;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withAlpha(80),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(180)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: iconColor),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (trailing != null) ...[trailing!, const SizedBox(width: 8)],
          IconButton(
            onPressed: onClear,
            icon: const Icon(Icons.close_rounded, size: 18),
            visualDensity: VisualDensity.compact,
            splashRadius: 18,
            color: colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Auto-scrolling places slideshow
// ---------------------------------------------------------------------------
class _PlacesSlideshow extends StatefulWidget {
  const _PlacesSlideshow({required this.photos});
  final List<PlacePhoto> photos;

  @override
  State<_PlacesSlideshow> createState() => _PlacesSlideshowState();
}

class _PlacesSlideshowState extends State<_PlacesSlideshow> {
  late final PageController _pageController;
  Timer? _autoScrollTimer;
  int _currentPage = 0;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(viewportFraction: 0.82);
    _startAutoScroll();
  }

  void _startAutoScroll() {
    _autoScrollTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted || widget.photos.isEmpty) return;
      _currentPage = (_currentPage + 1) % widget.photos.length;
      _pageController.animateToPage(
        _currentPage,
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _autoScrollTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              Icon(
                Icons.photo_library_rounded,
                size: 16,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Text(
                'Places You\'ve Discovered',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 180,
          child: PageView.builder(
            controller: _pageController,
            onPageChanged: (i) => setState(() => _currentPage = i),
            itemCount: widget.photos.length,
            itemBuilder: (context, index) {
              final photo = widget.photos[index];
              return AnimatedBuilder(
                animation: _pageController,
                photo: photo,
                index: index,
              );
            },
          ),
        ),
        const SizedBox(height: 10),
        // Dot indicators
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: List.generate(widget.photos.length.clamp(0, 8), (i) {
              final isActive =
                  i == _currentPage % widget.photos.length.clamp(1, 8);
              return AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                curve: Curves.easeOutCubic,
                width: isActive ? 18 : 6,
                height: 6,
                margin: const EdgeInsets.symmetric(horizontal: 2),
                decoration: BoxDecoration(
                  color: isActive
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant.withAlpha(50),
                  borderRadius: BorderRadius.circular(3),
                ),
              );
            }),
          ),
        ),
      ],
    );
  }
}

class AnimatedBuilder extends StatelessWidget {
  const AnimatedBuilder({
    super.key,
    required this.animation,
    required this.photo,
    required this.index,
  });

  final PageController animation;
  final PlacePhoto photo;
  final int index;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    double scale = 1.0;
    if (animation.position.haveDimensions) {
      final page = animation.page ?? 0.0;
      scale = (1 - (page - index).abs() * 0.12).clamp(0.88, 1.0);
    }

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: scale, end: scale),
      duration: const Duration(milliseconds: 200),
      builder: (context, value, child) {
        return Transform.scale(scale: value, child: child);
      },
      child: GestureDetector(
        onTap: () => context.push('/trip/${photo.tripId}'),
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: colorScheme.shadow.withAlpha(30),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Stack(
              fit: StackFit.expand,
              children: [
                CachedNetworkImage(
                  imageUrl: photo.url,
                  fit: BoxFit.cover,
                  placeholder: (_, __) => Container(
                    color: colorScheme.surfaceContainerHighest,
                    child: Center(
                      child: SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colorScheme.primary,
                        ),
                      ),
                    ),
                  ),
                  errorWidget: (_, __, ___) => Container(
                    color: colorScheme.surfaceContainerHighest,
                    child: Icon(
                      Icons.image_not_supported_rounded,
                      size: 32,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                // Bottom gradient with place name
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 28, 14, 12),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black.withAlpha(160),
                        ],
                      ),
                    ),
                    child: Text(
                      photo.placeName,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        shadows: [
                          Shadow(
                            color: Colors.black.withAlpha(100),
                            blurRadius: 6,
                          ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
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
