import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:travelino/features/navigation/data/stop_visits_repository.dart';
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

  /// Visited toggles not yet confirmed by the server (stopId -> visited).
  /// Persisted with the device copy so offline changes survive a reopen
  /// instead of being overwritten by the next remote sync.
  Map<String, bool> _pendingVisits = {};
  bool _offlineNoticeShown = false;

  int _activeLegIndex = 0;
  int _lastLaunchedLegIndex = -1;

  /// Leg whose Maps launch should trigger the "Back from navigation?" sheet.
  /// Consumed by the first resume after the app was actually backgrounded, so
  /// the sheet shows at most once per launch.
  int _promptLegIndex = -1;
  bool _leftAppSinceLaunch = false;
  static const int _maxWaypointsPerLeg = 9;

  late final AppLifecycleListener _lifecycleListener;
  late final StopVisitsRepository _visitsRepo;

  // Segments cached from the last build so the lifecycle callback can access
  // them without needing a build context.
  List<_NavigationLeg> _cachedLegs = [];

  @override
  void initState() {
    super.initState();
    _visitsRepo = ref.read(stopVisitsRepositoryProvider);
    _loadVisited();
    _lifecycleListener = AppLifecycleListener(
      onHide: () {
        if (_promptLegIndex >= 0) _leftAppSinceLaunch = true;
      },
      onResume: _onAppResumed,
    );
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  /// Device copy first for instant UI, then reconcile with `stop_visits`
  /// (this trip's stops only). Toggles made while loading live in
  /// [_pendingVisits] and are re-applied on top, so they are never lost.
  Future<void> _loadVisited() async {
    final local = await _visitsRepo.loadLocal(widget.tripId);
    if (!mounted) return;
    setState(() {
      _pendingVisits = {...local.pending, ..._pendingVisits};
      _visitedStops = StopVisitsRepository.applyPending(
        local.visited,
        _pendingVisits,
      );
    });

    final Set<String>? fetched;
    try {
      final stops = await ref.read(tripStopsProvider(widget.tripId).future);
      final stopIds = {for (final s in stops) s.id};
      // Toggles for stops no longer on the trip have nothing to sync.
      _pendingVisits.removeWhere((id, _) => !stopIds.contains(id));
      fetched = await _visitsRepo.fetchRemote(stopIds.toList());
    } catch (_) {
      return; // Offline: keep the device copy; pending toggles retry later.
    }
    final remote = fetched;
    if (remote == null || !mounted) return;
    setState(() {
      _visitedStops = StopVisitsRepository.applyPending(remote, _pendingVisits);
    });
    await _syncVisits();
  }

  Future<void> _saveVisited() {
    return _visitsRepo.saveLocal(
      widget.tripId,
      {..._visitedStops},
      {..._pendingVisits},
    );
  }

  Future<bool> _flushChain = Future.value(true);

  /// Pushes pending toggles to the server, one flush at a time so a quick
  /// tick/untick can't reach the server out of order. Returns false if any
  /// failed (they stay pending and are retried on the next toggle / open).
  Future<bool> _flushPending() {
    return _flushChain = _flushChain.then((_) => _flushPendingNow());
  }

  Future<bool> _flushPendingNow() async {
    for (final entry in _pendingVisits.entries.toList()) {
      try {
        await _visitsRepo.push(entry.key, visited: entry.value);
      } catch (_) {
        return false;
      }
      // Keep it pending if the user re-toggled while the request was in flight.
      if (_pendingVisits[entry.key] == entry.value) {
        _pendingVisits.remove(entry.key);
      }
    }
    return true;
  }

  Future<void> _syncVisits() async {
    await _saveVisited();
    final synced = await _flushPending();
    await _saveVisited();
    if (!synced && mounted && !_offlineNoticeShown) {
      _offlineNoticeShown = true;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            "Couldn't sync visited stops. They're saved on this device and "
            'will sync when you are back online.',
          ),
        ),
      );
    }
  }

  void _toggleVisited(String stopId) {
    final visited = !_visitedStops.contains(stopId);
    setState(() {
      if (visited) {
        _visitedStops.add(stopId);
      } else {
        _visitedStops.remove(stopId);
      }
      _pendingVisits[stopId] = visited;
    });
    unawaited(_syncVisits());
  }

  void _onAppResumed() {
    final legIndex = _promptLegIndex;
    // Only prompt if the user actually left the app after launching Maps.
    if (legIndex < 0 || !_leftAppSinceLaunch || !mounted) return;
    _promptLegIndex = -1;
    _leftAppSinceLaunch = false;
    // Only the visible drive screen prompts — never one buried under the map
    // or behind an open sheet.
    if (ModalRoute.of(context)?.isCurrent != true) return;
    // Stops may have changed (e.g. deselected on the map) since the launch.
    if (legIndex >= _cachedLegs.length) return;

    final leg = _cachedLegs[legIndex];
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
          setState(() {
            _visitedStops.addAll(segmentStopIds);
            for (final id in segmentStopIds) {
              _pendingVisits[id] = true;
            }
            // Auto-advance to the next segment if one exists.
            if (legIndex < _cachedLegs.length - 1) {
              _activeLegIndex = legIndex + 1;
            }
          });
          unawaited(_syncVisits());
          Navigator.of(ctx).pop();
        },
        onSkip: () => Navigator.of(ctx).pop(),
      ),
    );
  }

  /// Opens the map. When this screen was itself opened from the trip's map,
  /// pop back to it instead of stacking another GoogleMap + drive screen on
  /// every Map <-> Drive round trip.
  Future<void> _openMap() async {
    final extra = GoRouterState.of(context).extra;
    final openedFromMap = extra is Map && extra['fromMap'] == true;
    if (openedFromMap && context.canPop()) {
      context.pop();
      return;
    }
    await context.push('/trip/${widget.tripId}/map');
    // Visits may have been changed while the map (and its drive) were open.
    if (mounted) unawaited(_loadVisited());
  }

  Future<void> _launchGoogleMapsSegment(
    _NavigationLeg leg, {
    required int segmentIndex,
  }) async {
    // No `origin`: Maps then starts from the device's current location and
    // dir_action=navigate opens turn-by-turn. An explicit origin elsewhere
    // (e.g. the trip-start geocode) only gives a route preview. Stops already
    // ticked off are skipped.
    final waypoints = leg.waypoints
        .where((p) => p.stopId == null || !_visitedStops.contains(p.stopId))
        .toList();
    final params = <String, String>{
      'api': '1',
      'destination': '${leg.destination.lat},${leg.destination.lng}',
      'travelmode': 'driving',
      'dir_action': 'navigate',
    };
    if (waypoints.isNotEmpty) {
      params['waypoints'] = waypoints
          .map((p) => '${p.lat},${p.lng}')
          .join('|');
    }

    final url = Uri.https('www.google.com', '/maps/dir/', params);

    // Armed before launching: the app is usually backgrounded while
    // launchUrl is still awaiting.
    _promptLegIndex = segmentIndex;
    _leftAppSinceLaunch = false;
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
        if (!launchedFallback) {
          _promptLegIndex = -1;
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Could not open Google Maps')),
            );
          }
          return;
        }
      }
      if (!mounted) return;
      setState(() => _lastLaunchedLegIndex = segmentIndex);
    } catch (_) {
      _promptLegIndex = -1;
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
            onPressed: _openMap,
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
                final ok = await ref
                    .read(tripPlanningProvider(widget.tripId).notifier)
                    .updateTripStatus('completed');
                if (!context.mounted) return;
                if (!ok) {
                  // Stay here: the summary would show a trip still active.
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        "Couldn't complete the trip. Check your connection "
                        'and try again.',
                      ),
                    ),
                  );
                  return;
                }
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
