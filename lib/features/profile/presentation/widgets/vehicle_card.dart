import 'package:flutter/material.dart';

import 'package:travelino/shared/models/vehicle.dart';

IconData vehicleTypeIcon(String type) {
  switch (type) {
    case 'car':
      return Icons.directions_car;
    case 'bike':
      return Icons.two_wheeler;
    case 'suv':
      return Icons.directions_car_filled;
    case 'van':
      return Icons.airport_shuttle;
    case 'bus':
      return Icons.directions_bus;
    default:
      return Icons.directions_car;
  }
}

class VehicleCard extends StatelessWidget {
  const VehicleCard({
    super.key,
    required this.vehicle,
    required this.isPreferred,
    this.onTap,
  });

  final Vehicle vehicle;
  final bool isPreferred;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              CircleAvatar(
                radius: 24,
                backgroundColor: colorScheme.primaryContainer,
                child: Icon(
                  vehicleTypeIcon(vehicle.type),
                  color: colorScheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      vehicle.name,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      vehicle.type[0].toUpperCase() +
                          vehicle.type.substring(1),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Text(
                          '${vehicle.mileageKmPerLiter} km/L',
                          style: theme.textTheme.bodySmall,
                        ),
                        if (vehicle.fuelTankCapacityLiters != null) ...[
                          const SizedBox(width: 12),
                          Text(
                            '${vehicle.fuelTankCapacityLiters} L tank',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              if (isPreferred)
                Icon(
                  Icons.star_rounded,
                  color: colorScheme.primary,
                  size: 24,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
