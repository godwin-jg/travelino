import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/presentation/providers/ai_providers.dart';
import 'package:travelino/features/ai/presentation/widgets/ai_loading_indicator.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_timeline_card.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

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

class _PlanGeneratorScreenState extends ConsumerState<PlanGeneratorScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shimmerController;
  bool _isApplying = false;
  DateTime? _generateStartTime;
  int _estimatedSeconds = 25;

  late final Set<String> _vibeSelections;
  String _selectedPace = 'Moderate';

  static const _vibeOptions = [
    'Adventure', 'Spiritual', 'Scenic',
    'Foodie', 'Budget', 'Offbeat',
  ];

  static const _paceOptions = ['Relaxed', 'Moderate', 'Full'];

  @override
  void initState() {
    super.initState();
    _vibeSelections = widget.vibeTags.toSet();
    _shimmerController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(planGeneratorProvider(widget.trip.id).notifier).clearPlan();
      }
    });
  }

  @override
  void dispose() {
    _shimmerController.dispose();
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
      _generateStartTime = DateTime.now();
      _estimatedSeconds = estimated;
    });

    await ref
        .read(planGeneratorProvider(widget.trip.id).notifier)
        .generatePlan(
          trip: widget.trip,
          stops: widget.stops,
          vehicle: widget.vehicle,
          route: route,
          selectedPlaces: places,
          vibeTags: [..._vibeSelections, 'Pace: $_selectedPace'],
        );

    stopwatch.stop();
    final plan = ref.read(planGeneratorProvider(widget.trip.id)).valueOrNull;
    final timelineLen = (plan?['timeline'] as List?)?.length ?? 0;
    debugPrint(
      '[Perf][PlanGenerate] done trip=${widget.trip.id} elapsedMs=${stopwatch.elapsedMilliseconds} timelineEvents=$timelineLen',
    );

    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _applyToTrip(Map<String, dynamic> plan) async {
    if (_isApplying) return;
    setState(() => _isApplying = true);
    final totalStopwatch = Stopwatch()..start();

    try {
      final placesService = ref.read(placesServiceProvider);
      final photoLookup = <String, String>{};
      final placeIdLookup = <String, String>{};
      for (final dp in (widget.selectedPlaces ?? <DiscoveredPlace>[])) {
        final key = dp.name
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (dp.photoReference != null) {
          photoLookup[key] = placesService.getPlacePhotoUrl(
            photoReference: dp.photoReference!,
            maxWidth: 800,
          );
        }
        placeIdLookup[key] = dp.placeId;
      }

      final applyStopwatch = Stopwatch()..start();
      final result = await ref.read(planApplicationServiceProvider).applyItinerary(
            trip: widget.trip,
            itinerary: plan,
            placeIdLookup: placeIdLookup,
            photoUrlLookup: photoLookup,
          );
      applyStopwatch.stop();
      ref.invalidate(recentTripsProvider);
      debugPrint(
        '[Perf][PlanApply] applyItinerary trip=${widget.trip.id} added=${result.addedStops} reused=${result.reusedStops} total=${result.totalPlannedStops} elapsedMs=${applyStopwatch.elapsedMilliseconds}',
      );

      if (mounted) {
        ref.invalidate(tripStopsProvider(widget.trip.id));
        ref.invalidate(tripPlanningProvider(widget.trip.id));
        final message = result.alreadySaved
            ? 'Route already saved. Review it below.'
            : 'Route saved and optimized.';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );

        // Save first, then land on the plan review screen with a clear
        // next step: open the map when the user is ready to drive.
        context.go('/trip/${widget.trip.id}/plan');
      }
      totalStopwatch.stop();
      debugPrint(
        '[Perf][PlanApply] done trip=${widget.trip.id} elapsedMs=${totalStopwatch.elapsedMilliseconds}',
      );
    } catch (e) {
      totalStopwatch.stop();
      debugPrint(
        '[Perf][PlanApply] failed trip=${widget.trip.id} elapsedMs=${totalStopwatch.elapsedMilliseconds} error=$e',
      );
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(
          const SnackBar(
            content: Text('Could not save this route. Please try again.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isApplying = false);
    }
  }

  Widget _buildCurateOptions(ThemeData theme, ColorScheme colorScheme) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withAlpha(80),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.tune_rounded, size: 18, color: colorScheme.primary),
              const SizedBox(width: 8),
              Text('Curate Your Plan', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 16),
          Text('Trip Pace', style: theme.textTheme.labelMedium),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: _paceOptions.map((p) => ButtonSegment(value: p, label: Text(p))).toList(),
            selected: {_selectedPace},
            onSelectionChanged: (set) => setState(() => _selectedPace = set.first),
            style: SegmentedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              textStyle: theme.textTheme.labelSmall,
            ),
            showSelectedIcon: false,
          ),
          const SizedBox(height: 20),
          Text('Vibes (optional)', style: theme.textTheme.labelMedium),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _vibeOptions.map((vibe) {
              final isVSelected = _vibeSelections.contains(vibe);
              return FilterChip(
                label: Text(
                  vibe,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: isVSelected ? colorScheme.primary : colorScheme.onSurfaceVariant,
                    fontWeight: isVSelected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
                selected: isVSelected,
                onSelected: (v) {
                  setState(() {
                    if (v) {
                      _vibeSelections.add(vibe);
                    } else {
                      _vibeSelections.remove(vibe);
                    }
                  });
                },
                showCheckmark: false,
                side: BorderSide.none,
                backgroundColor: colorScheme.surface,
                selectedColor: colorScheme.primary.withAlpha(30),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final planState = ref.watch(planGeneratorProvider(widget.trip.id));

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar.large(
            title: const Text('Building Your Plan'),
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
            ],
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _TripSummaryCard(
                    trip: widget.trip,
                    stopsCount:
                        (widget.selectedPlaces?.length ?? widget.stops.length),
                    vehicle: widget.vehicle,
                  ),
                  const SizedBox(height: 24),
                  planState.when(
                    data: (plan) {
                      if (plan == null) {
                        return TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0, end: 1),
                          duration: const Duration(milliseconds: 500),
                          curve: Curves.easeOutCubic,
                          builder: (context, value, child) {
                            return Opacity(
                              opacity: value,
                              child: Transform.translate(
                                offset: Offset(0, 30 * (1 - value)),
                                child: child,
                              ),
                            );
                          },
                          child: Column(
                            children: [
                              _buildCurateOptions(theme, colorScheme),
                              const SizedBox(height: 16),
                              _GenerateButton(
                                shimmerController: _shimmerController,
                                onGenerate: _generate,
                              ),
                            ],
                          ),
                        );
                      }

                      final isStreaming = ref.watch(isPlanStreamingProvider(widget.trip.id));

                      return Column(
                        children: [
                          _PlanResult(
                            plan: plan,
                            hasVehicle: widget.vehicle != null,
                            isApplying: _isApplying,
                            onRegenerate: isStreaming ? null : _generate,
                            onApply: isStreaming
                                ? null
                                : () => _applyToTrip(plan),
                          ),
                          if (isStreaming) ...[
                            const SizedBox(height: 16),
                            _StreamingIndicator(
                              estimatedSeconds: _estimatedSeconds,
                              startTime: _generateStartTime,
                              onCancel: () {
                                ref
                                    .read(planGeneratorProvider(widget.trip.id).notifier)
                                    .clearPlan();
                                setState(() {});
                              },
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
                                onPressed: () {
                                  ref
                                      .read(planGeneratorProvider(widget.trip.id).notifier)
                                      .clearPlan();
                                  setState(() {});
                                },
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
    );
  }
}

class _TripSummaryCard extends StatelessWidget {
  const _TripSummaryCard({
    required this.trip,
    required this.stopsCount,
    this.vehicle,
  });

  final Trip trip;
  final int stopsCount;
  final Vehicle? vehicle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colorScheme.primaryContainer.withAlpha(100),
            colorScheme.tertiaryContainer.withAlpha(60),
          ],
        ),
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(60)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Trip Summary',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 14),
          _SummaryRow(
            icon: Icons.trip_origin_rounded,
            label: 'From',
            value: trip.startLocationName,
            color: const Color(0xFF4CAF50),
          ),
          const SizedBox(height: 8),
          _SummaryRow(
            icon: Icons.flag_rounded,
            label: 'To',
            value: trip.endLocationName,
            color: const Color(0xFFE53935),
          ),
          const SizedBox(height: 8),
          _SummaryRow(
            icon: Icons.place_rounded,
            label: 'Stops',
            value: '$stopsCount selected',
            color: colorScheme.primary,
          ),
          if (trip.budget != null) ...[
            const SizedBox(height: 8),
            _SummaryRow(
              icon: Icons.account_balance_wallet_rounded,
              label: 'Budget',
              value: '₹${trip.budget!.toStringAsFixed(0)}',
              color: const Color(0xFFFF9800),
            ),
          ],
          if (vehicle != null) ...[
            const SizedBox(height: 8),
            _SummaryRow(
              icon: Icons.directions_car_rounded,
              label: 'Vehicle',
              value: '${vehicle!.name} (${vehicle!.mileageKmPerLiter} km/l)',
              color: colorScheme.secondary,
            ),
          ],
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: color.withAlpha(25),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: 16, color: color),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 50,
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w500,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

class _GenerateButton extends StatelessWidget {
  const _GenerateButton({
    required this.shimmerController,
    required this.onGenerate,
  });

  final AnimationController shimmerController;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Center(
      child: Column(
        children: [
          const SizedBox(height: 32),
          Icon(
            Icons.auto_awesome_rounded,
            size: 56,
            color: colorScheme.primary.withAlpha(150),
          ),
          const SizedBox(height: 16),
          AnimatedBuilder(
            animation: shimmerController,
            builder: (context, child) {
              return Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  gradient: LinearGradient(
                    begin: Alignment(-1.0 + 2.0 * shimmerController.value, 0),
                    end: Alignment(1.0 + 2.0 * shimmerController.value, 0),
                    colors: [
                      colorScheme.primary,
                      colorScheme.tertiary,
                      colorScheme.primary,
                    ],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: colorScheme.primary.withAlpha(60),
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: onGenerate,
                    borderRadius: BorderRadius.circular(16),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 36,
                        vertical: 16,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.auto_awesome_rounded,
                            color: colorScheme.onPrimary,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Text(
                            'Make My Journey',
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: colorScheme.onPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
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
    this.onRegenerate,
    this.onApply,
  });

  final Map<String, dynamic> plan;
  final bool hasVehicle;
  final bool isApplying;
  final VoidCallback? onRegenerate;
  final VoidCallback? onApply;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final summary = plan['route_summary'] as String? ?? '';
    final totalDist = plan['total_distance_km'] as num? ?? 0;
    final totalDrivingHrs = plan['total_driving_hours'] as num? ?? 0;
    final totalTripHrs = plan['total_trip_hours'] as num? ?? 0;
    final fuelCost = plan['fuel_cost_estimate'] as num?;
    final totalCost = plan['total_cost_estimate'] as num? ?? 0;
    final timeline = ((plan['timeline'] as List<dynamic>?) ?? const [])
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
    final warnings = (plan['warnings'] as List<dynamic>?) ?? [];
    final proTips = (plan['pro_tips'] as List<dynamic>?) ?? [];
    final prosCons = plan['pros_cons'] as Map<String, dynamic>?;
    final budgetBreakdown = plan['budget_breakdown'] as Map<String, dynamic>?;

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
          Container(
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
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 18,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Route Summary',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colorScheme.primary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(summary, style: theme.textTheme.bodyMedium),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],

        if (prosCons != null) ...[
          _ProsConsCard(
            pros: (prosCons['pros'] as List<dynamic>?)?.cast<String>() ?? [],
            cons: (prosCons['cons'] as List<dynamic>?)?.cast<String>() ?? [],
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
                value: '₹${fuelCost.toStringAsFixed(0)}',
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
              value: '₹${totalCost.toStringAsFixed(0)}',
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
          _AnimatedTimelineList(timeline: timeline),
        ],

        if (warnings.isNotEmpty) ...[
          const SizedBox(height: 24),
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
                ...warnings.map(
                  (w) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Icon(Icons.error_outline_rounded, 
                            size: 14, color: colorScheme.error.withAlpha(180)),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            w.toString(),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onErrorContainer,
                              height: 1.3,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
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
                ...proTips.map(
                  (t) => Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '• ',
                          style: TextStyle(
                            color: colorScheme.primary,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            t.toString(),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        if (budgetBreakdown != null) ...[
          const SizedBox(height: 24),
          _BudgetBreakdownCard(
            breakdown: budgetBreakdown,
            showFuel: hasVehicle,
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
                label: Text(isApplying ? 'Saving...' : 'Save Route'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _AnimatedTimelineList extends StatefulWidget {
  const _AnimatedTimelineList({required this.timeline});

  final List<Map<String, dynamic>> timeline;

  @override
  State<_AnimatedTimelineList> createState() => _AnimatedTimelineListState();
}

class _AnimatedTimelineListState extends State<_AnimatedTimelineList> {
  final _items = <Map<String, dynamic>>[];
  final _dayStartKeys = <int, GlobalKey>{};
  ScrollPosition? _scrollPosition;
  int? _stickyDay;
  bool _showStickyDay = false;

  @override
  void initState() {
    super.initState();
    _items.addAll(widget.timeline);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attachScrollListener();
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateStickyDay());
  }

  @override
  void dispose() {
    _detachScrollListener();
    super.dispose();
  }

  void _attachScrollListener() {
    final position = Scrollable.maybeOf(context)?.position;
    if (_scrollPosition == position) return;
    _detachScrollListener();
    _scrollPosition = position;
    _scrollPosition?.addListener(_updateStickyDay);
  }

  void _detachScrollListener() {
    _scrollPosition?.removeListener(_updateStickyDay);
    _scrollPosition = null;
  }

  void _updateStickyDay() {
    if (!mounted || _items.isEmpty) return;
    final listBox = context.findRenderObject() as RenderBox?;
    if (listBox == null || !listBox.hasSize) return;

    final listTop = listBox.localToGlobal(Offset.zero).dy;
    final listBottom = listTop + listBox.size.height;
    final viewportHeight = MediaQuery.of(context).size.height;
    final listVisible = listTop < viewportHeight && listBottom > 0;

    if (!listVisible) {
      if (_showStickyDay) {
        setState(() {
          _showStickyDay = false;
        });
      }
      return;
    }

    int? currentDay;
    final firstDay = (_items.first['day'] as int?) ?? 1;
    for (var i = 0; i < _items.length; i++) {
      final day = _items[i]['day'] as int?;
      if (day == null) continue;
      final isFirstInDay =
          i == 0 || day != (_items[i - 1]['day'] as int?);
      if (!isFirstInDay) continue;

      final key = _dayStartKeys[i];
      final rowBox = key?.currentContext?.findRenderObject() as RenderBox?;
      if (rowBox == null || !rowBox.hasSize) continue;
      final rowYInList =
          rowBox.localToGlobal(Offset.zero).dy - listTop;
      if (rowYInList <= 0) {
        currentDay = day;
      } else {
        break;
      }
    }
    currentDay ??= firstDay;

    if (_stickyDay != currentDay || !_showStickyDay) {
      setState(() {
        _stickyDay = currentDay;
        _showStickyDay = true;
      });
    }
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
    return Stack(
      children: [
        ListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: _items.length,
          itemBuilder: (context, index) {
            final event = _items[index];
            final isFirstInDay = index == 0 ||
                (event['day'] as int?) != (_items[index - 1]['day'] as int?);
            if (isFirstInDay && !_dayStartKeys.containsKey(index)) {
              _dayStartKeys[index] = GlobalKey();
            }
            final rowKey = isFirstInDay ? _dayStartKeys[index] : null;

            return KeyedSubtree(
              key: rowKey,
              child: PlanTimelineCard(
                time: event['time'] as String? ?? '',
                endTime: event['end_time'] as String?,
                title: event['title'] as String? ?? '',
                subtitle: event['subtitle'] as String?,
                type: event['type'] as String? ?? '',
                durationMinutes: event['duration_minutes'] as num?,
                distanceKm: event['distance_km'] as num?,
                costEstimate: event['cost_estimate'] as num?,
                roadInfo: event['road_info'] as String?,
                tip: event['tip'] as String?,
                isHiddenGem: event['is_hidden_gem'] as bool? ?? false,
                isFirst: index == 0,
                isLast: index == _items.length - 1,
                day: event['day'] as int?,
                isFirstInDay: isFirstInDay,
              ),
            );
          },
        ),
        if (_showStickyDay && _stickyDay != null)
          Positioned(
            top: 0,
            left: 0,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.fromLTRB(0, 2, 10, 6),
                color: Theme.of(context).scaffoldBackgroundColor.withAlpha(220),
                child: _StickyDayChip(day: _stickyDay!),
              ),
            ),
          ),
      ],
    );
  }
}

class _StickyDayChip extends StatelessWidget {
  const _StickyDayChip({required this.day});
  final int day;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: colorScheme.primary.withAlpha(30),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colorScheme.primary.withAlpha(70)),
      ),
      child: Text(
        'Day $day',
        style: theme.textTheme.labelMedium?.copyWith(
          color: colorScheme.primary,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _BudgetBreakdownCard extends StatelessWidget {
  const _BudgetBreakdownCard({required this.breakdown, this.showFuel = true});
  final Map<String, dynamic> breakdown;
  final bool showFuel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final fuel = (breakdown['fuel'] as num?)?.toDouble() ?? 0;
    final food = (breakdown['food'] as num?)?.toDouble() ?? 0;
    final entryFees = (breakdown['entry_fees'] as num?)?.toDouble() ?? 0;
    final tolls = (breakdown['tolls'] as num?)?.toDouble() ?? 0;
    final total = (breakdown['total'] as num?)?.toDouble() ?? 0;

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
            ),
          _BudgetRow(
            label: 'Food & Drinks',
            amount: food,
            color: const Color(0xFFFF9800),
          ),
          _BudgetRow(
            label: 'Entry Fees',
            amount: entryFees,
            color: colorScheme.tertiary,
          ),
          _BudgetRow(
            label: 'Tolls',
            amount: tolls,
            color: colorScheme.secondary,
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
                '₹${total.toStringAsFixed(0)}',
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
  });
  final String label;
  final double amount;
  final Color color;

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
            '₹${amount.toStringAsFixed(0)}',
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
                  ...pros.map((p) => Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('• ', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
                        Expanded(child: Text(p, style: theme.textTheme.bodySmall)),
                      ],
                    ),
                  )),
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
                  ...cons.map((c) => Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('• ', style: TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)),
                        Expanded(child: Text(c, style: theme.textTheme.bodySmall)),
                      ],
                    ),
                  )),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
