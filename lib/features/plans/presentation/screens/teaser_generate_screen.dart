import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/core/services/api_proxy.dart';
import 'package:travelino/core/services/gemini_service.dart';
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
///
/// Leaving before the trip is ready (confirmed back, or going home from the
/// error view) stops the pipeline and deletes the half-built trip.
class TeaserGenerateScreen extends ConsumerStatefulWidget {
  const TeaserGenerateScreen({super.key, required this.teaser});

  final PlanTeaser teaser;

  @override
  ConsumerState<TeaserGenerateScreen> createState() =>
      _TeaserGenerateScreenState();
}

enum _Stage { setup, discover, generate, finalize, done, error }

class _TeaserGenerateScreenState extends ConsumerState<TeaserGenerateScreen> {
  /// Ideas with a screen currently crafting them. A second screen for the
  /// same idea (double tap) closes itself instead of paying for the whole
  /// pipeline twice.
  static final _inFlight = <PlanTeaser>{};

  _Stage _stage = _Stage.setup;
  String? _createdTripId;

  /// Why the last attempt failed, when the error carries a user-facing
  /// reason (e.g. the API proxy's daily-limit message); null shows the
  /// generic text.
  String? _errorMessage;

  /// The last attempt hit a daily quota: a retry before it resets cannot
  /// succeed, so the error view offers none.
  bool _errorIsQuota = false;

  /// The user reached (or chose to open) the created trip — keep it.
  bool _keepTrip = false;

  /// This screen is closing on purpose; back is no longer intercepted.
  bool _leaving = false;

  /// Whether this screen registered [widget.teaser] in [_inFlight].
  bool _owner = false;

  /// Captured up front: cleanup runs after the widget is gone, when `ref`
  /// can no longer be used.
  late final ProviderContainer _container;

  /// The itinerary stream while it runs. Cancelled in dispose, so leaving
  /// stops the Gemini generation right away (and it is never saved).
  StreamSubscription<Map<String, dynamic>>? _planSubscription;

  /// Completes with the final plan, or null once the stream is cancelled.
  Completer<Map<String, dynamic>?>? _planDone;

  bool get _crafting =>
      !_leaving && _stage != _Stage.error && _stage != _Stage.done;

  @override
  void initState() {
    super.initState();
    _container = ProviderScope.containerOf(context, listen: false);
    if (_inFlight.contains(widget.teaser)) {
      _leaving = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) popOrGo(context, '/home');
      });
      return;
    }
    _inFlight.add(widget.teaser);
    _owner = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _craft());
  }

  @override
  void dispose() {
    if (_owner) _inFlight.remove(widget.teaser);
    _cancelGeneration();
    _discardUnfinishedTrip();
    super.dispose();
  }

  /// Stops a running itinerary stream and releases whoever awaits it.
  void _cancelGeneration() {
    final subscription = _planSubscription;
    _planSubscription = null;
    // An async* generator keeps running until its next yield after a
    // cancel, and an error it then throws completes cancel()'s future — the
    // user has left, so drop it rather than leave it uncaught.
    subscription?.cancel().ignore();
    final done = _planDone;
    _planDone = null;
    if (done != null && !done.isCompleted) done.complete(null);
  }

  /// Runs the itinerary stream to its end and returns the final plan (the
  /// stream only completes once the plan is saved). Null when the screen
  /// went away and [_cancelGeneration] cancelled it.
  Future<Map<String, dynamic>?> _generatePlan(
    Stream<Map<String, dynamic>> stream,
  ) {
    final done = Completer<Map<String, dynamic>?>();
    Map<String, dynamic>? latest;
    _planDone = done;
    _planSubscription = stream.listen(
      (partial) => latest = partial,
      onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      },
      onDone: () {
        if (!done.isCompleted) done.complete(latest);
      },
      cancelOnError: true,
    );
    return done.future.whenComplete(() {
      if (identical(_planDone, done)) {
        _planDone = null;
        _planSubscription = null;
      }
    });
  }

  /// Deletes the trip this screen created unless the user got to keep it, so
  /// abandoning the build never strands an empty "planned" trip.
  void _discardUnfinishedTrip() {
    final id = _createdTripId;
    if (id == null || _keepTrip) return;
    _createdTripId = null;
    final container = _container;
    unawaited(() async {
      try {
        await container.read(tripRepositoryProvider).deleteTrip(id);
        container.invalidate(recentTripsProvider);
      } catch (e) {
        debugPrint('[TeaserGenerate] could not discard trip $id: $e');
      }
    }());
  }

  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stop building this trip?'),
        content: const Text(
          "Your trip isn't ready yet. If you leave now, what's been set up so "
          'far will be discarded.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep building'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Stop'),
          ),
        ],
      ),
    );
    if (leave != true || !mounted || !_crafting) return;
    _leaving = true;
    popOrGo(context, '/home');
  }

  void _openTrip(String tripId) {
    _keepTrip = true;
    context.go('/trip/$tripId');
  }

  Future<void> _craft() async {
    final teaser = widget.teaser;
    // Read everything up front: every later step re-checks `mounted` and
    // bails out (dispose then discards the trip) once the user has left.
    final tripRepo = ref.read(tripRepositoryProvider);
    final discoveryService = ref.read(routeDiscoveryServiceProvider);
    final aiRepo = ref.read(aiRepositoryProvider);
    final applyService = ref.read(planApplicationServiceProvider);
    final detailRepo = ref.read(tripDetailRepositoryProvider);
    final promotion = ref.read(planPromotionServiceProvider);
    try {
      setState(() => _stage = _Stage.setup);

      // 1. Create a single-destination trip (start == end == city).
      final userId = ref.read(supabaseUserIdProvider);
      if (userId == null) {
        throw StateError('Must be signed in to build a plan');
      }
      final now = DateTime.now();
      final cityPoint = LatLng(teaser.cityLat, teaser.cityLng);
      // Reuse the trip created on a previous attempt so retrying after a
      // mid-pipeline failure doesn't orphan an empty "planned" trip on every
      // tap. applyItinerary dedupes stops by name, so re-running is safe.
      final draft = Trip(
        id: _createdTripId ?? const Uuid().v4(),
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
      final Trip trip;
      if (_createdTripId == null) {
        trip = await tripRepo.createTrip(draft);
        _createdTripId = trip.id;
        if (!mounted) {
          // Left while the trip was being created; dispose already ran.
          _discardUnfinishedTrip();
          return;
        }
      } else {
        // Already created on an earlier attempt — reuse it as-is.
        trip = draft;
      }

      // 2. Discover places around the city (radial — origin == destination).
      setState(() => _stage = _Stage.discover);
      final discovery = await discoveryService.discoverAlongRoute(
        origin: cityPoint,
        destination: cityPoint,
        vibeTags: teaser.vibeTags,
        // Stops paying for probes once the user has left.
        isCancelled: () => !mounted,
      );
      if (!mounted) return;
      final selected = _topPlaces(discovery.places, 12);
      if (selected.isEmpty) {
        throw StateError('No places found near ${teaser.cityName}');
      }
      final route = discovery.routes.isNotEmpty
          ? discovery.routes.first
          : _fallbackRoute(cityPoint);

      // 3. Generate the itinerary (stream → keep the final plan, which the
      // stream saves onto the trip before it completes). Leaving the screen
      // cancels the stream immediately.
      setState(() => _stage = _Stage.generate);
      final plan = await _generatePlan(aiRepo.generatePlanStream(
        trip: trip,
        stops: const <Stop>[],
        route: route,
        selectedPlaces: selected,
        vibeTags: teaser.vibeTags,
      ));
      if (!mounted) return;
      if (plan == null || (plan['timeline'] as List?)?.isEmpty != false) {
        throw StateError('Could not generate a plan');
      }

      // 4. Materialize stops from the itinerary. The plan is the new trip's
      // whole route; the discovered places resolve its events to real places.
      setState(() => _stage = _Stage.finalize);
      await applyService.applyItinerary(
        trip: trip,
        itinerary: plan,
        deselectUnplanned: true,
        knownPlaces: selected.map(PlanPlaceRef.fromDiscoveredPlace).toList(),
      );
      if (!mounted) return;

      ref.invalidate(recentTripsProvider);
      ref.invalidate(tripStopsProvider(trip.id));
      ref.invalidate(tripDetailProvider(trip.id));

      // 4b. Promote into the shared "Trending near you" tier (best-effort —
      // must never block the user reaching their trip). Linking the trip to the
      // promoted template lets completion_count accrue via the trips trigger.
      final templateId = await promotion.promoteFromGeneration(
        teaser: teaser,
        itinerary: plan,
        places: selected,
      );
      if (templateId != null) {
        try {
          await detailRepo.setTripTemplate(trip.id, templateId);
        } catch (_) {
          // Non-fatal: the template is published; the link just won't bump
          // completion_count for this trip.
        }
      }

      // 5. Land in trip detail.
      if (!mounted) return;
      setState(() => _stage = _Stage.done);
      _openTrip(trip.id);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.error;
        _errorMessage = _userFacingReason(e);
        _errorIsQuota = _isQuotaError(e);
      });
    }
  }

  /// The user-facing reason carried by [error], or null when it has none
  /// worth showing (the view then says the servers may be busy).
  static String? _userFacingReason(Object error) {
    if (error is PlaceSearchUnavailableException) return error.toString();
    final proxyError = RouteDiscoveryService.proxyErrorOf(error);
    if (proxyError != null) return proxyError.message;
    if (error is GeminiException && error.isProxyRefusal) return error.message;
    return null;
  }

  static bool _isQuotaError(Object error) =>
      (error is PlaceSearchUnavailableException && error.isQuotaExceeded) ||
      (error is GeminiException && error.isQuotaExceeded) ||
      RouteDiscoveryService.proxyErrorOf(error) is ApiQuotaExceededException;

  /// Ranks discovered places by review-weighted rating and takes the top [n].
  /// Rating is weighted by log of review volume so a well-loved, well-reviewed
  /// spot beats a lone 5★/1-review outlier.
  List<DiscoveredPlace> _topPlaces(List<DiscoveredPlace> places, int n) {
    // rankingRating / rankingReviewCount give places from our own OSM table
    // (no Google rating) their notability equivalents; with the raw rating
    // they all scored 0 and the picks were arbitrary.
    double score(DiscoveredPlace p) {
      final rating = p.rankingRating;
      final reviews = p.rankingReviewCount;
      final weight = reviews > 1 ? math.log(reviews) / math.ln10 : 0;
      return rating * (1 + weight);
    }

    // List.sort isn't stable: break ties by the incoming (ranked) order.
    final ranked = places.indexed.toList()
      ..sort((a, b) {
        final byScore = score(b.$2).compareTo(score(a.$2));
        return byScore != 0 ? byScore : a.$1.compareTo(b.$1);
      });
    return [for (final (_, place) in ranked.take(n)) place];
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    // While crafting, back asks before abandoning the build; afterwards it
    // behaves like every other screen.
    return PopScope(
      canPop: !_crafting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _crafting) _confirmLeave();
      },
      child: BackToFallback(
        fallback: '/home',
        canPopOverride: _crafting ? false : null,
        child: Scaffold(
          backgroundColor: _stage == _Stage.error
              ? null
              : (isDark ? AppTheme.darkGreen : theme.colorScheme.surface),
          body: _stage == _Stage.error
              ? _ErrorView(
                  cityName: widget.teaser.cityName,
                  message: _errorMessage,
                  onRetry: _errorIsQuota ? null : _craft,
                  onOpenTrip: _createdTripId != null
                      ? () => _openTrip(_createdTripId!)
                      : null,
                  onHome: () => context.go('/home'),
                )
              : _ProgressView(teaser: widget.teaser, stage: _stage),
        ),
      ),
    );
  }
}

class _ProgressView extends StatefulWidget {
  const _ProgressView({required this.teaser, required this.stage});

  final PlanTeaser teaser;
  final _Stage stage;

  @override
  State<_ProgressView> createState() => _ProgressViewState();
}

class _ProgressViewState extends State<_ProgressView> with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this, 
      duration: const Duration(seconds: 4),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final onSurfaceVariant = theme.colorScheme.onSurfaceVariant;

    final steps = <(String, IconData)>[
      ('Setting things up', Icons.auto_awesome_rounded),
      ('Finding the best spots in ${widget.teaser.cityName}', Icons.location_on_rounded),
      ('Building your day-by-day plan', Icons.edit_calendar_rounded),
      ('Adding your stops to the map', Icons.map_rounded),
    ];

    final current = switch (widget.stage) {
      _Stage.setup => 0,
      _Stage.discover => 1,
      _Stage.generate => 2,
      _Stage.finalize => 3,
      _Stage.done => 4,
      _Stage.error => 0,
    };

    return Stack(
      children: [
        // Top right glowing orb
        Positioned(
          top: -100,
          right: -50,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              return Container(
                width: 300 + (_controller.value * 50),
                height: 300 + (_controller.value * 50),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppTheme.limeGreen.withAlpha(isDark ? 30 : 15),
                  boxShadow: [
                    BoxShadow(
                      color: AppTheme.limeGreen.withAlpha(isDark ? 20 : 10),
                      blurRadius: 100,
                      spreadRadius: 50,
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        // Bottom left glowing orb
        Positioned(
          bottom: -100,
          left: -50,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              return Container(
                width: 250 + ((1 - _controller.value) * 50),
                height: 250 + ((1 - _controller.value) * 50),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppTheme.terracotta.withAlpha(isDark ? 30 : 15),
                  boxShadow: [
                    BoxShadow(
                      color: AppTheme.terracotta.withAlpha(isDark ? 20 : 10),
                      blurRadius: 100,
                      spreadRadius: 50,
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        // Content
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: isDark ? Colors.white.withAlpha(15) : Colors.black.withAlpha(10),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: isDark ? Colors.white.withAlpha(25) : Colors.black.withAlpha(20)),
                  ),
                  child: Text(widget.teaser.emoji, style: const TextStyle(fontSize: 42)),
                ),
                const SizedBox(height: 32),
                Text(
                  'Crafting your\n${widget.teaser.cityName} trip…',
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w900,
                    height: 1.1,
                    letterSpacing: -0.5,
                    color: onSurface,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  widget.teaser.title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 48),
                for (var i = 0; i < steps.length; i++) ...[
                  _StepRow(
                    label: steps[i].$1,
                    icon: steps[i].$2,
                    done: i < current,
                    active: i == current,
                  ),
                  if (i < steps.length - 1) const SizedBox(height: 24),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.label,
    required this.icon,
    required this.done,
    required this.active,
  });

  final String label;
  final IconData icon;
  final bool done;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isFuture = !done && !active;

    final color = done
        ? AppTheme.limeGreen
        : active
            ? colorScheme.primary
            : colorScheme.onSurfaceVariant.withAlpha(100);

    Widget leading;
    if (done) {
      leading = Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: AppTheme.limeGreen.withAlpha(25),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: AppTheme.limeGreen, size: 18),
      );
    } else if (active) {
      leading = Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: 32,
            height: 32,
            child: CircularProgressIndicator(
              strokeWidth: 2.5, 
              color: colorScheme.primary,
            ),
          ),
          Icon(icon, color: colorScheme.primary, size: 16),
        ],
      );
    } else {
      leading = Icon(icon, color: color, size: 24);
    }

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 400),
      opacity: isFuture ? 0.4 : 1.0,
      child: Row(
        children: [
          SizedBox(width: 36, child: Center(child: leading)),
          const SizedBox(width: 16),
          Expanded(
            child: AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 300),
              style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: active || done ? FontWeight.w700 : FontWeight.w500,
                    color: active || done ? colorScheme.onSurface : colorScheme.onSurfaceVariant,
                    fontSize: active ? 17 : 16,
                  ) ?? const TextStyle(),
              child: Text(label),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({
    required this.cityName,
    required this.onRetry,
    required this.onHome,
    this.message,
    this.onOpenTrip,
  });

  final String cityName;

  /// Null when a retry cannot help (a used-up daily quota).
  final VoidCallback? onRetry;
  final VoidCallback onHome;

  /// Why it failed; null shows the generic "servers may be busy" text.
  final String? message;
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
              message ?? 'The AI servers may be busy. Please try again.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 28),
            if (onRetry != null)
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
