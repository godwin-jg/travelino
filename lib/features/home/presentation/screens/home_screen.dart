import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/services/home_image_cache_manager.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/core/services/notification_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/unsplash_service.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/onboarding/presentation/screens/onboarding_screen.dart';
import 'package:travelino/features/home/presentation/widgets/place_search_bar.dart';
import 'package:travelino/features/home/presentation/widgets/journal_memories_carousel.dart';
import 'package:travelino/features/home/presentation/widgets/unsplash_attribution.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/features/plans/presentation/widgets/plan_template_carousel.dart';
import 'package:travelino/features/plans/presentation/widgets/plan_teaser_carousel.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';

/// Human-friendly distance formatter — "820 m" for short hops, "12.4 km"
/// for road distances, "45 km" once we round to the nearest km. Used by
/// the active-trip hero and the map progress chip.
String _formatKm(double km) {
  if (km < 1) return '${(km * 1000).round()} m';
  if (km < 10) return '${km.toStringAsFixed(1)} km';
  return '${km.round()} km';
}

/// Height of the inspiration hero. Shared so the home screen can tell when the
/// hero (and its dark top scrim) has scrolled out from under the status bar.
const double _kHomeHeroHeight = 320;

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
  bool _isUsingCurrentLocation = false;

  String? _endName;
  String? _endPlaceId;
  double? _endLat;
  double? _endLng;

  List<({String name, String? placeId, double? lat, double? lng})> _waypoints =
      [];

  bool _isSingleDestination = true;

  /// Inspiration-first home: the planner starts collapsed behind the hero's
  /// "Where to?" pill and expands inline when tapped.
  bool _plannerExpanded = false;

  bool get _hasBothLocations {
    if (_isSingleDestination) return _endName != null;
    return _startName != null && _endName != null;
  }

  final ScrollController _scrollController = ScrollController();

  /// Whether the dark hero still sits under the status bar. Drives white vs.
  /// theme-coloured system icons so they stay legible over both the hero image
  /// and the lighter feed below it.
  bool _heroUnderStatusBar = true;
  double _topInset = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final seen = await hasSeenOnboarding();
      if (!seen && mounted) context.push('/onboarding');
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    // Keep white icons until the hero has scrolled far enough that the status
    // bar now overlaps the lighter content below it.
    final threshold = (_kHomeHeroHeight - _topInset - 8).clamp(0, double.infinity);
    final underHero = _scrollController.offset < threshold;
    if (underHero != _heroUnderStatusBar) {
      setState(() => _heroUnderStatusBar = underHero);
    }
  }

  /// Bumped per "use my location" request and whenever the start is cleared
  /// or replaced, so a slow GPS fix can't overwrite a start the user has
  /// since picked by hand.
  int _locationRequest = 0;

  Future<void> _tryGetCurrentLocation() async {
    final request = ++_locationRequest;
    if (mounted) {
      setState(() {
        _startName = 'Current Location';
        _startPlaceId = null;
        _isUsingCurrentLocation = true;
        _startLat = null;
        _startLng = null;
      });
    }
    bool isCurrent() =>
        mounted && request == _locationRequest && _isUsingCurrentLocation;
    try {
      final locationService = ref.read(locationServiceProvider);
      // Settle permission first (it may show a dialog) so the timeout below
      // only covers the fix itself.
      final granted = await locationService.checkLocationPermission() ||
          await locationService.requestLocationPermission();
      if (!granted) {
        throw LocationServiceException('Location permission denied');
      }
      final position = await locationService.getCurrentLocation().timeout(
        const Duration(seconds: 15),
        onTimeout: () async {
          // Indoors a fresh fix can take forever; a recent one will do.
          final last = await Geolocator.getLastKnownPosition();
          if (last == null) throw TimeoutException('No GPS fix');
          return last;
        },
      );
      if (isCurrent()) {
        setState(() {
          _startLat = position.latitude;
          _startLng = position.longitude;
        });
      }
    } catch (_) {
      if (!mounted || !isCurrent()) return;
      setState(() {
        _startName = null;
        _isUsingCurrentLocation = false;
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

  bool get _canPlanTrip {
    if (_isSingleDestination) {
      return _endName != null && _endLat != null && _endLng != null;
    }
    // Road trip: both ends need coordinates (a GPS start may still be
    // resolving — the button then explains that instead).
    return _hasBothLocations &&
        _startLat != null &&
        _startLng != null &&
        _endLat != null &&
        _endLng != null;
  }

  void _resetLocations() {
    _locationRequest++;
    setState(() {
      _startName = null;
      _startPlaceId = null;
      _startLat = null;
      _startLng = null;
      _isUsingCurrentLocation = false;
      _endName = null;
      _endPlaceId = null;
      _endLat = null;
      _endLng = null;
      _waypoints = [];
    });
  }

  @override
  Widget build(BuildContext context) {
    final recentTrips = ref.watch(recentTripsProvider);
    final placesService = ref.watch(placesServiceProvider);

    final user = ref.watch(currentUserProvider);
    final displayName =
        (user?.userMetadata?['display_name'] as String?)?.trim();
    final firstName = (displayName != null && displayName.isNotEmpty)
        ? displayName.split(' ').first
        : (user?.email?.split('@').first);

    final activeTrip =
        recentTrips.whenOrNull(data: (trips) => _pickActiveTrip(trips));
    final heroPhoto = ref.watch(homeHeroPhotoProvider(_endName)).valueOrNull;

    _topInset = MediaQuery.of(context).padding.top;
    // White icons over the dark hero; theme-appropriate icons over the feed.
    final scrolledStyle = Theme.of(context).brightness == Brightness.dark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    final overlayStyle =
        (_heroUnderStatusBar ? SystemUiOverlayStyle.light : scrolledStyle)
            .copyWith(statusBarColor: Colors.transparent);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
      body: CustomScrollView(
        controller: _scrollController,
        slivers: [
          // Hero — travel image + greeting + compact "Where to?" pill
          SliverToBoxAdapter(
            child: _HomeHero(
              firstName: firstName,
              hasActiveTrip: activeTrip != null,
              heroPhoto: heroPhoto,
              plannerExpanded: _plannerExpanded,
              onTogglePlanner: () =>
                  setState(() => _plannerExpanded = !_plannerExpanded),
            ),
          ),

          // Expandable planner — revealed by the hero's "Where to?" pill so
          // the form never dominates the inspiration-first home.
          SliverToBoxAdapter(
            child: AnimatedSize(
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: !_plannerExpanded
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                      child: _SearchCard(
                    isSingleDestination: _isSingleDestination,
                    onModeChanged: (val) => setState(() => _isSingleDestination = val),
                    startName: _startName,
                    endName: _endName,
                    waypoints: _waypoints,
                    hasBothLocations: _hasBothLocations,
                    canPlanTrip: _canPlanTrip,
                    isStartResolvingLocation:
                        _isUsingCurrentLocation &&
                        (_startLat == null || _startLng == null),
                    placesService: placesService,
                    onUseMyLocation: _tryGetCurrentLocation,
                    onStartSelected: (name, placeId, lat, lng) {
                      _locationRequest++;
                      setState(() {
                        _startName = name;
                        _startPlaceId = placeId;
                        _startLat = lat;
                        _startLng = lng;
                        _isUsingCurrentLocation = false;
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
                          'startName': _isSingleDestination ? _endName : _startName,
                          'startPlaceId': _isSingleDestination ? _endPlaceId : _startPlaceId,
                          'startLat': _isSingleDestination ? _endLat : _startLat,
                          'startLng': _isSingleDestination ? _endLng : _startLng,
                          'endName': _endName,
                          'endPlaceId': _endPlaceId,
                          'endLat': _endLat,
                          'endLng': _endLng,
                          // Waypoints are a Road Trip concept; the City Break
                          // form hides them, so never send leftovers.
                          'waypoints': _isSingleDestination
                              ? const <Map<String, dynamic>>[]
                              : _waypoints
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
                    ),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),

          // Active trip hero — shows a tall card at the top of the list
          // when the user has an in-progress or planned trip with a saved
          // AI itinerary. Gives one-tap access to the plan and the map so
          // users never lose their place between sessions.
          SliverToBoxAdapter(
            child: recentTrips.when(
              data: (trips) {
                final activeTrip = _pickActiveTrip(trips);
                if (activeTrip == null) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  child: ActiveTripHeroCard(trip: activeTrip),
                );
              },
              loading: () => const SizedBox.shrink(),
              error: (_, __) => const SizedBox.shrink(),
            ),
          ),

          // Dynamic AI teasers — "Ideas for {City}" (inspiration leads)
          const SliverToBoxAdapter(
            child: PlanTeaserCarousel(),
          ),

          // Curated plans — "Trending near you"
          const SliverToBoxAdapter(
            child: PlanTemplateCarousel(),
          ),

          // Journal memories carousel
          SliverToBoxAdapter(
            child: ref.watch(recentJournalMemoriesProvider).when(
              // Keep the carousel up while it re-fetches after trip changes.
              skipLoadingOnReload: true,
              data: (memories) {
                if (memories.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: JournalMemoriesCarousel(memories: memories),
                );
              },
              loading: () => const SizedBox.shrink(),
              error: (_, __) => const SizedBox.shrink(),
            ),
          ),

          const SliverToBoxAdapter(child: SizedBox(height: 32)),
        ],
      ),
      ),
    );
  }

  /// Pick the trip most worthy of the "active trip" hero slot.
  /// Priority: in-progress active > planned with saved AI plan.
  /// Returns null when nothing qualifies, which hides the hero entirely.
  Trip? _pickActiveTrip(List<Trip> trips) {
    Trip? firstActive;
    Trip? firstPlanned;
    for (final t in trips) {
      if (t.effectiveStatus == 'active' && t.aiItinerary != null) {
        firstActive ??= t;
      } else if (t.effectiveStatus == 'planned' && t.aiItinerary != null) {
        firstPlanned ??= t;
      }
    }
    return firstActive ?? firstPlanned;
  }
}

/// Tall hero card that surfaces the user's current trip at the top of the
/// home feed. Reuses the trip's cover image and provides one-tap access to
/// the AI plan and the live map — so returning users never lose their
/// place between sessions.
class ActiveTripHeroCard extends ConsumerWidget {
  const ActiveTripHeroCard({super.key, required this.trip});

  final Trip trip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final photosAsync = ref.watch(tripPhotoUrlsProvider(trip.id));
    final effectiveStatus = trip.effectiveStatus;
    // Joined (shared) trips also appear here; only the owner completes one.
    final isOwner =
        ref.watch(currentUserProvider.select((u) => u?.id)) == trip.userId;
    final title =
        trip.title ?? '${trip.startLocationName} → ${trip.endLocationName}';

    final stopsAsync = ref.watch(tripStopsProvider(trip.id));
    final stops = stopsAsync.valueOrNull ?? const [];
    final progress = stops.isEmpty
        ? TripProgress.empty
        : ref.watch(tripProgressProvider((trip: trip, stops: stops)));

    String? topLabel;
    if (progress.totalStops > 0) {
      topLabel = '${progress.visitedStops} of ${progress.totalStops} stops';
    } else if (trip.startedAt != null && trip.durationDays != null) {
      final daysIn = DateTime.now().difference(trip.startedAt!).inDays + 1;
      final clamped = daysIn.clamp(1, trip.durationDays!);
      topLabel = 'Day $clamped of ${trip.durationDays}';
    }

    Future<void> confirmComplete() async {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Complete this trip?'),
          content: const Text(
            'This will mark the trip as finished and open your summary.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Not yet'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Complete'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      // Captured now: this card may be rebuilt away while the write runs.
      final container = ProviderScope.containerOf(context, listen: false);
      final router = GoRouter.of(context);
      // Write directly through the repository (not the planning notifier,
      // which would also load every stop) so a failed save keeps the user
      // here instead of showing a summary for a trip the server still has
      // as active.
      try {
        await container
            .read(tripDetailRepositoryProvider)
            .updateTripStatus(trip.id, 'completed');
      } catch (_) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text("Couldn't complete the trip. Check your connection."),
          ),
        );
        return;
      }
      container
        ..invalidate(tripDetailProvider(trip.id))
        ..invalidate(recentTripsProvider);
      // Same as TripPlanningNotifier.updateTripStatus('completed'): meal and
      // departure reminders only make sense while the trip runs.
      try {
        await NotificationService.instance.cancelTripReminders(trip.id);
      } catch (e) {
        debugPrint('cancelTripReminders failed for trip ${trip.id}: $e');
      }
      router.go('/trip/${trip.id}/summary');
    }

    const _kBtnH = 40.0;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: colorScheme.shadow.withValues(alpha: 0.10),
            blurRadius: 20,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── Photo strip ──────────────────────────────────────
            GestureDetector(
              onTap: () => context.push('/trip/${trip.id}'),
              child: SizedBox(
                height: 138,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    photosAsync.when(
                      data: (urls) => _TripPhotoSlideshow(
                        urls: urls,
                        fallback: _fallbackGradient(colorScheme),
                      ),
                      loading: () => _fallbackGradient(colorScheme),
                      error: (_, __) => _fallbackGradient(colorScheme),
                    ),
                    // Light top scrim only — just enough for badge contrast
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.black54, Colors.transparent],
                          stops: [0.0, 0.65],
                        ),
                      ),
                    ),
                    Positioned(
                      top: 12,
                      left: 14,
                      right: 14,
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: AppTheme.limeGreen,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.auto_awesome_rounded,
                                    size: 12, color: Colors.white),
                                const SizedBox(width: 4),
                                Text(
                                  effectiveStatus == 'active'
                                      ? 'On the road'
                                      : 'Ready to go',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 11,
                                    letterSpacing: 0.2,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Spacer(),
                          if (topLabel != null)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: Colors.black.withAlpha(130),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                topLabel,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // ── Info panel ───────────────────────────────────────
            Container(
              color: colorScheme.surface,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Title + next stop
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Icon(Icons.place_rounded,
                          size: 12, color: colorScheme.primary),
                      const SizedBox(width: 3),
                      Expanded(
                        child: Text(
                          progress.nextStop?.name ?? trip.endLocationName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (progress.distanceToNextKm != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          _formatKm(progress.distanceToNextKm!),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (progress.totalStops > 0) ...[
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: progress.progressFraction,
                        minHeight: 6,
                        backgroundColor: colorScheme.surfaceContainerHighest,
                        valueColor: const AlwaysStoppedAnimation<Color>(
                            AppTheme.limeGreen),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  // Action buttons
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () =>
                              context.push('/trip/${trip.id}'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, _kBtnH),
                            maximumSize:
                                const Size(double.infinity, _kBtnH),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          icon: const Icon(Icons.auto_awesome, size: 16),
                          label: const Text('View Plan',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () =>
                              context.push('/trip/${trip.id}/map'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, _kBtnH),
                            maximumSize:
                                const Size(double.infinity, _kBtnH),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          icon: const Icon(Icons.map_rounded, size: 16),
                          label: const Text('Open Map',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                        ),
                      ),
                      // Complete trip — small icon button, intentional tap needed
                      if (effectiveStatus == 'active' && isOwner) ...[
                        const SizedBox(width: 8),
                        SizedBox(
                          height: _kBtnH,
                          width: _kBtnH,
                          child: OutlinedButton(
                            onPressed: confirmComplete,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(_kBtnH, _kBtnH),
                              maximumSize: const Size(_kBtnH, _kBtnH),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Icon(Icons.check_rounded, size: 18),
                          ),
                        ),
                      ],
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

  Widget _fallbackGradient(ColorScheme colorScheme) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppTheme.darkGreen, colorScheme.tertiaryContainer],
        ),
      ),
    );
  }
}

/// Auto-rotating, crossfading slideshow of a trip's stop photos for the active
/// trip hero. Falls back to [fallback] when there are no photos, and stays
/// static (no timer) when there's only one.
class _TripPhotoSlideshow extends StatefulWidget {
  const _TripPhotoSlideshow({required this.urls, required this.fallback});

  final List<String> urls;
  final Widget fallback;

  @override
  State<_TripPhotoSlideshow> createState() => _TripPhotoSlideshowState();
}

class _TripPhotoSlideshowState extends State<_TripPhotoSlideshow> {
  int _index = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _maybeStart();
  }

  @override
  void didUpdateWidget(_TripPhotoSlideshow old) {
    super.didUpdateWidget(old);
    if (old.urls.length != widget.urls.length) {
      _index = 0;
      _maybeStart();
    }
  }

  void _maybeStart() {
    _timer?.cancel();
    if (widget.urls.length > 1) {
      // Increased from 8s to 12s so users have time to appreciate each image
      _timer = Timer.periodic(const Duration(seconds: 12), (_) {
        if (!mounted) return;
        setState(() => _index = (_index + 1) % widget.urls.length);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.urls.isEmpty) return widget.fallback;
    final url = widget.urls[_index];
    // Licence credit for a Wikimedia Commons photo (stops from our OSM
    // places table carry those), for whichever slide is showing.
    final credit = PhotoCreditLabel.forImageUrl(url, onPhoto: true);
    if (credit == null) return _slides(url);
    return Stack(
      fit: StackFit.expand,
      children: [
        _slides(url),
        Positioned(right: 8, bottom: 6, child: credit),
      ],
    );
  }

  Widget _slides(String url) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 800),
      // Expand both the incoming and outgoing images to fill the photo strip,
      // exactly like the original single-image Stack(fit: StackFit.expand) did.
      // Without this the default (loose) layout lets the image size to its
      // intrinsic content and it no longer spans the full card width.
      layoutBuilder: (currentChild, previousChildren) => Stack(
        fit: StackFit.expand,
        children: [
          ...previousChildren,
          if (currentChild != null) currentChild,
        ],
      ),
      child: CachedNetworkImage(
        key: ValueKey(url),
        imageUrl: url,
        cacheManager: HomeImageCacheManager.instance,
        useOldImageOnUrlChange: true,
        fit: BoxFit.cover,
        placeholder: (_, __) => widget.fallback,
        errorWidget: (_, __, ___) => widget.fallback,
      ),
    );
  }
}

/// Soft drop shadow applied to text rendered over the hero photo, so glyphs
/// stay legible even where the scrim gradient is thin or the image is bright.
const List<Shadow> _heroTextShadows = [
  Shadow(color: Colors.black54, blurRadius: 8, offset: Offset(0, 1)),
];

/// Inspiration-first hero: a full-bleed travel image (an Unsplash photo for
/// the selected destination or today's inspiration query, credited to its
/// photographer; otherwise a bundled "vibe" image that rotates by day), a
/// time-of-day greeting, and a compact "Where to?" pill that expands the
/// planner.
class _HomeHero extends StatelessWidget {
  const _HomeHero({
    required this.firstName,
    required this.hasActiveTrip,
    required this.heroPhoto,
    required this.plannerExpanded,
    required this.onTogglePlanner,
  });

  final String? firstName;
  final bool hasActiveTrip;
  final UnsplashPhoto? heroPhoto;
  final bool plannerExpanded;
  final VoidCallback onTogglePlanner;

  static const _vibeAssets = [
    'assets/explore/vibe_scenic.jpg',
    'assets/explore/vibe_nature.jpg',
    'assets/explore/vibe_heritage.jpg',
    'assets/explore/vibe_adventure.jpg',
    'assets/explore/vibe_foodie.jpg',
    'assets/explore/vibe_spiritual.jpg',
  ];

  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good morning';
    if (h < 17) return 'Good afternoon';
    return 'Good evening';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final topPad = MediaQuery.of(context).padding.top;
    final asset = _vibeAssets[DateTime.now().day % _vibeAssets.length];
    final greetingLine = (firstName != null && firstName!.isNotEmpty)
        ? '$_greeting, $firstName'
        : _greeting;

    return SizedBox(
      height: _kHomeHeroHeight,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Background — Unsplash photo, falling back to a bundled vibe image.
          heroPhoto != null
              ? CachedNetworkImage(
                  imageUrl: heroPhoto!.url,
                  fit: BoxFit.cover,
                  placeholder: (_, __) => Image.asset(asset, fit: BoxFit.cover),
                  errorWidget: (_, __, ___) =>
                      Image.asset(asset, fit: BoxFit.cover),
                )
              : Image.asset(asset, fit: BoxFit.cover),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black87, Colors.transparent, Colors.black87],
                stops: [0.0, 0.4, 1.0],
              ),
            ),
          ),
          // Photographer credit required by the Unsplash API guidelines.
          if (heroPhoto != null)
            Positioned(
              top: topPad + 2,
              right: 14,
              left: 14,
              child: Align(
                alignment: Alignment.centerRight,
                // Shown only once the Unsplash image itself is on screen, never
                // over the bundled fallback (while loading or after a failed
                // load). Same URL and cache manager as the background, so it
                // resolves from the same in-memory image, not a second fetch.
                child: CachedNetworkImage(
                  imageUrl: heroPhoto!.url,
                  imageBuilder: (_, _) =>
                      UnsplashAttribution(photo: heroPhoto!),
                  placeholder: (_, _) => const SizedBox.shrink(),
                  errorWidget: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            ),
          Padding(
            padding:
                EdgeInsets.only(top: topPad + 12, left: 20, right: 20, bottom: 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Spacer(),
                Text(
                  greetingLine,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                    height: 1.1,
                    shadows: _heroTextShadows,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  hasActiveTrip
                      ? 'Your trip is underway — where to next?'
                      : 'Where do you want to go?',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: Colors.white.withValues(alpha: 0.85),
                    shadows: _heroTextShadows,
                  ),
                ),
                const SizedBox(height: 16),
                _SearchPill(
                  expanded: plannerExpanded,
                  onTap: onTogglePlanner,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact entry that expands the full planner. Reads as a search bar but is
/// really a toggle into [_SearchCard].
class _SearchPill extends StatelessWidget {
  const _SearchPill({required this.expanded, required this.onTap});

  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Material(
      color: cs.surface,
      borderRadius: BorderRadius.circular(16),
      elevation: 8,
      shadowColor: Colors.black.withValues(alpha: 0.4),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
          child: Row(
            children: [
              Icon(Icons.search_rounded, color: cs.primary, size: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  expanded ? 'Plan your trip' : 'Where to?',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: expanded ? cs.onSurface : cs.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              AnimatedRotation(
                turns: expanded ? 0.5 : 0,
                duration: const Duration(milliseconds: 250),
                child: Icon(Icons.expand_more_rounded,
                    color: cs.onSurfaceVariant, size: 22),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchCard extends StatefulWidget {
  const _SearchCard({
    required this.isSingleDestination,
    required this.onModeChanged,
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

  final bool isSingleDestination;
  final ValueChanged<bool> onModeChanged;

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
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withAlpha(80),
              borderRadius: BorderRadius.circular(12),
            ),
            child: SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                  value: true,
                  label: Text('City Break'),
                  icon: Icon(Icons.location_city_rounded),
                ),
                ButtonSegment(
                  value: false,
                  label: Text('Road Trip'),
                  icon: Icon(Icons.directions_car_rounded),
                ),
              ],
              selected: {widget.isSingleDestination},
              onSelectionChanged: (set) => widget.onModeChanged(set.first),
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.selected)) {
                    return colorScheme.surface;
                  }
                  return Colors.transparent;
                }),
                side: const WidgetStatePropertyAll(BorderSide.none),
                shape: WidgetStatePropertyAll(
                  RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
              showSelectedIcon: false,
            ),
          ),
          const SizedBox(height: 16),
          if (!widget.isSingleDestination) ...[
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
          ],
          if (!widget.isSingleDestination) const SizedBox(height: 12),
          _FieldLabel(
            icon: widget.isSingleDestination ? Icons.flight_land_rounded : Icons.flag_rounded,
            text: widget.isSingleDestination ? 'Where to?' : 'To',
          ),
          const SizedBox(height: 6),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            child: (!widget.isSingleDestination && !hasStart)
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
          if (!widget.isSingleDestination && widget.waypoints.isNotEmpty) ...[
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
          if (!widget.isSingleDestination && canAddWaypoint) ...[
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
              onPressed: widget.canPlanTrip
                  ? widget.onPlanTrip
                  : widget.isStartResolvingLocation
                      ? () => ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Getting your location… try again in a moment.'),
                            ),
                          )
                      : null,
              icon: widget.isStartResolvingLocation
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.travel_explore_rounded, size: 20),
              label: Text(widget.isStartResolvingLocation
                  ? 'Getting location…'
                  : widget.isSingleDestination
                      ? 'Plan your trip'
                      : 'Discover your route'),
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

