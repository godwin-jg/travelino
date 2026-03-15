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

  bool _pickingEnd = false;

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
        _pickingEnd = true;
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
          _pickingEnd = false;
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
      (_startName != 'Current Location' || (_startLat != null && _startLng != null));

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
      _pickingEnd = false;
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
                    _hasBothLocations
                        ? 'Ready to go!'
                        : _pickingEnd
                            ? 'And where to?'
                            : 'Where to next?',
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 20),
                  _SearchCard(
                    startName: _startName,
                    endName: _endName,
                    waypoints: _waypoints,
                    pickingEnd: _pickingEnd,
                    hasBothLocations: _hasBothLocations,
                    canPlanTrip: _canPlanTrip,
                    isStartResolvingLocation:
                        _startName == 'Current Location' &&
                        (_startLat == null || _startLng == null),
                    placesService: placesService,
                    onUseMyLocation: _tryGetCurrentLocation,
                    onStartSelected: (name, placeId, lat, lng) {
                      FocusScope.of(context).unfocus();
                      Future.delayed(const Duration(milliseconds: 150), () {
                        if (mounted) {
                          setState(() {
                            _startName = name;
                            _startPlaceId = placeId;
                            _startLat = lat;
                            _startLng = lng;
                            _pickingEnd = true;
                          });
                        }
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
                        _pickingEnd = true;
                      });
                    },
                    onAddWaypoint: (name, placeId, lat, lng) {
                      setState(() {
                        _waypoints = [
                          ..._waypoints,
                          (
                            name: name,
                            placeId: placeId,
                            lat: lat,
                            lng: lng,
                          ),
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
                              .map((w) => {
                                    'name': w.name,
                                    'placeId': w.placeId,
                                    'lat': w.lat,
                                    'lng': w.lng,
                                  })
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
            child: ref.watch(allTripPhotosProvider).when(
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
                            'No trips yet',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Search above to start\nplanning your adventure',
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

              final displayTrips = trips.take(3).toList();
              return SliverPadding(
                padding: const EdgeInsets.only(bottom: 100),
                sliver: SliverList.builder(
                  itemCount: displayTrips.length + (trips.length > 3 ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (index < displayTrips.length) {
                      final trip = displayTrips[index];
                      return TripCard(
                        trip: trip,
                        onTap: () => context.push('/trip/${trip.id}'),
                      );
                    }
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                      child: OutlinedButton(
                        onPressed: () {
                          // Show all trips inline by rebuilding with full list
                          // For now, this is handled by navigating or showing a dialog
                          showModalBottomSheet(
                            context: context,
                            isScrollControlled: true,
                            backgroundColor: Colors.transparent,
                            builder: (_) => DraggableScrollableSheet(
                              initialChildSize: 0.7,
                              minChildSize: 0.4,
                              maxChildSize: 0.9,
                              builder: (ctx, sc) => Container(
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.surface,
                                  borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                                ),
                                child: Column(
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(top: 10, bottom: 8),
                                      child: Container(width: 40, height: 4, decoration: BoxDecoration(color: colorScheme.outlineVariant, borderRadius: BorderRadius.circular(2))),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                                      child: Text('All Trips', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                                    ),
                                    Expanded(
                                      child: ListView.builder(
                                        controller: sc,
                                        itemCount: trips.length,
                                        itemBuilder: (ctx2, i) {
                                          final trip = trips[i];
                                          return TripCard(
                                            trip: trip,
                                            onTap: () {
                                              Navigator.of(ctx).pop();
                                              context.push('/trip/${trip.id}');
                                            },
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                        child: Text('View all ${trips.length} trips'),
                      ),
                    );
                  },
                ),
              );
            },
            loading: () => const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (err, _) => SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.cloud_off_rounded,
                        size: 48, color: colorScheme.onSurfaceVariant),
                    const SizedBox(height: 12),
                    Text('Couldn\'t load trips',
                        style: theme.textTheme.bodyLarge),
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
    required this.pickingEnd,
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
  final bool pickingEnd;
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
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: colorScheme.outlineVariant),
        boxShadow: [
          BoxShadow(
            color: colorScheme.shadow.withAlpha(8),
            blurRadius: 20,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOutCubic,
        alignment: Alignment.topCenter,
        child: Column(
          children: [
          // From field
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            layoutBuilder: (currentChild, previousChildren) => Stack(
              alignment: Alignment.topCenter,
              children: <Widget>[
                ...previousChildren,
                if (currentChild != null) currentChild,
              ],
            ),
            child: widget.startName != null
                ? _LocationRow(
                    key: const ValueKey('start_row'),
                    icon: Icons.circle_outlined,
                    iconColor: colorScheme.secondary,
                    label: widget.startName!,
                    onClear: widget.onClearStart,
                    trailing: widget.isStartResolvingLocation
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colorScheme.primary,
                            ),
                          )
                        : null,
                  )
                : (!widget.pickingEnd
                    ? Padding(
                        key: const ValueKey('start_search_padding'),
                        padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
                        child: PlaceSearchBar(
                          key: const ValueKey('start_search'),
                          placesService: widget.placesService,
                          hintText: 'From where?',
                          showLocationButton: true,
                          onUseMyLocation: widget.onUseMyLocation,
                          onPlaceSelected: widget.onStartSelected,
                          flat: true,
                        ),
                      )
                    : const SizedBox.shrink()),
          ),

          AnimatedSize(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeInOutCubic,
            child: widget.startName != null
                ? Column(
                    children: [
                      // Waypoints
                      for (int i = 0; i < widget.waypoints.length; i++) ...[
                        const _DotConnector(),
                        _LocationRow(
                          key: ValueKey('waypoint_$i'),
                          icon: Icons.circle,
                          iconSize: 6,
                          iconColor: colorScheme.primary.withAlpha(150),
                          label: widget.waypoints[i].name,
                          onClear: () => widget.onRemoveWaypoint(i),
                        ),
                      ],

                      // "+ Add stop" button or inline search
                      if (widget.hasBothLocations && widget.waypoints.length < 5) ...[
                        const _DotConnector(),
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          child: _addingWaypoint
                              ? Padding(
                                  key: const ValueKey('add_waypoint_search'),
                                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 0),
                                  child: PlaceSearchBar(
                                    key: const ValueKey('waypoint_search'),
                                    placesService: widget.placesService,
                                    hintText: 'Add a stop',
                                    flat: true,
                                    onPlaceSelected: (name, placeId, lat, lng) {
                                      widget.onAddWaypoint(name, placeId, lat, lng);
                                      setState(() => _addingWaypoint = false);
                                    },
                                  ),
                                )
                              : Padding(
                                  key: const ValueKey('add_waypoint_btn'),
                                  padding: const EdgeInsets.symmetric(horizontal: 12),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton.icon(
                                      onPressed: () =>
                                          setState(() => _addingWaypoint = true),
                                      icon: const Icon(Icons.add_rounded, size: 18),
                                      label: const Text('Add stop'),
                                      style: TextButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 12, vertical: 4),
                                        textStyle: theme.textTheme.bodyMedium,
                                        visualDensity: VisualDensity.compact,
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                      ],

                      const _DotConnector(),

                      // To field
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 300),
                        layoutBuilder: (currentChild, previousChildren) => Stack(
                          alignment: Alignment.topCenter,
                          children: <Widget>[
                            ...previousChildren,
                            if (currentChild != null) currentChild,
                          ],
                        ),
                        child: widget.endName != null
                            ? _LocationRow(
                                key: const ValueKey('end_row'),
                                icon: Icons.location_on_rounded,
                                iconColor: colorScheme.tertiary,
                                label: widget.endName!,
                                onClear: widget.onClearEnd,
                              )
                            : Padding(
                                key: const ValueKey('end_search_padding'),
                                padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
                                child: PlaceSearchBar(
                                  key: const ValueKey('end_search'),
                                  placesService: widget.placesService,
                                  hintText: 'Where to?',
                                  onPlaceSelected: widget.onEndSelected,
                                  flat: true,
                                ),
                              ),
                      ),
                    ],
                  )
                : const SizedBox.shrink(),
          ),

          // Plan Trip button
          AnimatedSize(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeInOutCubic,
            child: widget.hasBothLocations
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    child: SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
                        onPressed: widget.canPlanTrip ? widget.onPlanTrip : null,
                        icon: const Icon(Icons.route_rounded, size: 20),
                        label: const Text('Plan This Trip'),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    ),
    );
  }
}

class _DotConnector extends StatelessWidget {
  const _DotConnector();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            child: Column(
              children: List.generate(
                3,
                (_) => Container(
                  width: 2,
                  height: 4,
                  margin: const EdgeInsets.symmetric(vertical: 1),
                  decoration: BoxDecoration(
                    color: colorScheme.outlineVariant,
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LocationRow extends StatelessWidget {
  const _LocationRow({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.onClear,
    this.iconSize = 20,
    this.trailing,
  });

  final IconData icon;
  final Color iconColor;
  final String label;
  final VoidCallback onClear;
  final double iconSize;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          SizedBox(
            width: 20,
            child: Center(child: Icon(icon, size: iconSize, color: iconColor)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (trailing != null) ...[
            trailing!,
            const SizedBox(width: 8),
          ],
          GestureDetector(
            onTap: onClear,
            child: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.close_rounded,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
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
              Icon(Icons.photo_library_rounded, size: 16, color: colorScheme.primary),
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
            children: List.generate(
              widget.photos.length.clamp(0, 8),
              (i) {
                final isActive = i == _currentPage % widget.photos.length.clamp(1, 8);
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
              },
            ),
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
        return Transform.scale(
          scale: value,
          child: child,
        );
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
                    child: Icon(Icons.image_not_supported_rounded,
                        size: 32, color: colorScheme.onSurfaceVariant),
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
