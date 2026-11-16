import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';

import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/profile/presentation/widgets/vehicle_card.dart';
import 'package:travelino/shared/models/vehicle.dart';

class VehicleListScreen extends ConsumerWidget {
  const VehicleListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vehiclesAsync = ref.watch(vehiclesProvider);
    final profile = ref.watch(currentProfileProvider).valueOrNull;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('My Vehicles'),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => context.push('/vehicles/add'),
        child: const Icon(Icons.add),
      ),
      body: vehiclesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 48, color: colorScheme.error),
              const SizedBox(height: 12),
              Text('Failed to load vehicles',
                  style: theme.textTheme.bodyLarge),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () => ref.invalidate(vehiclesProvider),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
        data: (vehicles) {
          if (vehicles.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.directions_car_outlined,
                      size: 64,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'No vehicles yet',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Add your first vehicle to estimate fuel costs on trips.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: () => context.push('/vehicles/add'),
                      icon: const Icon(Icons.add),
                      label: const Text('Add Vehicle'),
                    ),
                  ],
                ),
              ),
            );
          }

          return ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: vehicles.length,
            itemBuilder: (context, index) {
              final vehicle = vehicles[index];
              return _SlidableVehicle(
                vehicle: vehicle,
                isPreferred:
                    vehicle.id == profile?.preferredVehicleId,
                onTap: () =>
                    context.push('/vehicles/${vehicle.id}/edit'),
                onDelete: () => _confirmDelete(context, ref, vehicle),
                onSetPreferred: () => _setPreferred(context, ref, vehicle),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _setPreferred(
    BuildContext context,
    WidgetRef ref,
    Vehicle vehicle,
  ) async {
    try {
      await ref
          .read(profileNotifierProvider.notifier)
          .setPreferredVehicle(vehicle.id);
      if (context.mounted) {
        context.showSuccessToast('${vehicle.name} is now your preferred vehicle');
      }
    } catch (e) {
      debugPrint('Failed to set preferred vehicle ${vehicle.id}: $e');
      if (context.mounted) {
        context.showErrorToast('Could not update preferred vehicle.');
      }
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    Vehicle vehicle,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Vehicle'),
        content: Text('Delete "${vehicle.name}"? This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    try {
      await ref.read(vehicleNotifierProvider.notifier).deleteVehicle(vehicle.id);
      if (context.mounted) context.showSuccessToast('Vehicle deleted');
    } catch (e) {
      debugPrint('Failed to delete vehicle ${vehicle.id}: $e');
      if (context.mounted) {
        context.showErrorToast('Could not delete vehicle. Please try again.');
      }
    }
  }
}

class _SlidableVehicle extends StatelessWidget {
  const _SlidableVehicle({
    required this.vehicle,
    required this.isPreferred,
    required this.onTap,
    required this.onDelete,
    required this.onSetPreferred,
  });

  final Vehicle vehicle;
  final bool isPreferred;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onSetPreferred;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Slidable(
      endActionPane: ActionPane(
        motion: const BehindMotion(),
        children: [
          SlidableAction(
            onPressed: (_) => onSetPreferred(),
            backgroundColor: colorScheme.primaryContainer,
            foregroundColor: colorScheme.onPrimaryContainer,
            icon: Icons.star_rounded,
            label: 'Prefer',
            borderRadius: BorderRadius.circular(12),
          ),
          SlidableAction(
            onPressed: (_) => onDelete(),
            backgroundColor: colorScheme.errorContainer,
            foregroundColor: colorScheme.onErrorContainer,
            icon: Icons.delete,
            label: 'Delete',
            borderRadius: BorderRadius.circular(12),
          ),
        ],
      ),
      child: VehicleCard(
        vehicle: vehicle,
        isPreferred: isPreferred,
        onTap: onTap,
      ),
    );
  }
}
