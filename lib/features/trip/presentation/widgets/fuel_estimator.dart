import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

class FuelEstimator extends ConsumerWidget {
  const FuelEstimator({
    super.key,
    required this.vehicle,
    required this.trip,
    required this.stops,
  });

  final Vehicle vehicle;
  final Trip trip;
  final List<Stop> stops;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final locationService = ref.watch(locationServiceProvider);

    final selected = stops.where((s) => s.isSelected).toList()
      ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

    var totalDistance = 0.0;
    var prevLat = trip.startLat;
    var prevLng = trip.startLng;

    for (final stop in selected) {
      totalDistance +=
          locationService.calculateDistance(prevLat, prevLng, stop.lat, stop.lng);
      prevLat = stop.lat;
      prevLng = stop.lng;
    }

    if (selected.isNotEmpty) {
      totalDistance += locationService.calculateDistance(
          prevLat, prevLng, trip.endLat, trip.endLng);
    } else {
      totalDistance = locationService.calculateDistance(
          trip.startLat, trip.startLng, trip.endLat, trip.endLng);
    }

    final fuelNeeded = vehicle.mileageKmPerLiter > 0
        ? totalDistance / vehicle.mileageKmPerLiter
        : 0.0;

    final tankCapacity = vehicle.fuelTankCapacityLiters ?? 0;
    final rangeKm =
        tankCapacity > 0 ? tankCapacity * vehicle.mileageKmPerLiter : 0.0;
    final refuelStops =
        rangeKm > 0 ? ((totalDistance / (rangeKm * 0.8)) - 1).ceil().clamp(0, 99) : 0;

    final fuelStopLocations = <int>[];
    if (rangeKm > 0 && selected.isNotEmpty) {
      var distSinceRefuel = 0.0;
      var pLat = trip.startLat;
      var pLng = trip.startLng;
      for (var i = 0; i < selected.length; i++) {
        final s = selected[i];
        distSinceRefuel +=
            locationService.calculateDistance(pLat, pLng, s.lat, s.lng);
        if (distSinceRefuel >= rangeKm * 0.8) {
          fuelStopLocations.add(i);
          distSinceRefuel = 0;
        }
        pLat = s.lat;
        pLng = s.lng;
      }
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.local_gas_station,
                    size: 20, color: colorScheme.primary),
                const SizedBox(width: 8),
                Text('Fuel Estimate', style: theme.textTheme.titleSmall),
                const Spacer(),
                Text(
                  vehicle.name,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: _StatItem(
                    icon: Icons.straighten,
                    label: 'Distance',
                    value: '${totalDistance.toStringAsFixed(1)} km',
                  ),
                ),
                Expanded(
                  child: _StatItem(
                    icon: Icons.water_drop_outlined,
                    label: 'Fuel Needed',
                    value: '${fuelNeeded.toStringAsFixed(1)} L',
                  ),
                ),
                Expanded(
                  child: _StatItem(
                    icon: Icons.ev_station_outlined,
                    label: 'Refuel Stops',
                    value: '$refuelStops',
                  ),
                ),
              ],
            ),
            if (fuelStopLocations.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Divider(),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline,
                      size: 16, color: Colors.orange.shade700),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Refuel recommended near: ${fuelStopLocations.map((i) => selected[i].name).join(', ')}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: Colors.orange.shade700,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatItem extends StatelessWidget {
  const _StatItem({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      children: [
        Icon(icon, size: 20, color: colorScheme.onSurfaceVariant),
        const SizedBox(height: 6),
        Text(
          value,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
