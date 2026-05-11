import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/features/explore/presentation/providers/explore_providers.dart';

class ExploreScreen extends ConsumerWidget {
  const ExploreScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final selectedVibe = ref.watch(selectedExploreVibeProvider);
    final nearbyAsync = ref.watch(exploreNearbyProvider);
    final hasLocation = ref.watch(userLocationProvider) != null;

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

          // Hero text
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
              child: Text(
                'Discover places around you.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),

          // Vibe cards
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Text(
                    'Browse by vibe',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 88,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    itemCount: _vibes.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 10),
                    itemBuilder: (context, index) {
                      final vibe = _vibes[index];
                      final isActive = selectedVibe == vibe.name;
                      return _VibeCard(
                        name: vibe.name,
                        icon: vibe.icon,
                        gradient: vibe.gradient,
                        isActive: isActive,
                        onTap: () {
                          ref.read(selectedExploreVibeProvider.notifier).state =
                              isActive ? null : vibe.name;
                        },
                      );
                    },
                  ),
                ),
              ],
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
                  Text(
                    selectedVibe != null
                        ? '$selectedVibe near you'
                        : 'Near you',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),

          const SliverToBoxAdapter(child: SizedBox(height: 12)),

          // Content: location gate → loading → places or empty
          if (!hasLocation)
            SliverToBoxAdapter(
              child: _LocationPrompt(
                onEnable: () {
                  // Trigger the location stream by watching the provider.
                  // The provider auto-subscribes when consumed.
                  ref.read(userPositionStreamProvider);
                },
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
                return SliverPadding(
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
              error: (_, __) => SliverToBoxAdapter(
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

          // Plan a trip CTA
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
                      Icons.travel_explore_rounded,
                      size: 32,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Found something you like?',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Plan a full trip with AI-powered route discovery.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 14),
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
  const _VibeData(this.name, this.icon, this.gradient);
  final String name;
  final IconData icon;
  final LinearGradient gradient;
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
  ),
  _VibeData(
    'Adventure',
    Icons.terrain_rounded,
    LinearGradient(
      colors: [Color(0xFFE65100), Color(0xFFBF360C)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ),
  ),
  _VibeData(
    'Scenic',
    Icons.landscape_rounded,
    LinearGradient(
      colors: [Color(0xFF00897B), Color(0xFF004D40)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ),
  ),
  _VibeData(
    'Foodie',
    Icons.restaurant_rounded,
    LinearGradient(
      colors: [Color(0xFFE37400), Color(0xFFC16200)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ),
  ),
  _VibeData(
    'Heritage',
    Icons.fort_rounded,
    LinearGradient(
      colors: [Color(0xFF5D4037), Color(0xFF3E2723)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ),
  ),
  _VibeData(
    'Nature',
    Icons.park_rounded,
    LinearGradient(
      colors: [Color(0xFF388E3C), Color(0xFF1B5E20)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    ),
  ),
];

// ---------------------------------------------------------------------------
// Vibe card
// ---------------------------------------------------------------------------

class _VibeCard extends StatelessWidget {
  const _VibeCard({
    required this.name,
    required this.icon,
    required this.gradient,
    required this.isActive,
    required this.onTap,
  });

  final String name;
  final IconData icon;
  final LinearGradient gradient;
  final bool isActive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        width: 110,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          gradient: gradient,
          borderRadius: BorderRadius.circular(18),
          border: isActive
              ? Border.all(color: Colors.white, width: 2.5)
              : null,
          boxShadow: isActive
              ? [
                  BoxShadow(
                    color: gradient.colors.first.withAlpha(80),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Icon(icon, color: Colors.white.withAlpha(220), size: 24),
            Text(
              name,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 13,
                letterSpacing: -0.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Place card (grid item)
// ---------------------------------------------------------------------------

class _PlaceCard extends ConsumerWidget {
  const _PlaceCard({required this.place});

  final Map<String, dynamic> place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final placesService = ref.watch(placesServiceProvider);

    final name = place['name'] as String? ?? 'Unknown';
    final rating = place['rating'] as double?;
    final ratingsTotal = place['user_ratings_total'] as int?;
    final photos = place['photos'] as List<dynamic>?;
    final types = place['types'] as List<dynamic>? ?? const [];

    String? photoUrl;
    if (photos != null && photos.isNotEmpty) {
      final ref = (photos.first as Map<String, dynamic>)['photo_reference'];
      if (ref is String && ref.isNotEmpty) {
        photoUrl = placesService.getPlacePhotoUrl(
          photoReference: ref,
          maxWidth: 400,
        );
      }
    }

    final category = _inferDisplayCategory(types.cast<String>());

    return GestureDetector(
      onTap: () {
        // Navigate to home tab with this place in mind — for now just show
        // a quick info snackbar; deep-linking to trip create comes later.
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(name),
            action: SnackBarAction(
              label: 'Plan trip',
              onPressed: () =>
                  StatefulNavigationShell.of(context).goBranch(0),
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      },
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: colorScheme.outlineVariant.withAlpha(60)),
          boxShadow: [
            BoxShadow(
              color: colorScheme.shadow.withAlpha(8),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Photo
            Expanded(
              flex: 3,
              child: ClipRRect(
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(16)),
                child: photoUrl != null
                    ? CachedNetworkImage(
                        imageUrl: photoUrl,
                        fit: BoxFit.cover,
                        width: double.infinity,
                        placeholder: (_, __) => Container(
                          color: colorScheme.surfaceContainerHighest,
                          child: Center(
                            child: Icon(
                              Icons.image_rounded,
                              color: colorScheme.onSurfaceVariant.withAlpha(60),
                            ),
                          ),
                        ),
                        errorWidget: (_, __, ___) => Container(
                          color: colorScheme.surfaceContainerHighest,
                          child: Center(
                            child: Icon(
                              Icons.landscape_rounded,
                              color: colorScheme.onSurfaceVariant.withAlpha(80),
                              size: 28,
                            ),
                          ),
                        ),
                      )
                    : Container(
                        color: colorScheme.surfaceContainerHighest,
                        child: Center(
                          child: Icon(
                            Icons.landscape_rounded,
                            color: colorScheme.onSurfaceVariant.withAlpha(80),
                            size: 28,
                          ),
                        ),
                      ),
              ),
            ),
            // Info
            Expanded(
              flex: 2,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                    ),
                    const Spacer(),
                    Row(
                      children: [
                        if (rating != null) ...[
                          Icon(
                            Icons.star_rounded,
                            size: 14,
                            color: AppTheme.terracotta,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            rating.toStringAsFixed(1),
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: colorScheme.onSurface,
                            ),
                          ),
                          if (ratingsTotal != null) ...[
                            const SizedBox(width: 2),
                            Text(
                              '(${_compactCount(ratingsTotal)})',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ],
                        const Spacer(),
                        if (category != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer.withAlpha(80),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              category,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontSize: 9,
                                fontWeight: FontWeight.w600,
                                color: colorScheme.primary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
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
