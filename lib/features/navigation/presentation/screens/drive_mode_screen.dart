import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/widgets/bottom_action_bar.dart';

class DriveModeScreen extends ConsumerStatefulWidget {
  const DriveModeScreen({super.key, required this.tripId});

  final String tripId;

  @override
  ConsumerState<DriveModeScreen> createState() => _DriveModeScreenState();
}

class _DriveModeScreenState extends ConsumerState<DriveModeScreen> {
  final _visitedStops = <String>{};
  int _activeLegIndex = 0;
  int _lastLaunchedLegIndex = -1;
  static const int _maxWaypointsPerLeg = 9;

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
      params['waypoints'] =
          leg.waypoints.map((p) => '${p.lat},${p.lng}').join('|');
    }

    final url = Uri.https('www.google.com', '/maps/dir/', params);

    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
      if (!mounted) return;
      setState(() => _lastLaunchedLegIndex = segmentIndex);
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open Google Maps')),
        );
      }
    }
  }

  List<_NavigationLeg> _buildNavigationLegs(Trip trip, List<Stop> selectedStops) {
    final points = <_RoutePoint>[];
    final hasTripStart = trip.startLat != 0.0 || trip.startLng != 0.0;
    final hasTripEnd = trip.endLat != 0.0 || trip.endLng != 0.0;

    if (hasTripStart) {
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
        (s) => _RoutePoint(
          lat: s.lat,
          lng: s.lng,
          label: s.name,
          stopId: s.id,
        ),
      ),
    );

    if (hasTripEnd) {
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
      ),
      body: tripAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
        data: (trip) {
          if (trip == null) {
            return const Center(child: Text('Trip not found'));
          }

          return stopsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(child: Text('Error loading stops: $e')),
            data: (stops) {
              final selectedStops = stops
                  .where((s) => s.isSelected)
                  .toList()
                ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
              final legs = _buildNavigationLegs(trip, selectedStops);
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
                  ? selectedStops.where((s) => segmentStopIds.contains(s.id)).toList()
                  : selectedStops;
              final waypointsInLeg = activeLeg?.waypoints.length ?? 0;

              return Column(
                children: [
                  // Route summary card
                  Container(
                    margin: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      color: colorScheme.surfaceContainerLow,
                      border: Border.all(color: colorScheme.outlineVariant.withAlpha(60)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 10, height: 10,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: const Color(0xFF4CAF50),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                activeLeg?.origin.label ?? trip.startLocationName,
                                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Container(
                            width: 2, height: 20,
                            color: colorScheme.outlineVariant,
                          ),
                        ),
                        Row(
                          children: [
                            Icon(Icons.location_on_rounded, size: 10, color: const Color(0xFFE53935)),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                activeLeg?.destination.label ?? trip.endLocationName,
                                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        if (legs.length > 1) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer.withAlpha(45),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              'Segment ${activeLegIndex + 1} of ${legs.length}',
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
                            '${waypointsInLeg > 0 ? waypointsInLeg : selectedStops.length} waypoint${(waypointsInLeg > 0 ? waypointsInLeg : selectedStops.length) > 1 ? 's' : ''}',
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
                                  Icon(Icons.route_rounded, size: 48, color: colorScheme.primary.withAlpha(120)),
                                  const SizedBox(height: 16),
                                  Text(
                                    'No waypoints added',
                                    style: theme.textTheme.bodyLarge?.copyWith(color: colorScheme.onSurfaceVariant),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Google Maps will navigate directly to your destination',
                                    style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant.withAlpha(150)),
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
                                    'This segment has no intermediate stops.\nDrive directly to the destination shown above.',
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
                                      ? colorScheme.primaryContainer.withAlpha(40)
                                      : colorScheme.surfaceContainerLow,
                                  border: Border.all(
                                    color: visited
                                        ? colorScheme.primary.withAlpha(60)
                                        : colorScheme.outlineVariant.withAlpha(60),
                                  ),
                                ),
                                child: ListTile(
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                                  leading: Container(
                                    width: 32, height: 32,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: visited ? colorScheme.primary : colorScheme.primaryContainer,
                                    ),
                                    child: Center(
                                      child: visited
                                          ? Icon(Icons.check_rounded, size: 16, color: colorScheme.onPrimary)
                                          : Text(
                                              '${index + 1}',
                                              style: theme.textTheme.labelMedium?.copyWith(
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
                                      decoration: visited ? TextDecoration.lineThrough : null,
                                    ),
                                  ),
                                  subtitle: stop.category != null
                                      ? Text(stop.category!, style: theme.textTheme.bodySmall)
                                      : null,
                                  trailing: IconButton(
                                    icon: Icon(
                                      visited ? Icons.undo_rounded : Icons.check_circle_outline_rounded,
                                      color: visited ? colorScheme.onSurfaceVariant : colorScheme.primary,
                                      size: 22,
                                    ),
                                    onPressed: () {
                                      setState(() {
                                        if (visited) {
                                          _visitedStops.remove(stop.id);
                                        } else {
                                          _visitedStops.add(stop.id);
                                        }
                                      });
                                    },
                                  ),
                                ),
                              );
                            },
                          ),
                  ),

                  // Launch Google Maps button
                  BottomActionBar(
                    child: SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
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
                              : 'Start Segment ${activeLegIndex + 1} in Google Maps',
                        ),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          textStyle: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (legs.length > 1) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.tonalIcon(
                        onPressed: (_lastLaunchedLegIndex >= activeLegIndex &&
                                activeLegIndex < legs.length - 1)
                            ? () async {
                                final nextIndex = activeLegIndex + 1;
                                final nextLeg = legs[nextIndex];
                                setState(() => _activeLegIndex = nextIndex);
                                await _launchGoogleMapsSegment(
                                  nextLeg,
                                  segmentIndex: nextIndex,
                                );
                              }
                            : null,
                        icon: const Icon(Icons.skip_next_rounded, size: 20),
                        label: Text(
                          activeLegIndex < legs.length - 1
                              ? 'Continue to next segment'
                              : 'You are on the final segment',
                        ),
                      ),
                    ),
                  ],
                  if (legs.length > 1 && _lastLaunchedLegIndex < activeLegIndex)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        'Start this segment in Google Maps to unlock the next one.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  if (legs.length > 1 && activeLegIndex > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () =>
                              setState(() => _activeLegIndex = activeLegIndex - 1),
                          icon: const Icon(Icons.arrow_back_rounded, size: 18),
                          label: const Text('Previous segment'),
                        ),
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
