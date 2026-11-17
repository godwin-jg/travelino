import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/explore/presentation/providers/explore_providers.dart';
import 'package:travelino/features/map/data/hidden_gem_service.dart';
import 'package:travelino/features/explore/presentation/widgets/place_detail_sheet.dart';
import 'package:travelino/features/home/presentation/widgets/place_search_bar.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';
import 'package:travelino/features/plans/presentation/providers/plan_teaser_providers.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';

class ExploreScreen extends ConsumerStatefulWidget {
  const ExploreScreen({super.key});

  @override
  ConsumerState<ExploreScreen> createState() => _ExploreScreenState();
}

/// The city the "Plan a day" autopilot will build for. [fromUserLocation] is
/// true when the point is the user's own (rounded) GPS position via
/// currentCityProvider, false for a searched destination.
typedef _AutoCenter = ({
  String name,
  double lat,
  double lng,
  String? country,
  bool fromUserLocation,
});

class _ExploreScreenState extends ConsumerState<ExploreScreen> {
  /// Whether the Explore tab is on screen. The shell keeps it mounted
  /// offstage (and under pushed routes) with tickers disabled.
  bool? _visible;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible == _visible) return;
    _visible = visible;
    // Pause/resume GPS-driven searches. Providers can't be modified while
    // the tree is building, so apply it after this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _visible == null) return;
      ref.read(exploreGpsCenterProvider.notifier).setVisible(_visible!);
    });
  }

  Future<void> _enableLocation() async {
    // With device location off, no permission dialog can help (the request
    // returns false immediately) — send the user to the system toggle. The
    // position stream restarts by itself once location is switched on, which
    // replaces this prompt with results.
    if (!await Geolocator.isLocationServiceEnabled()) {
      await Geolocator.openLocationSettings();
      return;
    }
    if (!mounted) return;
    final granted =
        await ref.read(locationServiceProvider).requestLocationPermission();
    if (!mounted) return;
    if (granted) {
      ref.invalidate(locationPermissionProvider);
      ref.invalidate(userPositionStreamProvider);
      return;
    }
    final permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.deniedForever) {
      await Geolocator.openAppSettings();
    }
  }

  /// Builds a single-day [PlanTeaser] from the current Explore context and
  /// hands it to the shared autopilot pipeline (discover → generate →
  /// materialize → land in the trip). Reuses [TeaserGenerateScreen] via the
  /// `/plans/teaser` route so all of its persistence lives in one place.
  void _planDay(BuildContext context, _AutoCenter center, String? vibe) {
    final v = _vibeToTeaser(vibe);
    final title = vibe != null
        ? 'A ${vibe.toLowerCase()} day in ${center.name}'
        : 'A day in ${center.name}';
    final teaser = PlanTeaser(
      title: title,
      emoji: v.emoji,
      summary: 'A hand-picked day of the best spots around ${center.name}.',
      vibeTags: v.tags,
      durationDays: 1,
      cityName: center.name,
      cityLat: center.lat,
      cityLng: center.lng,
      vibeCategory: v.category,
      currency: currencyForCountry(center.country),
      hubIsUserLocation: center.fromUserLocation,
    );
    context.push('/plans/teaser', extra: teaser);
  }

  /// Maps an Explore vibe to discovery tags, a teaser category, and an emoji.
  ({List<String> tags, String category, String emoji}) _vibeToTeaser(
      String? vibe) {
    switch (vibe) {
      case 'Spiritual':
        return (
          tags: const ['spiritual', 'temples', 'culture', 'heritage'],
          category: 'culture',
          emoji: '🛕',
        );
      case 'Adventure':
        return (
          tags: const ['adventure', 'outdoors', 'thrill', 'activities'],
          category: 'adventure',
          emoji: '🧗',
        );
      case 'Scenic':
        return (
          tags: const ['scenic', 'viewpoints', 'nature', 'photography'],
          category: 'nature',
          emoji: '🌄',
        );
      case 'Foodie':
        return (
          tags: const ['food', 'restaurants', 'cafes', 'street food'],
          category: 'food',
          emoji: '🍽️',
        );
      case 'Heritage':
        return (
          tags: const ['heritage', 'history', 'culture', 'monuments'],
          category: 'culture',
          emoji: '🏛️',
        );
      case 'Nature':
        return (
          tags: const ['nature', 'parks', 'outdoors', 'wildlife'],
          category: 'nature',
          emoji: '🌳',
        );
      default:
        return (
          tags: const ['popular', 'must see', 'top rated'],
          category: 'general',
          emoji: '✨',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final selectedVibe = ref.watch(selectedExploreVibeProvider);
    final nearbyAsync = ref.watch(exploreNearbyDisplayProvider);
    final hasGpsLocation =
        ref.watch(userLocationProvider.select((p) => p != null));
    final searchLocation = ref.watch(exploreSearchLocationProvider);
    final hasLocation = searchLocation != null || hasGpsLocation;
    final permissionAsync = ref.watch(locationPermissionProvider);

    // Resolve the autopilot center: a searched city if set, otherwise the
    // resolved current city. Only when we have a *name* (not just raw GPS) do
    // we offer the one-tap "Plan a day in {City}" autopilot.
    final currentCity = ref.watch(currentCityProvider).valueOrNull;
    final _AutoCenter? autoCenter = searchLocation != null
        ? (
            name: searchLocation.label,
            lat: searchLocation.lat,
            lng: searchLocation.lng,
            country: null,
            fromUserLocation: false,
          )
        : currentCity != null
            ? (
                name: currentCity.name,
                lat: currentCity.lat,
                lng: currentCity.lng,
                country: currentCity.country,
                fromUserLocation: true,
              )
            : null;

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            floating: true,
            snap: true,
            automaticallyImplyLeading: false,
            backgroundColor: colorScheme.surface,
            surfaceTintColor: Colors.transparent,
            title: Text(
              'Explore',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
              ),
            ),
          ),

          // Search bar
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Container(
                decoration: BoxDecoration(
                  color: theme.inputDecorationTheme.fillColor ??
                      (theme.brightness == Brightness.dark
                          ? colorScheme.surfaceContainerLow
                          : colorScheme.surfaceContainer),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: colorScheme.outline.withAlpha(80),
                  ),
                ),
                child: PlaceSearchBar(
                  key: const ValueKey('explore_search_bar'),
                  placesService: ref.watch(placesServiceProvider),
                  hintText: 'Search a city or place…',
                  initialText: searchLocation?.label,
                  flat: true,
                  onClear: () {
                    ref.read(exploreSearchLocationProvider.notifier).state = null;
                  },
                  // PlaceSearchBar only reports a pick once its coordinates
                  // are resolved; exploreNearbyProvider watches the pinned
                  // location, so no manual invalidate is needed.
                  onPlaceSelected: (name, placeId, lat, lng) {
                    if (lat == null || lng == null) return;
                    ref.read(exploreSearchLocationProvider.notifier).state =
                        (lat: lat, lng: lng, label: name);
                  },
                ),
              ),
            ),
          ),

          // Active search location chip
          if (searchLocation != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Row(
                  children: [
                    Icon(Icons.location_on_rounded,
                        size: 14, color: colorScheme.primary),
                    const SizedBox(width: 4),
                    Text(
                      'Showing results near ${searchLocation.label}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // Vibe cards
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _VibeConnectedSwitcher(
                selectedVibe: selectedVibe,
                searchLabel: searchLocation?.label,
                onChanged: (vibeName) {
                  ref.read(selectedExploreVibeProvider.notifier).state =
                      vibeName;
                  // New vibe → show prominence order first, not a carried shuffle.
                  ref.read(exploreShuffleSeedProvider.notifier).state = 0;
                },
              ),
            ),
          ),

          const SliverToBoxAdapter(child: SizedBox(height: 28)),

          // Near You section
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Icon(
                    Icons.near_me_rounded,
                    size: 18,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      selectedVibe != null
                          ? '$selectedVibe near ${searchLocation?.label ?? 'you'}'
                          : 'Near ${searchLocation?.label ?? 'you'}',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if ((nearbyAsync.valueOrNull?.length ?? 0) >= 2)
                    TextButton.icon(
                      onPressed: () {
                        // Reshuffle the already-fetched list — instant, no API call.
                        ref.read(exploreShuffleSeedProvider.notifier).state =
                            DateTime.now().millisecondsSinceEpoch;
                      },
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        foregroundColor: colorScheme.primary,
                      ),
                      icon: const Icon(Icons.shuffle_rounded, size: 16),
                      label: const Text('Shuffle'),
                    ),
                ],
              ),
            ),
          ),

          // Slim progress bar while a new search loads over the old results.
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 5, 20, 5),
              child: SizedBox(
                height: 2,
                child: hasLocation &&
                        nearbyAsync.isLoading &&
                        nearbyAsync.hasValue
                    ? LinearProgressIndicator(
                        minHeight: 2,
                        borderRadius: BorderRadius.circular(1),
                      )
                    : null,
              ),
            ),
          ),

          // Content: location gate → loading → places or empty
          if (!hasLocation)
            permissionAsync.when(
              data: (granted) {
                if (granted) {
                  // Permission is granted, but GPS coordinates are still resolving
                  return const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 60),
                      child: Center(
                        child: CircularProgressIndicator(),
                      ),
                    ),
                  );
                } else {
                  // Permission is not granted, prompt the user
                  return SliverToBoxAdapter(
                    child: _LocationPrompt(onEnable: _enableLocation),
                  );
                }
              },
              loading: () => const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 60),
                  child: Center(
                    child: CircularProgressIndicator(),
                  ),
                ),
              ),
              error: (_, __) => SliverToBoxAdapter(
                child: _LocationPrompt(onEnable: _enableLocation),
              ),
            )
          else
            nearbyAsync.when(
              data: (places) {
                if (places.isEmpty) {
                  return SliverToBoxAdapter(
                    child: _NearbyEmpty(vibe: selectedVibe),
                  );
                }
                final grid = SliverPadding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                  sliver: SliverGrid(
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      mainAxisSpacing: 14,
                      crossAxisSpacing: 14,
                      childAspectRatio: 0.72,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final place = places[index];
                        return _PlaceCard(place: place);
                      },
                      childCount: places.length,
                    ),
                  ),
                );
                if (!OsmPlaceMaps.containsOsm(places)) return grid;
                // OSM-derived places need the ODbL credit under the list.
                return SliverMainAxisGroup(
                  slivers: [
                    grid,
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: OsmAttribution(),
                      ),
                    ),
                  ],
                );
              },
              loading: () => SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 60),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 28,
                          height: 28,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: colorScheme.primary,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          'Finding places...',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              error: (error, stackTrace) => SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(40),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.cloud_off_rounded,
                          size: 40,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Couldn\'t load places',
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: () =>
                              ref.invalidate(exploreNearbyProvider),
                          child: const Text('Try again'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // Autopilot CTA — one tap turns the current city into a ready-made
          // day plan. Falls back to the manual planner when we don't yet know
          // which city to build for.
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 32, 20, 120),
              child: Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      colorScheme.primaryContainer.withAlpha(120),
                      colorScheme.tertiaryContainer.withAlpha(80),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: colorScheme.outlineVariant.withAlpha(60),
                  ),
                ),
                child: Column(
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 32,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      autoCenter != null
                          ? (selectedVibe != null
                              ? 'A ${selectedVibe.toLowerCase()} day in ${autoCenter.name}?'
                              : 'A day in ${autoCenter.name}?')
                          : 'Found something you like?',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      autoCenter != null
                          ? "We'll pick the top spots and build a ready-to-go itinerary."
                          : 'Plan a full trip with AI-powered route discovery.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 14),
                    if (autoCenter != null)
                      FilledButton.icon(
                        onPressed: () =>
                            _planDay(context, autoCenter, selectedVibe),
                        icon: const Icon(Icons.bolt_rounded, size: 18),
                        label: const Text('Plan my day'),
                      )
                    else
                      FilledButton.icon(
                        onPressed: () =>
                            StatefulNavigationShell.of(context).goBranch(0),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('Plan a trip'),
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

// ---------------------------------------------------------------------------
// Vibe data
// ---------------------------------------------------------------------------

class _VibeData {
  const _VibeData(this.name, this.icon, this.gradient, this.imageAsset);
  final String name;
  final IconData icon;
  final LinearGradient gradient;
  /// Bundled under [assets/explore/] — see `pubspec.yaml`.
  final String imageAsset;
}

const _vibes = [
  _VibeData(
    'Spiritual',
    Icons.temple_hindu_rounded,
    LinearGradient(
      colors: [Color(0xFF7B1FA2), Color(0xFF4A148C)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ),
    'assets/explore/vibe_spiritual.jpg',
  ),
  _VibeData(
    'Adventure',
    Icons.terrain_rounded,
    LinearGradient(
      colors: [Color(0xFFE65100), Color(0xFFBF360C)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ),
    'assets/explore/vibe_adventure.jpg',
  ),
  _VibeData(
    'Scenic',
    Icons.landscape_rounded,
    LinearGradient(
      colors: [Color(0xFF00897B), Color(0xFF004D40)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ),
    'assets/explore/vibe_scenic.jpg',
  ),
  _VibeData(
    'Foodie',
    Icons.restaurant_rounded,
    LinearGradient(
      colors: [Color(0xFFE37400), Color(0xFFC16200)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ),
    'assets/explore/vibe_foodie.jpg',
  ),
  _VibeData(
    'Heritage',
    Icons.fort_rounded,
    LinearGradient(
      colors: [Color(0xFF5D4037), Color(0xFF3E2723)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ),
    'assets/explore/vibe_heritage.jpg',
  ),
  _VibeData(
    'Nature',
    Icons.park_rounded,
    LinearGradient(
      colors: [Color(0xFF388E3C), Color(0xFF1B5E20)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ),
    'assets/explore/vibe_nature.jpg',
  ),
];

// ---------------------------------------------------------------------------
// Connected vibe switcher
// ---------------------------------------------------------------------------

class _VibeConnectedSwitcher extends StatelessWidget {
  const _VibeConnectedSwitcher({
    required this.selectedVibe,
    required this.onChanged,
    this.searchLabel,
  });

  final String? selectedVibe;
  final String? searchLabel;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    _VibeData? activeVibe;
    for (final vibe in _vibes) {
      if (vibe.name == selectedVibe) {
        activeVibe = vibe;
        break;
      }
    }

    final heroVibe = activeVibe ?? _vibes[2]; // scenic fallback for "All"
    final heroTitle = activeVibe?.name ?? 'All vibes';
    final nearLabel = searchLabel ?? 'you';
    final heroSubtitle = activeVibe == null
        ? 'Discover places across every vibe near $nearLabel'
        : 'Showing ${activeVibe.name.toLowerCase()} places near $nearLabel';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Browse by vibe',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 12),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 320),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) {
            return FadeTransition(
              opacity: animation,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.98, end: 1.0).animate(animation),
                child: child,
              ),
            );
          },
          child: Container(
            key: ValueKey(heroTitle),
            height: 120,
            width: double.infinity,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white.withAlpha(60)),
              boxShadow: [
                BoxShadow(
                  color: heroVibe.gradient.colors.first.withAlpha(60),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.asset(
                    heroVibe.imageAsset,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (context, error, stackTrace) =>
                        DecoratedBox(
                      decoration: BoxDecoration(gradient: heroVibe.gradient),
                    ),
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          Colors.black.withAlpha(65),
                          heroVibe.gradient.colors.first.withAlpha(110),
                          Colors.black.withAlpha(170),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: Colors.white.withAlpha(60),
                            shape: BoxShape.circle,
                            border:
                                Border.all(color: Colors.white.withAlpha(120)),
                          ),
                          child: Icon(
                            heroVibe.icon,
                            color: Colors.white.withAlpha(240),
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                heroTitle,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                  shadows: const [
                                    Shadow(
                                      color: Color(0x80000000),
                                      blurRadius: 4,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                heroSubtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: Colors.white.withAlpha(220),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colorScheme.outlineVariant.withAlpha(90)),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _VibeSegmentChip(
                  label: 'All',
                  icon: Icons.apps_rounded,
                  selected: selectedVibe == null,
                  onTap: () => onChanged(null),
                ),
                for (final vibe in _vibes)
                  _VibeSegmentChip(
                    label: vibe.name,
                    icon: vibe.icon,
                    selected: selectedVibe == vibe.name,
                    onTap: () =>
                        onChanged(selectedVibe == vibe.name ? null : vibe.name),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _VibeSegmentChip extends StatelessWidget {
  const _VibeSegmentChip({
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
    final colorScheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      margin: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: selected
            ? colorScheme.primary.withAlpha(26)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color:
              selected ? colorScheme.primary.withAlpha(80) : Colors.transparent,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: selected
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: selected
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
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

// ---------------------------------------------------------------------------
// Place card (grid item)
// ---------------------------------------------------------------------------

/// Decode size for a [BoxFit.cover] place photo filling [box]: a ~170 dp tile
/// only needs a bitmap of its own pixel size. Constrains the dimension cover
/// fills exactly, so the other still overflows the tile and nothing is
/// upscaled (a target larger than the downloaded photo decodes it as-is).
/// Nulls (decode as-is) when the photo's or the tile's size isn't known.
({int? width, int? height}) _coverDecodeSize(
  BuildContext context,
  BoxConstraints box,
  Map<String, dynamic>? photo,
) {
  const unknown = (width: null, height: null);
  final pw = (photo?['width'] as num?)?.toDouble();
  final ph = (photo?['height'] as num?)?.toDouble();
  if (pw == null || ph == null || pw <= 0 || ph <= 0) return unknown;
  if (!box.hasBoundedWidth || !box.hasBoundedHeight) return unknown;
  if (box.maxWidth <= 0 || box.maxHeight <= 0) return unknown;
  final dpr = MediaQuery.devicePixelRatioOf(context);
  final imageIsWider = pw / ph > box.maxWidth / box.maxHeight;
  return imageIsWider
      ? (width: null, height: (box.maxHeight * dpr).ceil())
      : (width: (box.maxWidth * dpr).ceil(), height: null);
}

class _PlaceCard extends ConsumerWidget {
  const _PlaceCard({required this.place});

  final Map<String, dynamic> place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final placesService = ref.watch(placesServiceProvider);

    final name = place['name'] as String? ?? 'Unknown';
    // Places sends whole-number ratings (e.g. 5) as ints.
    final rating = (place['rating'] as num?)?.toDouble();
    final ratingsTotal = (place['user_ratings_total'] as num?)?.toInt();
    final photos = place['photos'] as List<dynamic>?;
    final types = place['types'] as List<dynamic>? ?? const [];
    final openNow =
        (place['opening_hours'] as Map<String, dynamic>?)?['open_now'] as bool?;
    // An entry from the OSM places table (see OsmPlaceMaps): famous when
    // Wikipedia covers it widely, since it has no Google review count.
    final isOsm = OsmPlaceMaps.isOsm(place);
    final isPopular = (ratingsTotal ?? 0) > 500 ||
        (isOsm && OsmPlaceMaps.toDiscoveredPlace(place).isMustVisit);
    final isHiddenGem = ref.watch(hiddenGemServiceProvider).isHiddenGem(place);
    final localName = isOsm ? OsmPlaceMaps.localName(place) : null;

    // An OSM place's Commons photo is shown directly (no key, no Google
    // cost) with its credit; otherwise the Google photo.
    String? photoUrl = isOsm ? OsmPlaceMaps.imageUrl(place) : null;
    final credit = photoUrl == null ? null : OsmPlaceMaps.imageCredit(place);
    Map<String, dynamic>? photoMeta;
    if (photoUrl == null && photos != null && photos.isNotEmpty) {
      photoMeta = photos.first as Map<String, dynamic>;
      final photoRef = photoMeta['photo_reference'];
      if (photoRef is String && photoRef.isNotEmpty) {
        // One canonical URL per photo, shared with the detail sheet (opening
        // the card is served from cache, not billed again); decoded at tile
        // size below.
        photoUrl = placesService.getPlacePhotoUrl(
          photoReference: photoRef,
          maxWidth: PlacePhotoUrls.small,
        );
      }
    }

    final category = isOsm
        ? OsmPlaceMaps.displayLabel(place)
        : _inferDisplayCategory(types.cast<String>());
    final distanceText = _distanceText(ref);

    return _PressableScale(
      child: Material(
      color: colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        // Open a detail sheet so the user can decide what to do (navigate, plan
        // a day around it, or add it to a trip).
        onTap: () => showPlaceDetailSheet(context, place),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Full-bleed photo
            if (photoUrl != null)
              LayoutBuilder(
                builder: (context, box) {
                  final decode = _coverDecodeSize(context, box, photoMeta);
                  return CachedNetworkImage(
                    imageUrl: photoUrl!,
                    fit: BoxFit.cover,
                    memCacheWidth: decode.width,
                    memCacheHeight: decode.height,
                    placeholder: (context, url) =>
                        ColoredBox(color: colorScheme.surfaceContainerHighest),
                    errorWidget: (context, url, error) =>
                        const _PlaceCardFallback(),
                  );
                },
              )
            else
              const _PlaceCardFallback(),

            // Scrim so overlaid text stays legible on any photo.
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black26, Colors.black87],
                  stops: [0.4, 0.66, 1.0],
                ),
              ),
            ),

            // Top row — category (left) + open/popular signal (right).
            Positioned(
              top: 10,
              left: 10,
              right: 10,
              child: Row(
                children: [
                  if (category != null)
                    Flexible(
                      child: _CardPill(
                        label: category,
                        bg: Colors.black.withValues(alpha: 0.5),
                      ),
                    ),
                  const Spacer(),
                  if (isHiddenGem)
                    _CardPill(
                      label: 'Hidden gem',
                      bg: colorScheme.tertiary,
                      icon: Icons.diamond_rounded,
                    )
                  else if (openNow != null)
                    _CardPill(
                      label: openNow ? 'Open' : 'Closed',
                      bg: openNow
                          ? const Color(0xFF2E7D32)
                          : const Color(0xFFC62828),
                      icon: openNow
                          ? Icons.check_circle_rounded
                          : Icons.do_not_disturb_on_rounded,
                    )
                  else if (isPopular)
                    _CardPill(
                      label: 'Popular',
                      bg: AppTheme.terracotta,
                      icon: Icons.local_fire_department_rounded,
                    ),
                ],
              ),
            ),

            // Bottom — name + rating + distance.
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      height: 1.2,
                      shadows: const [
                        Shadow(color: Colors.black54, blurRadius: 8),
                      ],
                    ),
                  ),
                  // The local-language name under the English one.
                  if (localName != null)
                    Text(
                      localName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                        shadows: [Shadow(color: Colors.black54, blurRadius: 6)],
                      ),
                    ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      if (rating != null) ...[
                        const Icon(Icons.star_rounded,
                            size: 14, color: Color(0xFFFFC107)),
                        const SizedBox(width: 3),
                        Text(
                          rating.toStringAsFixed(1),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (ratingsTotal != null) ...[
                          const SizedBox(width: 2),
                          Text(
                            '(${_compactCount(ratingsTotal)})',
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 10),
                          ),
                        ],
                      ],
                      if (distanceText != null) ...[
                        if (rating != null)
                          const Text('  ·  ',
                              style: TextStyle(
                                  color: Colors.white70, fontSize: 11)),
                        const Icon(Icons.near_me_rounded,
                            size: 12, color: Colors.white70),
                        const SizedBox(width: 3),
                        Flexible(
                          child: Text(
                            distanceText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (credit != null) ...[
                    const SizedBox(height: 4),
                    PhotoCreditLabel(credit: credit, onPhoto: true),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  /// Distance from the searched city center (or the user's GPS when browsing
  /// nearby) to this place — null when we can't resolve either endpoint.
  String? _distanceText(WidgetRef ref) {
    final loc = (place['geometry'] as Map<String, dynamic>?)?['location']
        as Map<String, dynamic>?;
    final lat = (loc?['lat'] as num?)?.toDouble();
    final lng = (loc?['lng'] as num?)?.toDouble();
    if (lat == null || lng == null) return null;

    double? refLat;
    double? refLng;
    final search = ref.watch(exploreSearchLocationProvider);
    if (search != null) {
      refLat = search.lat;
      refLng = search.lng;
    } else {
      // ~100 m precision is plenty for a distance label and avoids
      // rebuilding every card on each 10 m GPS fix.
      final gps = ref.watch(userLocationProvider.select((p) => p == null
          ? null
          : (
              lat: (p.latitude * 1000).round() / 1000,
              lng: (p.longitude * 1000).round() / 1000,
            )));
      refLat = gps?.lat;
      refLng = gps?.lng;
    }
    if (refLat == null || refLng == null) return null;

    final meters = Geolocator.distanceBetween(refLat, refLng, lat, lng);
    if (meters < 1000) return '${meters.round()} m';
    final km = meters / 1000;
    if (km < 10) return '${km.toStringAsFixed(1)} km';
    return '${km.round()} km';
  }

  static String _compactCount(int n) {
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
    return n.toString();
  }

  static String? _inferDisplayCategory(List<String> types) {
    if (types.any((t) => t.contains('temple') || t == 'place_of_worship')) {
      return 'Temple';
    }
    if (types.contains('museum') || types.contains('art_gallery')) {
      return 'Museum';
    }
    if (types.contains('park') || types.contains('national_park')) {
      return 'Park';
    }
    if (types.any((t) =>
        t.contains('landmark') || t == 'monument' || t == 'castle')) {
      return 'Heritage';
    }
    if (types.any((t) =>
        t == 'beach' || t == 'scenic_spot' || t.contains('nature'))) {
      return 'Nature';
    }
    if (types.contains('restaurant') || types.contains('cafe')) {
      return 'Food';
    }
    if (types.contains('tourist_attraction')) return 'Attraction';
    return null;
  }
}

/// Small rounded pill overlaid on a place card
/// (category / hidden-gem / open-now / popular).
class _CardPill extends StatelessWidget {
  const _CardPill({required this.label, required this.bg, this.icon});

  final String label;
  final Color bg;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg.withValues(alpha: bg.a >= 1 ? 0.92 : bg.a),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: Colors.white),
            const SizedBox(width: 3),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Wraps a card so it scales down slightly while pressed, for tactile feedback.
/// Uses a [Listener] (not a gesture detector) so it never steals taps from the
/// child's InkWell — ripple and onTap still work.
class _PressableScale extends StatefulWidget {
  const _PressableScale({required this.child});

  final Widget child;

  @override
  State<_PressableScale> createState() => _PressableScaleState();
}

class _PressableScaleState extends State<_PressableScale> {
  bool _down = false;

  void _set(bool value) {
    if (_down != value) setState(() => _down = value);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _down ? 0.97 : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// Neutral placeholder shown when a place has no usable photo.
class _PlaceCardFallback extends StatelessWidget {
  const _PlaceCardFallback();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      color: colorScheme.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.landscape_rounded,
          size: 30,
          color: colorScheme.onSurfaceVariant.withAlpha(90),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Location prompt
// ---------------------------------------------------------------------------

class _LocationPrompt extends StatelessWidget {
  const _LocationPrompt({required this.onEnable});
  final VoidCallback onEnable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
      child: Column(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: colorScheme.primaryContainer.withAlpha(100),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.location_off_rounded,
              size: 32,
              color: colorScheme.primary,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Enable location',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Turn on location to discover\nplaces around you.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.tonalIcon(
            onPressed: onEnable,
            icon: const Icon(Icons.my_location_rounded, size: 18),
            label: const Text('Use my location'),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Empty state for nearby results
// ---------------------------------------------------------------------------

class _NearbyEmpty extends StatelessWidget {
  const _NearbyEmpty({this.vibe});
  final String? vibe;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
      child: Column(
        children: [
          Icon(
            Icons.search_off_rounded,
            size: 40,
            color: colorScheme.onSurfaceVariant.withAlpha(80),
          ),
          const SizedBox(height: 12),
          Text(
            vibe != null
                ? 'No $vibe spots nearby'
                : 'No places found nearby',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          if (vibe != null) ...[
            const SizedBox(height: 4),
            Text(
              'Try a different vibe',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant.withAlpha(150),
              ),
            ),
          ],
        ],
      ),
    );
  }
}


