import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/features/ai/data/ai_repository.dart';
import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/data/route_discovery_service.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/plans/data/plan_adoption_service.dart';
import 'package:travelino/features/plans/data/plan_promotion_service.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';

/// Auto-pilot: turns a lightweight [PlanTeaser] into a full, materialized trip.
///
/// Chains the existing pipeline end to end — create a single-destination trip,
/// radially discover the city's top places, stream-generate the itinerary, then
/// materialize the stops — behind a single "Crafting your {City} trip…" screen,
/// landing the user in the (editable) trip detail.
class TeaserGenerateScreen extends ConsumerStatefulWidget {
  const TeaserGenerateScreen({super.key, required this.teaser});

  final PlanTeaser teaser;

  @override
  ConsumerState<TeaserGenerateScreen> createState() =>
      _TeaserGenerateScreenState();
}

enum _Stage { setup, discover, generate, finalize, done, error }

class _TeaserGenerateScreenState extends ConsumerState<TeaserGenerateScreen> {
  _Stage _stage = _Stage.setup;
  String? _createdTripId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _craft());
  }

  Future<void> _craft() async {
    final teaser = widget.teaser;
    try {
      setState(() => _stage = _Stage.setup);

      // 1. Create a single-destination trip (start == end == city).
      final userId = ref.read(supabaseUserIdProvider);
      if (userId == null) {
        throw StateError('Must be signed in to build a plan');
      }
      final now = DateTime.now();
      final cityPoint = LatLng(teaser.cityLat, teaser.cityLng);
      final draft = Trip(
        id: const Uuid().v4(),
        userId: userId,
        title: teaser.title,
        startLocationName: teaser.cityName,
        startLat: teaser.cityLat,
        startLng: teaser.cityLng,
        endLocationName: teaser.cityName,
        endLat: teaser.cityLat,
        endLng: teaser.cityLng,
        budgetSpent: 0,
        status: 'planned',
        vibeTags: teaser.vibeTags,
        stayPreference: teaser.durationDays > 1 ? 'with' : 'without',
        durationDays: teaser.durationDays,
        currency: teaser.currency,
        createdAt: now,
        updatedAt: now,
      );
      final trip = await ref.read(tripRepositoryProvider).createTrip(draft);
      _createdTripId = trip.id;

      // 2. Discover places around the city (radial — origin == destination).
      if (!mounted) return;
      setState(() => _stage = _Stage.discover);
      final discovery =
          await ref.read(routeDiscoveryServiceProvider).discoverAlongRoute(
                origin: cityPoint,
                destination: cityPoint,
                vibeTags: teaser.vibeTags,
              );
      final selected = _topPlaces(discovery.places, 12);
      if (selected.isEmpty) {
        throw StateError('No places found near ${teaser.cityName}');
      }
      final route = discovery.routes.isNotEmpty
          ? discovery.routes.first
          : _fallbackRoute(cityPoint);

      // 3. Generate the itinerary (stream → keep the final plan).
      if (!mounted) return;
      setState(() => _stage = _Stage.generate);
      Map<String, dynamic>? plan;
      await for (final partial
          in ref.read(aiRepositoryProvider).generatePlanStream(
        trip: trip,
        stops: const <Stop>[],
        route: route,
        selectedPlaces: selected,
        vibeTags: teaser.vibeTags,
      )) {
        plan = partial;
      }
      if (plan == null || (plan['timeline'] as List?)?.isEmpty != false) {
        throw StateError('Could not generate a plan');
      }

      // 4. Materialize stops from the itinerary.
      if (!mounted) return;
      setState(() => _stage = _Stage.finalize);
      final (placeIdLookup, photoUrlLookup) = _buildLookups(selected);
      await ref.read(planApplicationServiceProvider).applyItinerary(
            trip: trip,
            itinerary: plan,
            placeIdLookup: placeIdLookup,
            photoUrlLookup: photoUrlLookup,
          );

      // Persist the itinerary onto the trip. generatePlanStream also writes this
      // in the background (unawaited), but doing it here — and awaiting it —
      // guarantees the Plan view doesn't open to an empty "No Plan Yet" state.
      try {
        await ref
            .read(tripDetailRepositoryProvider)
            .updateTrip(trip.copyWith(aiItinerary: plan));
      } catch (_) {
        // Non-fatal: the background persist will still land the itinerary.
      }

      ref.invalidate(recentTripsProvider);
      ref.invalidate(tripStopsProvider(trip.id));
      ref.invalidate(tripDetailProvider(trip.id));

      // 4b. Promote into the shared "Trending near you" tier (best-effort —
      // must never block the user reaching their trip). Linking the trip to the
      // promoted template lets completion_count accrue via the trips trigger.
      final templateId =
          await ref.read(planPromotionServiceProvider).promoteFromGeneration(
                teaser: teaser,
                itinerary: plan,
                places: selected,
              );
      if (templateId != null) {
        try {
          await ref
              .read(tripDetailRepositoryProvider)
              .setTripTemplate(trip.id, templateId);
        } catch (_) {
          // Non-fatal: the template is published; the link just won't bump
          // completion_count for this trip.
        }
      }

      // 5. Land in trip detail.
      if (!mounted) return;
      setState(() => _stage = _Stage.done);
      context.go('/trip/${trip.id}');
    } catch (_) {
      if (!mounted) return;
      setState(() => _stage = _Stage.error);
    }
  }

  /// Ranks discovered places by review-weighted rating and takes the top [n].
  /// Rating is weighted by log of review volume so a well-loved, well-reviewed
  /// spot beats a lone 5★/1-review outlier.
  List<DiscoveredPlace> _topPlaces(List<DiscoveredPlace> places, int n) {
    double score(DiscoveredPlace p) {
      final rating = p.rating ?? 0;
      final reviews = (p.userRatingsTotal ?? 0).toDouble();
      final weight = reviews > 0 ? math.log(reviews) / math.ln10 : 0;
      return rating * (1 + weight);
    }

    final ranked = [...places]..sort((a, b) => score(b).compareTo(score(a)));
    return ranked.take(n).toList();
  }

  RouteOption _fallbackRoute(LatLng city) => RouteOption(
        index: 0,
        polylinePoints: [city],
        distance: '0 km',
        duration: '0 mins',
        summary: 'City Stay',
        distanceKm: 0,
        durationMinutes: 0,
      );

  (Map<String, String>, Map<String, String>) _buildLookups(
    List<DiscoveredPlace> places,
  ) {
    final placesService = ref.read(placesServiceProvider);
    final placeIds = <String, String>{};
    final photos = <String, String>{};
    for (final dp in places) {
      final key = _normalizeName(dp.name);
      placeIds[key] = dp.placeId;
      if (dp.photoReference != null) {
        photos[key] = placesService.getPlacePhotoUrl(
          photoReference: dp.photoReference!,
          maxWidth: 800,
        );
      }
    }
    return (placeIds, photos);
  }

  String _normalizeName(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  @override
  Widget build(BuildContext context) {
    return BackToFallback(
      fallback: '/home',
      child: Scaffold(
        body: _stage == _Stage.error
            ? _ErrorView(
                cityName: widget.teaser.cityName,
                onRetry: _craft,
                onOpenTrip: _createdTripId != null
                    ? () => context.go('/trip/$_createdTripId')
                    : null,
                onHome: () => context.go('/home'),
              )
            : _ProgressView(teaser: widget.teaser, stage: _stage),
      ),
    );
  }
}

class _ProgressView extends StatelessWidget {
  const _ProgressView({required this.teaser, required this.stage});

  final PlanTeaser teaser;
  final _Stage stage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final steps = <String>[
      'Setting things up',
      'Finding the best spots in ${teaser.cityName}',
      'Building your day-by-day plan',
      'Adding your stops to the map',
    ];

    final current = switch (stage) {
      _Stage.setup => 0,
      _Stage.discover => 1,
      _Stage.generate => 2,
      _Stage.finalize => 3,
      _Stage.done => 4,
      _Stage.error => 0,
    };

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(teaser.emoji, style: const TextStyle(fontSize: 48)),
            const SizedBox(height: 16),
            Text(
              'Crafting your\n${teaser.cityName} trip…',
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w900,
                height: 1.1,
                letterSpacing: -0.5,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              teaser.title,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 36),
            for (var i = 0; i < steps.length; i++) ...[
              _StepRow(
                label: steps[i],
                done: i < current,
                active: i == current,
              ),
              if (i < steps.length - 1) const SizedBox(height: 18),
            ],
          ],
        ),
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.label,
    required this.done,
    required this.active,
  });

  final String label;
  final bool done;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = done || active
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4);

    Widget leading;
    if (done) {
      leading = Icon(Icons.check_circle_rounded, color: color, size: 24);
    } else if (active) {
      leading = SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 2.4, color: color),
      );
    } else {
      leading = Icon(Icons.circle_outlined, color: color, size: 24);
    }

    return Row(
      children: [
        SizedBox(width: 24, child: Center(child: leading)),
        const SizedBox(width: 14),
        Expanded(
          child: Text(
            label,
            style: theme.textTheme.bodyLarge?.copyWith(
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: done || active
                  ? theme.colorScheme.onSurface
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({
    required this.cityName,
    required this.onRetry,
    required this.onHome,
    this.onOpenTrip,
  });

  final String cityName;
  final VoidCallback onRetry;
  final VoidCallback onHome;
  final VoidCallback? onOpenTrip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(Icons.cloud_off_rounded,
                size: 56, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 20),
            Text(
              "Couldn't build your $cityName trip",
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'The AI servers may be busy. Please try again.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 28),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Try again'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
                backgroundColor: AppTheme.terracotta,
              ),
            ),
            if (onOpenTrip != null) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: onOpenTrip,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(52),
                ),
                child: const Text('Open the trip anyway'),
              ),
            ],
            const SizedBox(height: 12),
            TextButton(onPressed: onHome, child: const Text('Back to home')),
          ],
        ),
      ),
    );
  }
}
