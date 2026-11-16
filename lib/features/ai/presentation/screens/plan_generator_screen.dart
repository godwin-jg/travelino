import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/providers/profile_currency_provider.dart';
import 'package:travelino/core/services/analytics.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/presentation/providers/ai_providers.dart';
import 'package:travelino/features/ai/presentation/widgets/ai_content_report.dart';
import 'package:travelino/features/ai/presentation/widgets/ai_loading_indicator.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_timeline_card.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';

// Gemini output is untrusted: timeline fields may arrive as strings ("1",
// "45", "false") or floats (1.0). Read them tolerantly instead of hard casts
// that throw inside build.
num? _evNum(Object? v) {
  final n = v is num ? v : (v is String ? num.tryParse(v.trim()) : null);
  return n != null && n.isFinite ? n : null;
}
int? _evInt(Object? v) => _evNum(v)?.toInt();
String? _evStr(Object? v) => v?.toString();
bool _evBool(Object? v) =>
    v == true || (v is String && v.trim().toLowerCase() == 'true');
List<String> _evStrList(Object? v) =>
    v is List ? v.where((e) => e != null).map((e) => e.toString()).toList() : const [];

class PlanGeneratorScreen extends ConsumerStatefulWidget {
  const PlanGeneratorScreen({
    super.key,
    required this.trip,
    required this.stops,
    this.vehicle,
    this.discoveryResult,
    this.selectedPlaces,
    this.selectedRouteIndex,
    this.vibeTags = const [],
  });

  final Trip trip;
  final List<Stop> stops;
  final Vehicle? vehicle;
  final RouteDiscoveryResult? discoveryResult;
  final List<DiscoveredPlace>? selectedPlaces;
  final int? selectedRouteIndex;
  final List<String> vibeTags;

  @override
  ConsumerState<PlanGeneratorScreen> createState() =>
      _PlanGeneratorScreenState();
}

class _PlanGeneratorScreenState extends ConsumerState<PlanGeneratorScreen> {
  final _stickyDayNotifier = ValueNotifier<int?>(null);
  final _scrollTriggerNotifier = ValueNotifier<int>(0);
  bool _isApplying = false;
  // True after the user cancels, so the empty state offers "Generate again"
  // instead of a blank page.
  bool _cancelled = false;
  DateTime? _generateStartTime;
  int _estimatedSeconds = 25;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(planGeneratorProvider(widget.trip.id).notifier).clearPlan();
        _generate();
      }
    });
  }

  @override
  void dispose() {
    _stickyDayNotifier.dispose();
    _scrollTriggerNotifier.dispose();
    super.dispose();
  }

  RouteOption _getSelectedRoute() {
    final discovery = widget.discoveryResult;
    if (discovery != null && discovery.routes.isNotEmpty) {
      final idx = (widget.selectedRouteIndex ?? 0).clamp(
        0,
        discovery.routes.length - 1,
      );
      return discovery.routes[idx];
    }
    return const RouteOption(
      index: 0,
      polylinePoints: [],
      distance: 'unknown',
      duration: 'unknown',
      summary: 'Direct route',
      distanceKm: 0,
      durationMinutes: 0,
    );
  }

  int _computeEstimate(RouteOption route, List<DiscoveredPlace> places) {
    var est = 15;
    est += places.length * 2;
    if (route.distanceKm > 1000) {
      est += 10;
    } else if (route.distanceKm > 500) {
      est += 5;
    }
    if ((widget.trip.durationDays ?? 1) > 1) est += 5;
    return est.clamp(15, 50);
  }

  Future<void> _generate() async {
    final route = _getSelectedRoute();
    final places = widget.selectedPlaces ?? [];
    final estimated = _computeEstimate(route, places);
    final stopwatch = Stopwatch()..start();
    debugPrint(
      '[Perf][PlanGenerate] start trip=${widget.trip.id} places=${places.length} routeKm=${route.distanceKm.toStringAsFixed(1)} estSec=$estimated',
    );

    setState(() {
      _cancelled = false;
      _generateStartTime = DateTime.now();
      _estimatedSeconds = estimated;
    });

    // Returns the final plan only if this run completed (not cancelled,
    // superseded by Regenerate, or abandoned by leaving the screen).
    final plan = await ref
        .read(planGeneratorProvider(widget.trip.id).notifier)
        .generatePlan(
          trip: widget.trip,
          stops: widget.stops,
          vehicle: widget.vehicle,
          route: route,
          selectedPlaces: places,
          vibeTags: widget.vibeTags,
        );

    stopwatch.stop();
    final rawTimeline = plan?['timeline'];
    final timelineLen = rawTimeline is List ? rawTimeline.length : 0;
    debugPrint(
      '[Perf][PlanGenerate] done trip=${widget.trip.id} elapsedMs=${stopwatch.elapsedMilliseconds} timelineEvents=$timelineLen',
    );
    if (plan != null) {
      Analytics.planGenerated(
        tripId: widget.trip.id,
        stopCount: timelineLen,
        durationMs: stopwatch.elapsedMilliseconds,
      );
    }

    if (mounted) {
      setState(() {});
    }
  }

  /// Stops the in-flight generation (the notifier cancels the Gemini stream
  /// and ignores anything it still emits) and shows the "Generate again"
  /// state.
  void _cancelGeneration() {
    ref.read(planGeneratorProvider(widget.trip.id).notifier).clearPlan();
    setState(() => _cancelled = true);
  }

  Future<void> _applyToTrip(Map<String, dynamic> plan) async {
    if (_isApplying) return;
    setState(() => _isApplying = true);
    final totalStopwatch = Stopwatch()..start();
    // Captured up front: the cache invalidations below must still run if the
    // user backs out while the stops are being written (ref would throw).
    final container = ProviderScope.containerOf(context, listen: false);
    final tripId = widget.trip.id;

    try {
      final applyStopwatch = Stopwatch()..start();
      final result = await container.read(planApplicationServiceProvider).applyItinerary(
            trip: widget.trip,
            itinerary: plan,
            // A newly generated plan replaces the route.
            deselectUnplanned: true,
            // The places the plan was generated from: events resolve to them
            // by echoed place_id, name or coordinates, and new stops get
            // their place_id (never a local `existing_` key), key-less photo
            // and rating.
            knownPlaces: [
              for (final p in widget.selectedPlaces ?? const <DiscoveredPlace>[])
                PlanPlaceRef.fromDiscoveredPlace(p),
            ],
          );
      applyStopwatch.stop();
      // The itinerary itself was saved before the generator stream closed
      // (Start Trip is only enabled after that), so refetching the trip now
      // picks up the new ai_itinerary rather than the cached old one.
      container.invalidate(recentTripsProvider);
      container.invalidate(tripDetailProvider(tripId));
      container.invalidate(tripStopsProvider(tripId));
      container.invalidate(tripPlanningProvider(tripId));
      debugPrint(
        '[Perf][PlanApply] applyItinerary trip=$tripId added=${result.addedStops} reused=${result.reusedStops} total=${result.totalPlannedStops} elapsedMs=${applyStopwatch.elapsedMilliseconds}',
      );

      if (mounted) {
        final message = result.alreadySaved
            ? 'Route already saved. Review it below.'
            : 'Route saved.';
        ScaffoldMessenger.of(context).clearSnackBars();
        context.showSuccessToast(message);

        context.go('/trip/$tripId');
      }
      totalStopwatch.stop();
      debugPrint(
        '[Perf][PlanApply] done trip=$tripId elapsedMs=${totalStopwatch.elapsedMilliseconds}',
      );
    } catch (e) {
      totalStopwatch.stop();
      debugPrint(
        '[Perf][PlanApply] failed trip=$tripId elapsedMs=${totalStopwatch.elapsedMilliseconds} error=$e',
      );
      if (mounted) {
        context.showErrorToast('Could not save this route. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _isApplying = false);
    }
  }

  /// Reports the generated itinerary for moderation, with a snapshot of what
  /// the user sees (the saved plan can change afterwards).
  Future<void> _reportPlan(Map<String, dynamic> plan) async {
    await AiContentReport.start(
      context: context,
      ref: ref,
      kind: 'itinerary',
      subject: widget.trip.id,
      content: AiContentReport.itinerarySnapshot(plan),
      title: 'Report this plan',
      description: 'This itinerary was generated by AI. Our team will review '
          'it.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final planState = ref.watch(planGeneratorProvider(widget.trip.id));
    final profileCurrency = ref.watch(profileCurrencyProvider);
    final tripCurrency = widget.trip.currency ?? profileCurrency;

    return Scaffold(
      body: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification is ScrollUpdateNotification ||
                  notification is ScrollMetricsNotification) {
                _scrollTriggerNotifier.value++;
              }
              return false;
            },
            child: CustomScrollView(
        slivers: [
          SliverAppBar(
            pinned: true,
            title: const Text('Your Itinerary'),
            actions: [
              Container(
                margin: const EdgeInsets.only(right: 12),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: colorScheme.primaryContainer.withAlpha(120),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 14,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Powered by AI',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              // Play's AI-generated content policy: AI output must be
              // reportable from where it is shown. Only the finished plan
              // (what gets saved), not a streaming partial.
              if (planState.valueOrNull case final plan?
                  when !ref.watch(isPlanStreamingProvider(widget.trip.id)))
                PopupMenuButton<String>(
                  tooltip: 'More',
                  onSelected: (_) => _reportPlan(plan),
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'report',
                      child: ListTile(
                        leading: Icon(Icons.flag_outlined),
                        title: Text('Report AI content'),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ],
                ),
            ],
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  planState.when(
                    data: (plan) {
                      if (plan == null) {
                        return _cancelled
                            ? _CancelledState(onGenerate: _generate)
                            : const SizedBox.shrink();
                      }

                      final isStreaming = ref.watch(isPlanStreamingProvider(widget.trip.id));

                      return Column(
                        children: [
                          _PlanResult(
                            plan: plan,
                            hasVehicle: widget.vehicle != null,
                            isApplying: _isApplying,
                            stickyDayNotifier: _stickyDayNotifier,
                            scrollTriggerNotifier: _scrollTriggerNotifier,
                            onRegenerate: isStreaming ? null : _generate,
                            onApply: isStreaming
                                ? null
                                : () => _applyToTrip(plan),
                            currencyCode: tripCurrency,
                            profileCurrencyCode: profileCurrency,
                          ),
                          if (isStreaming) ...[
                            const SizedBox(height: 16),
                            _StreamingIndicator(
                              estimatedSeconds: _estimatedSeconds,
                              startTime: _generateStartTime,
                              onCancel: _cancelGeneration,
                            ),
                          ],
                        ],
                      );
                    },
                    loading: () {
                      final route = _getSelectedRoute();
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 60),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              AILoadingIndicator(
                                estimatedSeconds: _estimatedSeconds,
                                tripContext: TripContext(
                                  routeDistance: route.distance,
                                  placeCount:
                                      widget.selectedPlaces?.length ?? 0,
                                  vibeTags: widget.vibeTags,
                                  vehicleName: widget.vehicle?.name,
                                ),
                              ),
                              if (_generateStartTime != null) ...[
                                const SizedBox(height: 20),
                                _ElapsedTimer(
                                  startTime: _generateStartTime!,
                                  estimatedSeconds: _estimatedSeconds,
                                ),
                              ],
                              const SizedBox(height: 20),
                              TextButton(
                                onPressed: _cancelGeneration,
                                child: Text(
                                  'Cancel',
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurfaceVariant
                                            .withAlpha(120),
                                      ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                    error: (e, _) =>
                        _ErrorState(error: e.toString(), onRetry: _generate),
                  ),
                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        ],
          ),
          ),
          ValueListenableBuilder<int?>(
            valueListenable: _stickyDayNotifier,
            builder: (context, day, _) {
              if (day == null) return const SizedBox.shrink();
              return Positioned(
                top: MediaQuery.of(context).padding.top + kToolbarHeight + 8,
                left: 20,
                child: IgnorePointer(child: _AnimatedDayBadge(day: day)),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _PlanResult extends StatelessWidget {
  const _PlanResult({
    required this.plan,
    required this.hasVehicle,
    required this.isApplying,
    this.stickyDayNotifier,
    this.scrollTriggerNotifier,
    this.onRegenerate,
    this.onApply,
    this.currencyCode = 'USD',
    this.profileCurrencyCode = 'USD',
  });

  final Map<String, dynamic> plan;
  final bool hasVehicle;
  final bool isApplying;
  final ValueNotifier<int?>? stickyDayNotifier;
  final ValueNotifier<int>? scrollTriggerNotifier;
  final VoidCallback? onRegenerate;
  final VoidCallback? onApply;
  final String currencyCode;
  final String profileCurrencyCode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final summary = _evStr(plan['route_summary']) ?? '';
    final totalDist = _evNum(plan['total_distance_km']) ?? 0;
    final totalDrivingHrs = _evNum(plan['total_driving_hours']) ?? 0;
    final totalTripHrs = _evNum(plan['total_trip_hours']) ?? 0;
    final fuelCost = _evNum(plan['fuel_cost_estimate']);
    final rawBreakdown = plan['budget_breakdown'];
    final budgetBreakdown = rawBreakdown is Map
        ? rawBreakdown.map((k, v) => MapEntry(k.toString(), v))
        : null;
    // Derive the canonical total by summing breakdown components so the top
    // stat and the breakdown card always agree, regardless of what the model
    // returns in total_cost_estimate vs budget_breakdown.total.
    final num totalCost;
    if (budgetBreakdown != null) {
      final bdFuel = _evNum(budgetBreakdown['fuel']) ?? 0;
      final bdFood = _evNum(budgetBreakdown['food']) ?? 0;
      final bdEntry = _evNum(budgetBreakdown['entry_fees']) ?? 0;
      final bdTolls = _evNum(budgetBreakdown['tolls']) ?? 0;
      totalCost = bdFuel + bdFood + bdEntry + bdTolls;
    } else {
      totalCost = _evNum(plan['total_cost_estimate']) ?? 0;
    }
    final rawTimeline = plan['timeline'];
    final timeline = (rawTimeline is List ? rawTimeline : const [])
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
    final warnings = _evStrList(plan['warnings']);
    final proTips = _evStrList(plan['pro_tips']);
    final rawProsCons = plan['pros_cons'];
    final prosCons = rawProsCons is Map ? rawProsCons : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Celebrate completion
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: colorScheme.primary.withAlpha(20),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: colorScheme.primary.withAlpha(40)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.check_circle_rounded, color: colorScheme.primary, size: 16),
                const SizedBox(width: 8),
                Text(
                  'Expert Plan Created!',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),
        if (summary.isNotEmpty) ...[
          _CollapsibleRouteSummary(summary: summary),
          const SizedBox(height: 16),
        ],

        if (prosCons != null) ...[
          _ProsConsCard(
            pros: _evStrList(prosCons['pros']),
            cons: _evStrList(prosCons['cons']),
          ),
          const SizedBox(height: 20),
        ],

        Row(
          children: [
            Expanded(
              child: _StatCard(
                icon: Icons.straighten_rounded,
                value: '${totalDist.toStringAsFixed(0)} km',
                label: 'Distance',
                color: colorScheme.tertiary,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _StatCard(
                icon: Icons.directions_car_rounded,
                value: '${totalDrivingHrs.toStringAsFixed(1)}h',
                label: 'Driving',
                color: colorScheme.secondary,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _StatCard(
                icon: Icons.schedule_rounded,
                value: '${totalTripHrs.toStringAsFixed(1)}h',
                label: 'Total Trip',
                color: colorScheme.primary,
              ),
            ),
          ],
        ),
      const SizedBox(height: 8),
      Row(
        children: [
          if (hasVehicle && fuelCost != null) ...[
            Expanded(
              child: _StatCard(
                icon: Icons.local_gas_station_rounded,
                value: formatPrice(fuelCost, currencyCode: currencyCode, profileCurrencyCode: profileCurrencyCode),
                label: 'Fuel',
                color: const Color(0xFF607D8B),
              ),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            flex: hasVehicle && fuelCost != null ? 2 : 1,
            child: _StatCard(
              icon: Icons.account_balance_wallet_rounded,
              value: formatPrice(totalCost, currencyCode: currencyCode, profileCurrencyCode: profileCurrencyCode),
              label: 'Est. Total Cost',
              color: const Color(0xFFFF9800),
            ),
          ),
        ],
      ),

      if (timeline.isNotEmpty) ...[
        const SizedBox(height: 28),
          Row(
            children: [
              Text(
                'Your Itinerary',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Builder(
                builder: (_) {
                  const stopTypes = {'attraction', 'viewpoint', 'hidden_gem'};
                  final stopsCount = timeline
                      .where((e) => stopTypes.contains(e['type']))
                      .length;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          color: colorScheme.primaryContainer.withAlpha(100),
                        ),
                        child: Text(
                          '$stopsCount stops',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          color: colorScheme.secondaryContainer.withAlpha(100),
                        ),
                        child: Text(
                          '${timeline.length} events',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.secondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 16),
          _AnimatedTimelineList(
            timeline: timeline, 
            stickyDayNotifier: stickyDayNotifier, 
            scrollTriggerNotifier: scrollTriggerNotifier,
            currencyCode: currencyCode, 
            profileCurrencyCode: profileCurrencyCode,
          ),
        ],

        if (budgetBreakdown != null) ...[
          const SizedBox(height: 24),
          _BudgetBreakdownCard(
            breakdown: budgetBreakdown,
            showFuel: hasVehicle,
            currencyCode: currencyCode,
            profileCurrencyCode: profileCurrencyCode,
          ),
        ],

        if (proTips.isNotEmpty) ...[
          const SizedBox(height: 16),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: colorScheme.primary.withAlpha(10),
              border: Border.all(color: colorScheme.primary.withAlpha(30)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.lightbulb_rounded,
                      size: 20,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Expert Pro-Tips',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _CollapsibleBulletList(
                  items: proTips,
                  accentColor: colorScheme.primary,
                  bullet: Text(
                    '• ',
                    style: TextStyle(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  textStyle: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ],

        if (warnings.isNotEmpty) ...[
          const SizedBox(height: 16),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: colorScheme.errorContainer.withAlpha(40),
              border: Border.all(color: colorScheme.error.withAlpha(60), width: 1.5),
              boxShadow: [
                BoxShadow(
                  color: colorScheme.error.withAlpha(15),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: colorScheme.error,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.warning_amber_rounded,
                        size: 14,
                        color: colorScheme.onError,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'Safety Warnings',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: colorScheme.error,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _CollapsibleBulletList(
                  items: warnings,
                  accentColor: colorScheme.error,
                  bullet: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Icon(
                      Icons.error_outline_rounded,
                      size: 14,
                      color: colorScheme.error.withAlpha(180),
                    ),
                  ),
                  textStyle: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onErrorContainer,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],



        const SizedBox(height: 28),
        Row(
          children: [
            OutlinedButton(
              onPressed: isApplying ? null : onRegenerate,
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                minimumSize: const Size(54, 54),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              child: const Icon(Icons.refresh_rounded, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                onPressed: isApplying ? null : onApply,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 54),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: isApplying
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.map_rounded, size: 20),
                label: Text(isApplying ? 'Starting trip…' : 'Start Trip'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _CollapsibleRouteSummary extends StatefulWidget {
  const _CollapsibleRouteSummary({required this.summary});
  final String summary;

  @override
  State<_CollapsibleRouteSummary> createState() =>
      _CollapsibleRouteSummaryState();
}

class _CollapsibleRouteSummaryState extends State<_CollapsibleRouteSummary> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return GestureDetector(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: colorScheme.primaryContainer.withAlpha(60),
          border: Border.all(color: colorScheme.primary.withAlpha(40)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_awesome_rounded,
                    size: 18, color: colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  'Route Summary',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.primary,
                  ),
                ),
                const Spacer(),
                Icon(
                  _expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 18,
                  color: colorScheme.primary.withAlpha(160),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              widget.summary,
              style: theme.textTheme.bodyMedium,
              maxLines: _expanded ? null : 2,
              overflow:
                  _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

class _AnimatedTimelineList extends StatefulWidget {
  const _AnimatedTimelineList({
    required this.timeline,
    this.stickyDayNotifier,
    this.scrollTriggerNotifier,
    this.currencyCode = 'USD',
    this.profileCurrencyCode = 'USD',
  });

  final List<Map<String, dynamic>> timeline;
  final ValueNotifier<int?>? stickyDayNotifier;
  final ValueNotifier<int>? scrollTriggerNotifier;
  final String currencyCode;
  final String profileCurrencyCode;

  @override
  State<_AnimatedTimelineList> createState() => _AnimatedTimelineListState();
}

class _AnimatedTimelineListState extends State<_AnimatedTimelineList> {
  final _items = <Map<String, dynamic>>[];
  final _dayStartKeys = <int, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    _items.addAll(widget.timeline);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.scrollTriggerNotifier?.addListener(_updateStickyDay);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateStickyDay());
  }

  @override
  void dispose() {
    widget.scrollTriggerNotifier?.removeListener(_updateStickyDay);
    super.dispose();
  }

  void _updateStickyDay() {
    if (!mounted || _items.isEmpty) return;
    final listBox = context.findRenderObject() as RenderBox?;
    if (listBox == null || !listBox.hasSize) return;

    final mediaQuery = MediaQuery.of(context);
    final listTop = listBox.localToGlobal(Offset.zero).dy;
    final listBottom = listTop + listBox.size.height;
    final viewportHeight = mediaQuery.size.height;
    final listVisible = listTop < viewportHeight && listBottom > 0;

    if (!listVisible) {
      widget.stickyDayNotifier?.value = null;
      return;
    }

    // The chip is `Positioned` at AppBar-bottom + 8 and is ~32 px tall, so
    // its bottom edge sits at AppBar-bottom + 40. Switch the day when a
    // boundary crosses *that* line — anything earlier would leave the chip
    // floating over the summary/stats with no day actually behind it.
    final pillBottom = mediaQuery.padding.top + kToolbarHeight + 40;

    int? currentDay;
    for (var i = 0; i < _items.length; i++) {
      final day = _evInt(_items[i]['day']);
      if (day == null) continue;
      final isFirstInDay = i == 0 || day != _evInt(_items[i - 1]['day']);
      if (!isFirstInDay) continue;

      final key = _dayStartKeys[i];
      final rowBox = key?.currentContext?.findRenderObject() as RenderBox?;
      if (rowBox == null || !rowBox.hasSize) continue;
      final rowGlobalY = rowBox.localToGlobal(Offset.zero).dy;
      if (rowGlobalY <= pillBottom) {
        currentDay = day;
      } else {
        break;
      }
    }

    // No fallback. While the user is still on the summary / "Why this
    // works" / stats blocks above the itinerary, no day boundary has
    // reached the pill — the chip stays hidden instead of being forced
    // onto an out-of-context "Day 1" label.
    widget.stickyDayNotifier?.value = currentDay;
  }

  @override
  void didUpdateWidget(covariant _AnimatedTimelineList oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = widget.timeline.length != _items.length ||
        widget.timeline
            .asMap()
            .entries
            .any((e) => e.value.toString() != _items[e.key].toString());
    if (changed) {
      _items
        ..clear()
        ..addAll(widget.timeline);
      _dayStartKeys.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) => _updateStickyDay());
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: _items.length,
      itemBuilder: (context, index) {
        final event = _items[index];
        final day = _evInt(event['day']);
        final isFirstInDay =
            index == 0 || day != _evInt(_items[index - 1]['day']);
        if (isFirstInDay && !_dayStartKeys.containsKey(index)) {
          _dayStartKeys[index] = GlobalKey();
        }
        final rowKey = isFirstInDay ? _dayStartKeys[index] : null;

        return KeyedSubtree(
          key: rowKey,
          child: PlanTimelineCard(
            time: _evStr(event['time']) ?? '',
            endTime: _evStr(event['end_time']),
            title: _evStr(event['title']) ?? '',
            subtitle: _evStr(event['subtitle']),
            type: _evStr(event['type']) ?? '',
            durationMinutes: _evNum(event['duration_minutes']),
            distanceKm: _evNum(event['distance_km']),
            costEstimate: _evNum(event['cost_estimate']),
            roadInfo: _evStr(event['road_info']),
            tip: _evStr(event['tip']),
            isHiddenGem: _evBool(event['is_hidden_gem']),
            isFirst: index == 0,
            isLast: index == _items.length - 1,
            day: day,
            isFirstInDay: isFirstInDay,
            currencyCode: widget.currencyCode,
            profileCurrencyCode: widget.profileCurrencyCode,
          ),
        );
      },
    );
  }
}

class _AnimatedDayBadge extends StatefulWidget {
  const _AnimatedDayBadge({required this.day});
  final int day;

  @override
  State<_AnimatedDayBadge> createState() => _AnimatedDayBadgeState();
}

class _AnimatedDayBadgeState extends State<_AnimatedDayBadge> {
  int _prevDay = 0;

  @override
  void didUpdateWidget(_AnimatedDayBadge old) {
    super.didUpdateWidget(old);
    _prevDay = old.day;
  }

  @override
  Widget build(BuildContext context) {
    final forward = widget.day >= _prevDay;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 350),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, anim) {
        final isIncoming = (child.key as ValueKey<int>).value == widget.day;
        final inOffset = forward ? const Offset(0, 1) : const Offset(0, -1);
        final outOffset = forward ? const Offset(0, -1) : const Offset(0, 1);
        return FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: isIncoming ? inOffset : outOffset,
              end: Offset.zero,
            ).animate(anim),
            child: child,
          ),
        );
      },
      child: _StickyDayChip(key: ValueKey(widget.day), day: widget.day),
    );
  }
}

class _StickyDayChip extends StatelessWidget {
  const _StickyDayChip({super.key, required this.day});
  final int day;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(999),
      shadowColor: cs.shadow.withAlpha(80),
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: cs.primary.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.calendar_today_rounded, size: 14, color: cs.primary),
            const SizedBox(width: 6),
            Text(
              'Day $day',
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w800,
                color: cs.primary,
                letterSpacing: -0.2,
                height: 1.0,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BudgetBreakdownCard extends StatelessWidget {
  const _BudgetBreakdownCard({
    required this.breakdown,
    this.showFuel = true,
    this.currencyCode = 'USD',
    this.profileCurrencyCode = 'USD',
  });
  final Map<String, dynamic> breakdown;
  final bool showFuel;
  final String currencyCode;
  final String profileCurrencyCode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final fuel = _evNum(breakdown['fuel'])?.toDouble() ?? 0;
    final food = _evNum(breakdown['food'])?.toDouble() ?? 0;
    final entryFees = _evNum(breakdown['entry_fees'])?.toDouble() ?? 0;
    final tolls = _evNum(breakdown['tolls'])?.toDouble() ?? 0;
    final total = fuel + food + entryFees + tolls;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: colorScheme.surfaceContainerLow,
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(80)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.receipt_long_rounded,
                size: 18,
                color: colorScheme.onSurface,
              ),
              const SizedBox(width: 8),
              Text(
                'Budget Breakdown',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (showFuel)
            _BudgetRow(
              label: 'Fuel',
              amount: fuel,
              color: const Color(0xFF607D8B),
              currencyCode: currencyCode,
              profileCurrencyCode: profileCurrencyCode,
            ),
          _BudgetRow(
            label: 'Food & Drinks',
            amount: food,
            color: const Color(0xFFFF9800),
            currencyCode: currencyCode,
            profileCurrencyCode: profileCurrencyCode,
          ),
          _BudgetRow(
            label: 'Entry Fees',
            amount: entryFees,
            color: colorScheme.tertiary,
            currencyCode: currencyCode,
            profileCurrencyCode: profileCurrencyCode,
          ),
          _BudgetRow(
            label: 'Tolls',
            amount: tolls,
            color: colorScheme.secondary,
            currencyCode: currencyCode,
            profileCurrencyCode: profileCurrencyCode,
          ),
          const SizedBox(height: 8),
          Divider(color: colorScheme.outlineVariant.withAlpha(100)),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Estimated Total',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                formatPrice(total, currencyCode: currencyCode, profileCurrencyCode: profileCurrencyCode),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: colorScheme.primary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BudgetRow extends StatelessWidget {
  const _BudgetRow({
    required this.label,
    required this.amount,
    required this.color,
    this.currencyCode = 'USD',
    this.profileCurrencyCode = 'USD',
  });
  final String label;
  final double amount;
  final Color color;
  final String currencyCode;
  final String profileCurrencyCode;

  @override
  Widget build(BuildContext context) {
    if (amount <= 0) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(shape: BoxShape.circle, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Text(
            formatPrice(amount, currencyCode: currencyCode, profileCurrencyCode: profileCurrencyCode),
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.icon,
    required this.value,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String value;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: color.withAlpha(15),
        border: Border.all(color: color.withAlpha(40)),
      ),
      child: Column(
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(height: 6),
          Text(
            value,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: colorScheme.onSurface,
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
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.error, required this.onRetry});

  final String error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final message = _friendlyErrorMessage(error);

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Column(
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: 56,
              color: colorScheme.error,
            ),
            const SizedBox(height: 16),
            Text(
              'Failed to generate plan',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Try Again'),
            ),
          ],
        ),
      ),
    );
  }

  String _friendlyErrorMessage(String raw) {
    final message = raw.replaceFirst('GeminiException:', '').trim();
    final m = message.toLowerCase();
    if (m.contains('503') ||
        m.contains('unavailable') ||
        m.contains('high demand') ||
        m.contains('resource_exhausted') ||
        m.contains('429')) {
      return 'AI is experiencing high demand right now.\nPlease try again in a few seconds.';
    }
    if (m.contains('timed out') || m.contains('timeout')) {
      return 'The request timed out.\nPlease try again.';
    }
    if (m.contains('invalid plan format') || m.contains('parse')) {
      return 'We received an invalid response.\nPlease try again.';
    }
    return message.length > 220
        ? '${message.substring(0, 220)}...'
        : message;
  }
}

class _CancelledState extends StatelessWidget {
  const _CancelledState({required this.onGenerate});

  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Column(
          children: [
            Icon(
              Icons.pause_circle_outline_rounded,
              size: 56,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              'Generation cancelled',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onGenerate,
              icon: const Icon(Icons.auto_awesome_rounded, size: 18),
              label: const Text('Generate again'),
            ),
          ],
        ),
      ),
    );
  }
}

class _StreamingIndicator extends StatelessWidget {
  const _StreamingIndicator({
    required this.estimatedSeconds,
    this.startTime,
    required this.onCancel,
  });

  final int estimatedSeconds;
  final DateTime? startTime;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                'Building your plan...',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          if (startTime != null) ...[
            const SizedBox(height: 8),
            _ElapsedTimer(
              startTime: startTime!,
              estimatedSeconds: estimatedSeconds,
            ),
          ],
          const SizedBox(height: 8),
          TextButton(
            onPressed: onCancel,
            child: Text(
              'Cancel',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant.withAlpha(120),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ElapsedTimer extends StatefulWidget {
  const _ElapsedTimer({
    required this.startTime,
    required this.estimatedSeconds,
  });
  final DateTime startTime;
  final int estimatedSeconds;

  @override
  State<_ElapsedTimer> createState() => _ElapsedTimerState();
}

class _ElapsedTimerState extends State<_ElapsedTimer> {
  late final Timer _ticker;
  int _elapsedSeconds = 0;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {
          _elapsedSeconds = DateTime.now()
              .difference(widget.startTime)
              .inSeconds;
        });
      }
    });
  }

  @override
  void dispose() {
    _ticker.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final est = widget.estimatedSeconds;

    final String message;
    final Color color;

    if (_elapsedSeconds > est + 20) {
      message = 'This is taking a bit longer than usual — hang tight';
      color = colorScheme.error.withAlpha(180);
    } else if (_elapsedSeconds > est) {
      message = 'Almost there — putting finishing touches on your plan...';
      color = colorScheme.onSurfaceVariant;
    } else {
      message = '${_elapsedSeconds}s elapsed';
      color = colorScheme.onSurfaceVariant.withAlpha(120);
    }

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      child: Text(
        message,
        key: ValueKey(message),
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(color: color),
      ),
    );
  }
}

class _ProsConsCard extends StatelessWidget {
  const _ProsConsCard({required this.pros, required this.cons});
  final List<String> pros;
  final List<String> cons;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      width: double.infinity,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: colorScheme.surface,
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(50)),
      ),
      child: Column(
        children: [
          if (pros.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              color: Colors.green.withAlpha(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.thumb_up_alt_rounded, size: 16, color: Colors.green),
                      const SizedBox(width: 8),
                      Text(
                        'Why this plan works',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: Colors.green.shade800,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _CollapsibleBulletList(
                    items: pros,
                    accentColor: Colors.green.shade800,
                    bullet: const Text('• ', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
                    textStyle: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          if (pros.isNotEmpty && cons.isNotEmpty)
            Divider(height: 1, color: colorScheme.outlineVariant.withAlpha(50)),
          if (cons.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              color: Colors.orange.withAlpha(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.info_outline_rounded, size: 16, color: Colors.orange),
                      const SizedBox(width: 8),
                      Text(
                        'Keep in mind',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: Colors.orange.shade900,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _CollapsibleBulletList(
                    items: cons,
                    accentColor: Colors.orange.shade900,
                    bullet: const Text('• ', style: TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)),
                    textStyle: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Reusable Collapsible Bullet List Component
// ---------------------------------------------------------------------------
class _CollapsibleBulletList extends StatefulWidget {
  const _CollapsibleBulletList({
    required this.items,
    required this.accentColor,
    this.bullet,
    this.textStyle,
  });

  final List<dynamic> items;
  final Widget? bullet;
  final TextStyle? textStyle;
  final Color accentColor;

  @override
  State<_CollapsibleBulletList> createState() => _CollapsibleBulletListState();
}

class _CollapsibleBulletListState extends State<_CollapsibleBulletList> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = widget.items.length;
    final showCount = _expanded ? total : (total > 3 ? 3 : total);
    final hasMore = total > 3;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ...List.generate(showCount, (index) {
          final item = widget.items[index].toString();
          return Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                widget.bullet ??
                    Text(
                      '• ',
                      style: TextStyle(
                        color: widget.accentColor,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    item,
                    style: widget.textStyle ?? theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          );
        }),
        if (hasMore) ...[
          const SizedBox(height: 2),
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _expanded ? 'Show less' : 'Show ${total - 3} more',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: widget.accentColor,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _expanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 14,
                    color: widget.accentColor,
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}
