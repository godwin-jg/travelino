import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';

class DriveModeScreen extends ConsumerStatefulWidget {
  const DriveModeScreen({super.key, required this.tripId});

  final String tripId;

  @override
  ConsumerState<DriveModeScreen> createState() => _DriveModeScreenState();
}

class _DriveModeScreenState extends ConsumerState<DriveModeScreen> {
  final _visitedStops = <String>{};

  Future<void> _launchGoogleMaps(Trip trip, List<Stop> stops) async {
    final origin = '${trip.startLat},${trip.startLng}';
    final destination = '${trip.endLat},${trip.endLng}';

    final selectedStops = stops.where((s) => s.isSelected).toList()
      ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

    final waypoints = selectedStops
        .map((s) => '${s.lat},${s.lng}')
        .join('|');

    var urlStr = 'https://www.google.com/maps/dir/?api=1'
        '&origin=$origin'
        '&destination=$destination'
        '&travelmode=driving';

    if (waypoints.isNotEmpty) {
      urlStr += '&waypoints=$waypoints';
    }

    final url = Uri.parse(urlStr);

    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open Google Maps')),
        );
      }
    }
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
                                trip.startLocationName,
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
                                trip.endLocationName,
                                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        if (selectedStops.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Text(
                            '${selectedStops.length} waypoint${selectedStops.length > 1 ? 's' : ''}',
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
                        : ListView.builder(
                            padding: const EdgeInsets.symmetric(horizontal: 20),
                            itemCount: selectedStops.length,
                            itemBuilder: (context, index) {
                              final stop = selectedStops[index];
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
                  Container(
                    padding: EdgeInsets.fromLTRB(
                      20, 12, 20, MediaQuery.of(context).padding.bottom + 12,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.surface,
                      border: Border(
                        top: BorderSide(color: colorScheme.outlineVariant.withAlpha(60)),
                      ),
                    ),
                    child: SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
                        onPressed: () => _launchGoogleMaps(trip, stops),
                        icon: const Icon(Icons.navigation_rounded, size: 20),
                        label: const Text('Start in Google Maps'),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          textStyle: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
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
