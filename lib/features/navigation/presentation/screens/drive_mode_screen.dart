import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/widgets/bottom_action_bar.dart';

class DriveModeScreen extends ConsumerStatefulWidget {
  const DriveModeScreen({
    super.key,
    required this.tripId,
    this.loopOriginLat,
    this.loopOriginLng,
    this.loopOriginLabel,
  });

  final String tripId;
  final double? loopOriginLat;
  final double? loopOriginLng;
  final String? loopOriginLabel;

  @override
  ConsumerState<DriveModeScreen> createState() => _DriveModeScreenState();
}

class _DriveModeScreenState extends ConsumerState<DriveModeScreen> {
  Set<String> _visitedStops = {};
  int _activeLegIndex = 0;
  int _lastLaunchedLegIndex = -1;
  static const int _maxWaypointsPerLeg = 9;

  late final AppLifecycleListener _lifecycleListener;

  // Segments cached from the last build so the lifecycle callback can access
  // them without needing a build context.
  List<_NavigationLeg> _cachedLegs = [];

  String get _prefsKey => 'visited_stops_${widget.tripId}';

  @override
  void initState() {
    super.initState();
    _loadVisited();
    _lifecycleListener = AppLifecycleListener(onResume: _onAppResumed);
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  Future<void> _loadVisited() async {
    // Load from local prefs first for instant UI, then sync from Supabase.
    final prefs = await SharedPreferences.getInstance();
    final localSaved = prefs.getStringList(_prefsKey) ?? [];
    if (mounted) setState(() => _visitedStops = localSaved.toSet());

    try {
      final client = ref.read(supabaseClientProvider);
      final userId = client.auth.currentUser?.id;
      if (userId == null) return;
      final rows = await client
          .from('stop_visits')
          .select('stop_id')
          .eq('user_id', userId);
      final remoteIds = (rows as List)
          .map((r) => r['stop_id'] as String)
          .toSet();
      if (mounted)
        setState(() => _visitedStops = {...localSaved, ...remoteIds});
      await prefs.setStringList(_prefsKey, _visitedStops.toList());
    } catch (_) {}
  }

  Future<void> _saveVisited() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_prefsKey, _visitedStops.toList());
  }

  Future<void> _persistVisit(String stopId, {required bool visited}) async {
    try {
      final client = ref.read(supabaseClientProvider);
      if (visited) {
        await client.from('stop_visits').upsert({
          'stop_id': stopId,
        }, onConflict: 'stop_id,user_id');
      } else {
        final userId = client.auth.currentUser?.id;
        if (userId != null) {
          await client
              .from('stop_visits')
              .delete()
              .eq('stop_id', stopId)
              .eq('user_id', userId);
        }
      }
    } catch (_) {}
  }

  void _toggleVisited(String stopId) {
    final wasVisited = _visitedStops.contains(stopId);
    setState(() {
      if (wasVisited) {
        _visitedStops.remove(stopId);
      } else {
        _visitedStops.add(stopId);
      }
    });
    _saveVisited();
    _persistVisit(stopId, visited: !wasVisited);
  }

  void _onAppResumed() {
    // Only prompt if user actually left to navigate somewhere.
    if (_lastLaunchedLegIndex < 0 || _cachedLegs.isEmpty) return;
    if (!mounted) return;

    final leg = _cachedLegs[_lastLaunchedLegIndex];
    final segmentStopIds = leg.allPoints
        .where((p) => p.stopId != null)
        .map((p) => p.stopId!)
        .toSet();

    final allMarked = segmentStopIds.every(_visitedStops.contains);
    if (allMarked) return; // nothing to prompt

    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => _ReturnSheet(
        onMarkAll: () {
          setState(() => _visitedStops.addAll(segmentStopIds));
          _saveVisited();
          for (final id in segmentStopIds) _persistVisit(id, visited: true);
          // Auto-advance to the next segment if one exists.
          if (_activeLegIndex < _cachedLegs.length - 1) {
            setState(() => _activeLegIndex = _lastLaunchedLegIndex + 1);
          }
          Navigator.of(ctx).pop();
        },
        onSkip: () => Navigator.of(ctx).pop(),
      ),
    );
  }

  Future<void> _launchGoogleMapsSegment(
    _NavigationLeg leg, {
    required int segmentIndex,
  }) async {
    final params = <String, String>{
      'api': '1',
      'origin': '${leg.origin.lat},${leg.origin.lng}',
      'destination': '${leg.destination.lat},${leg.destination.lng}',
      'travelmode': 'driving',
    };
    if (leg.waypoints.isNotEmpty) {
      params['waypoints'] = leg.waypoints
          .map((p) => '${p.lat},${p.lng}')
          .join('|');
    }

    final url = Uri.https('www.google.com', '/maps/dir/', params);

    try {
      final launched = await launchUrl(
        url,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        final launchedFallback = await launchUrl(
          url,
          mode: LaunchMode.platformDefault,
        );
        if (!launchedFallback && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not open Google Maps')),
          );
          return;
        }
      }
      if (!mounted) return;
      setState(() => _lastLaunchedLegIndex = segmentIndex);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open Google Maps')),
        );
      }
    }
  }

  List<_NavigationLeg> _buildNavigationLegs(
    Trip trip,
    List<Stop> selectedStops,
  ) {
    final points = <_RoutePoint>[];
    final loopOrigin = _loopOriginPoint(trip);
    final hasTripStart =
        loopOrigin != null || trip.startLat != 0.0 || trip.startLng != 0.0;
    final hasTripEnd =
        loopOrigin != null || trip.endLat != 0.0 || trip.endLng != 0.0;

    if (loopOrigin != null) {
      points.add(loopOrigin);
    } else if (hasTripStart) {
      points.add(
        _RoutePoint(
          lat: trip.startLat,
          lng: trip.startLng,
          label: trip.startLocationName,
        ),
      );
    }

    points.addAll(
      selectedStops.map(
        (s) => _RoutePoint(lat: s.lat, lng: s.lng, label: s.name, stopId: s.id),
      ),
    );

    if (loopOrigin != null) {
      points.add(loopOrigin);
    } else if (hasTripEnd) {
      points.add(
        _RoutePoint(
          lat: trip.endLat,
          lng: trip.endLng,
          label: trip.endLocationName,
        ),
      );
    }

    final dedupedPoints = _dedupeConsecutivePoints(points);
    if (dedupedPoints.length < 2) return const [];

    final legs = <_NavigationLeg>[];
    final maxPointsPerLeg = _maxWaypointsPerLeg + 2;
    var startIdx = 0;

    while (startIdx < dedupedPoints.length - 1) {
      final endIdx = (startIdx + maxPointsPerLeg - 1 < dedupedPoints.length)
          ? startIdx + maxPointsPerLeg - 1
          : dedupedPoints.length - 1;
      final legPoints = dedupedPoints.sublist(startIdx, endIdx + 1);
      final waypoints = legPoints.length > 2
          ? legPoints.sublist(1, legPoints.length - 1)
          : const <_RoutePoint>[];

      legs.add(
        _NavigationLeg(
          origin: legPoints.first,
          destination: legPoints.last,
          waypoints: waypoints,
          allPoints: legPoints,
        ),
      );
      startIdx = endIdx;
    }

    return legs;
  }

  _RoutePoint? _loopOriginPoint(Trip trip) {
    final lat = widget.loopOriginLat;
    final lng = widget.loopOriginLng;
    if (!trip.isSingleDestination || lat == null || lng == null) return null;
    return _RoutePoint(
      lat: lat,
      lng: lng,
      label: widget.loopOriginLabel?.trim().isNotEmpty == true
          ? widget.loopOriginLabel!.trim()
          : 'Start',
    );
  }

  List<_RoutePoint> _dedupeConsecutivePoints(List<_RoutePoint> points) {
    if (points.isEmpty) return points;
    final deduped = <_RoutePoint>[points.first];
    for (final point in points.skip(1)) {
      final prev = deduped.last;
      if ((prev.lat - point.lat).abs() < 0.00001 &&
          (prev.lng - point.lng).abs() < 0.00001) {
        continue;
      }
      deduped.add(point);
    }
    return deduped;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final tripAsync = ref.watch(tripDetailProvider(widget.tripId));
    final stopsAsync = ref.watch(tripStopsProvider(widget.tripId));

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.pop(),
        ),
        title: const Text('Navigation'),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.map_rounded),
            tooltip: 'View map',
            onPressed: () => context.push('/trip/${widget.tripId}/map'),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: tripAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) =>
            const Center(child: Text('Could not load trip. Please try again.')),
        data: (trip) {
          if (trip == null) {
            return const Center(child: Text('Trip not found'));
          }

          return stopsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (_, __) => const Center(
              child: Text('Could not load stops. Please try again.'),
            ),
            data: (stops) {
              final selectedStops = stops.where((s) => s.isSelected).toList()
                ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

              final legs = _buildNavigationLegs(trip, selectedStops);
              _cachedLegs = legs; // keep in sync for lifecycle callback

              final hasLegs = legs.isNotEmpty;
              final activeLegIndex = hasLegs
                  ? _activeLegIndex.clamp(0, legs.length - 1)
                  : 0;
              final activeLeg = hasLegs ? legs[activeLegIndex] : null;

              final segmentStopIds = activeLeg == null
                  ? const <String>{}
                  : activeLeg.allPoints
                        .where((p) => p.stopId != null)
                        .map((p) => p.stopId!)
                        .toSet();

              final visibleStops = legs.length > 1
                  ? selectedStops
                        .where((s) => segmentStopIds.contains(s.id))
                        .toList()
                  : selectedStops;

              final waypointsInLeg = activeLeg?.waypoints.length ?? 0;
              final visibleAllVisited = visibleStops.every(
                (s) => _visitedStops.contains(s.id),
              );
              // Segment is "done" if every stop in it is manually ticked,
              // even if Maps was never launched for this leg.
              final segmentAllVisited =
                  segmentStopIds.isNotEmpty &&
                  segmentStopIds.every(_visitedStops.contains);
              final canContinueToNext =
                  _lastLaunchedLegIndex >= activeLegIndex || segmentAllVisited;
              Future<void> completeTrip() async {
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
                if (confirmed != true || !mounted) return;
                await ref
                    .read(tripPlanningProvider(widget.tripId).notifier)
                    .updateTripStatus('completed');
                if (!context.mounted) return;
                context.go('/trip/${widget.tripId}/summary');
              }

              return Column(
                children: [
                  // Route summary card
                  Container(
                    margin: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      color: colorScheme.surfaceContainerLow,
                      border: Border.all(
                        color: colorScheme.outlineVariant.withAlpha(60),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                color: Color(0xFF4CAF50),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                activeLeg?.origin.label ??
                                    trip.startLocationName,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Container(
                            width: 2,
                            height: 20,
                            color: colorScheme.outlineVariant,
                          ),
                        ),
                        Row(
                          children: [
                            const Icon(
                              Icons.location_on_rounded,
                              size: 10,
                              color: Color(0xFFE53935),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                activeLeg?.destination.label ??
                                    trip.endLocationName,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        if (legs.length > 1) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer.withAlpha(45),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              'Leg ${activeLegIndex + 1} of ${legs.length}',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                        if (selectedStops.isNotEmpty || waypointsInLeg > 0) ...[
                          const SizedBox(height: 12),
                          Text(
                            '${waypointsInLeg > 0 ? waypointsInLeg : selectedStops.length} waypoint${(waypointsInLeg > 0 ? waypointsInLeg : selectedStops.length) != 1 ? 's' : ''}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),

                  // Stops list
                  Expanded(
                    child: selectedStops.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(32),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.route_rounded,
                                    size: 48,
                                    color: colorScheme.primary.withAlpha(120),
                                  ),
                                  const SizedBox(height: 16),
                                  Text(
                                    'No waypoints added',
                                    style: theme.textTheme.bodyLarge?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Google Maps will navigate directly to your destination',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onSurfaceVariant
                                          .withAlpha(150),
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ],
                              ),
                            ),
                          )
                        : (legs.length > 1 && visibleStops.isEmpty)
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(32),
                              child: Text(
                                'This leg has no intermediate stops.\nDrive directly to the destination shown above.',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.symmetric(horizontal: 20),
                            itemCount: visibleStops.length,
                            itemBuilder: (context, index) {
                              final stop = visibleStops[index];
                              final visited = _visitedStops.contains(stop.id);
                              return Container(
                                margin: const EdgeInsets.only(bottom: 8),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(12),
                                  color: visited
                                      ? colorScheme.primaryContainer.withAlpha(
                                          40,
                                        )
                                      : colorScheme.surfaceContainerLow,
                                  border: Border.all(
                                    color: visited
                                        ? colorScheme.primary.withAlpha(60)
                                        : colorScheme.outlineVariant.withAlpha(
                                            60,
                                          ),
                                  ),
                                ),
                                child: ListTile(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 2,
                                  ),
                                  leading: Container(
                                    width: 32,
                                    height: 32,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: visited
                                          ? colorScheme.primary
                                          : colorScheme.primaryContainer,
                                    ),
                                    child: Center(
                                      child: visited
                                          ? Icon(
                                              Icons.check_rounded,
                                              size: 16,
                                              color: colorScheme.onPrimary,
                                            )
                                          : Text(
                                              '${index + 1}',
                                              style: theme.textTheme.labelMedium
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w700,
                                                    color: colorScheme.primary,
                                                  ),
                                            ),
                                    ),
                                  ),
                                  title: Text(
                                    stop.name,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      decoration: visited
                                          ? TextDecoration.lineThrough
                                          : null,
                                    ),
                                  ),
                                  subtitle: stop.category != null
                                      ? Text(
                                          stop.category!,
                                          style: theme.textTheme.bodySmall,
                                        )
                                      : null,
                                  trailing: IconButton(
                                    icon: Icon(
                                      visited
                                          ? Icons.undo_rounded
                                          : Icons.check_circle_outline_rounded,
                                      color: visited
                                          ? colorScheme.onSurfaceVariant
                                          : colorScheme.primary,
                                      size: 22,
                                    ),
                                    onPressed: () => _toggleVisited(stop.id),
                                  ),
                                ),
                              );
                            },
                          ),
                  ),

                  // Bottom action bar — floating glass panel
                  BottomActionBar(
                    floating: true,
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Contextual hint chip
                        if (legs.length > 1) ...[
                          if (activeLegIndex < legs.length - 1 &&
                              _lastLaunchedLegIndex < activeLegIndex) ...[
                            _HintChip(
                              icon: segmentAllVisited
                                  ? Icons.check_circle_rounded
                                  : Icons.info_outline_rounded,
                              text: segmentAllVisited
                                  ? 'All stops marked — tap Continue to unlock the next leg.'
                                  : 'Start this leg in Google Maps to unlock Continue.',
                              isPositive: segmentAllVisited,
                            ),
                            const SizedBox(height: 10),
                          ] else if (!visibleAllVisited &&
                              activeLegIndex == legs.length - 1) ...[
                            _HintChip(
                              icon: Icons.info_outline_rounded,
                              text:
                                  'Check off all stops to mark the trip complete.',
                              isPositive: false,
                            ),
                            const SizedBox(height: 10),
                          ],
                        ],

                        // Primary: Start in Google Maps
                        FilledButton.icon(
                          onPressed: activeLeg == null
                              ? null
                              : () => _launchGoogleMapsSegment(
                                  activeLeg,
                                  segmentIndex: activeLegIndex,
                                ),
                          icon: const Icon(Icons.navigation_rounded, size: 20),
                          label: Text(
                            legs.length <= 1
                                ? 'Start in Google Maps'
                                : 'Start Leg ${activeLegIndex + 1} in Google Maps',
                          ),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            textStyle: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),

                        if (legs.length <= 1) ...[
                          const SizedBox(height: 8),
                          FilledButton.icon(
                            onPressed: visibleAllVisited ? completeTrip : null,
                            icon: const Icon(
                              Icons.check_circle_rounded,
                              size: 18,
                            ),
                            label: const Text('Mark trip complete'),
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF2E7D32),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                          ),
                        ],

                        // Secondary row (multi-segment only)
                        if (legs.length > 1) ...[
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              if (activeLegIndex > 0) ...[
                                OutlinedButton.icon(
                                  onPressed: () => setState(
                                    () => _activeLegIndex = activeLegIndex - 1,
                                  ),
                                  icon: const Icon(
                                    Icons.arrow_back_rounded,
                                    size: 16,
                                  ),
                                  label: const Text('Previous'),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 12,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                              ],
                              Expanded(
                                child: activeLegIndex < legs.length - 1
                                    ? OutlinedButton.icon(
                                        onPressed: canContinueToNext
                                            ? () async {
                                                final nextIndex =
                                                    activeLegIndex + 1;
                                                final nextLeg = legs[nextIndex];
                                                setState(
                                                  () => _activeLegIndex =
                                                      nextIndex,
                                                );
                                                await _launchGoogleMapsSegment(
                                                  nextLeg,
                                                  segmentIndex: nextIndex,
                                                );
                                              }
                                            : null,
                                        icon: const Icon(
                                          Icons.skip_next_rounded,
                                          size: 18,
                                        ),
                                        label: const Text(
                                          'Continue to next leg',
                                        ),
                                        style: OutlinedButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 12,
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              14,
                                            ),
                                          ),
                                        ),
                                      )
                                    : FilledButton.icon(
                                        onPressed: visibleAllVisited
                                            ? completeTrip
                                            : null,
                                        icon: const Icon(
                                          Icons.check_circle_rounded,
                                          size: 18,
                                        ),
                                        label: const Text('Mark trip complete'),
                                        style: FilledButton.styleFrom(
                                          backgroundColor: const Color(
                                            0xFF2E7D32,
                                          ),
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 12,
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              14,
                                            ),
                                          ),
                                        ),
                                      ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Bottom sheet shown when user returns from Google Maps
// ---------------------------------------------------------------------------

class _ReturnSheet extends StatelessWidget {
  const _ReturnSheet({required this.onMarkAll, required this.onSkip});

  final VoidCallback onMarkAll;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.navigation_rounded,
                    color: colorScheme.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Back from navigation?',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Mark your stops as visited to keep your progress.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: onMarkAll,
                icon: const Icon(Icons.check_circle_rounded, size: 18),
                label: const Text('Yes, mark stops visited'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: onSkip,
                child: const Text("I'll mark them manually"),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Hint chip
// ---------------------------------------------------------------------------

class _HintChip extends StatelessWidget {
  const _HintChip({
    required this.icon,
    required this.text,
    required this.isPositive,
  });

  final IconData icon;
  final String text;
  final bool isPositive;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final color = isPositive
        ? colorScheme.primary
        : colorScheme.onSurfaceVariant;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: isPositive
            ? colorScheme.primary.withAlpha(15)
            : colorScheme.surfaceContainerHighest.withAlpha(100),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isPositive
              ? colorScheme.primary.withAlpha(40)
              : colorScheme.outlineVariant.withAlpha(60),
        ),
      ),
      child: Row(
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: color,
                fontWeight: isPositive ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Data models
// ---------------------------------------------------------------------------

class _RoutePoint {
  const _RoutePoint({
    required this.lat,
    required this.lng,
    required this.label,
    this.stopId,
  });

  final double lat;
  final double lng;
  final String label;
  final String? stopId;
}

class _NavigationLeg {
  const _NavigationLeg({
    required this.origin,
    required this.destination,
    required this.waypoints,
    required this.allPoints,
  });

  final _RoutePoint origin;
  final _RoutePoint destination;
  final List<_RoutePoint> waypoints;
  final List<_RoutePoint> allPoints;
}
