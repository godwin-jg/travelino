import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';

import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/features/profile/data/vehicle_repository.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/profile/presentation/widgets/vehicle_card.dart';
import 'package:travelino/shared/models/vehicle.dart';

final _editVehicleProvider =
    FutureProvider.family<Vehicle?, String>((ref, id) {
  return ref.watch(vehicleRepositoryProvider).getVehicle(id);
});

class EditVehicleScreen extends ConsumerStatefulWidget {
  const EditVehicleScreen({super.key, required this.vehicleId});

  final String vehicleId;

  @override
  ConsumerState<EditVehicleScreen> createState() => _EditVehicleScreenState();
}

class _EditVehicleScreenState extends ConsumerState<EditVehicleScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _mileageController = TextEditingController();
  final _tankController = TextEditingController();
  String _selectedType = AppConstants.vehicleTypes.first;
  bool _initialized = false;
  bool _isDeleting = false;

  @override
  void dispose() {
    _nameController.dispose();
    _mileageController.dispose();
    _tankController.dispose();
    super.dispose();
  }

  void _initFromVehicle(Vehicle vehicle) {
    if (_initialized) return;
    _initialized = true;
    _nameController.text = vehicle.name;
    _mileageController.text = vehicle.mileageKmPerLiter.toString();
    _tankController.text =
        vehicle.fuelTankCapacityLiters?.toString() ?? '';
    _selectedType = vehicle.type;
  }

  @override
  Widget build(BuildContext context) {
    final vehicleAsync = ref.watch(_editVehicleProvider(widget.vehicleId));
    final notifierState = ref.watch(vehicleNotifierProvider);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    ref.listen<AsyncValue<void>>(vehicleNotifierProvider, (prev, state) {
      state.whenOrNull(
        error: (error, _) {
          context.showErrorToast(error.toString());
        },
      );
      if (prev is AsyncLoading && state is AsyncData) {
        if (_isDeleting) {
          context.showSuccessToast('Vehicle deleted');
        } else {
          context.showSuccessToast('Vehicle updated');
        }
        context.pop();
      }
    });

    return vehicleAsync.when(
      loading: () => Scaffold(
        appBar: AppBar(title: const Text('Edit Vehicle')),
        body: const Center(child: CircularProgressIndicator()),
      ),
      error: (error, _) => Scaffold(
        appBar: AppBar(title: const Text('Edit Vehicle')),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 48, color: colorScheme.error),
              const SizedBox(height: 12),
              Text('Failed to load vehicle',
                  style: theme.textTheme.bodyLarge),
            ],
          ),
        ),
      ),
      data: (vehicle) {
        if (vehicle == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Edit Vehicle')),
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.search_off, size: 48,
                      color: colorScheme.onSurfaceVariant),
                  const SizedBox(height: 12),
                  Text('Vehicle not found',
                      style: theme.textTheme.bodyLarge),
                ],
              ),
            ),
          );
        }

        _initFromVehicle(vehicle);

        return Scaffold(
          appBar: AppBar(
            title: const Text('Edit Vehicle'),
            actions: [
              IconButton(
                onPressed: () => _confirmDelete(vehicle),
                icon: Icon(Icons.delete_outline, color: colorScheme.error),
                tooltip: 'Delete vehicle',
              ),
            ],
          ),
          body: Form(
            key: _formKey,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                TextFormField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: 'Vehicle name',
                    hintText: 'e.g. My Honda Civic',
                  ),
                  textCapitalization: TextCapitalization.words,
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Name is required';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                ButtonTheme(
                  alignedDropdown: true,
                  child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: _selectedType,
                    decoration: const InputDecoration(
                      labelText: 'Vehicle type',
                    ),
                    items: AppConstants.vehicleTypes.map((type) {
                      return DropdownMenuItem(
                        value: type,
                        child: Row(
                          children: [
                            Icon(
                              vehicleTypeIcon(type),
                              size: 20,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 12),
                            Text(type[0].toUpperCase() + type.substring(1)),
                          ],
                        ),
                      );
                    }).toList(),
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => _selectedType = value);
                      }
                    },
                  ),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _mileageController,
                  decoration: const InputDecoration(
                    labelText: 'Mileage (km/L)',
                    hintText: 'e.g. 15',
                  ),
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Mileage is required';
                    }
                    final parsed = double.tryParse(value.trim());
                    if (parsed == null || parsed <= 0) {
                      return 'Enter a valid mileage greater than 0';
                    }
                    if (parsed > 100) {
                      return 'Check your mileage — 100 km/L is unusually high';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _tankController,
                  decoration: const InputDecoration(
                    labelText: 'Fuel tank capacity (L)',
                    hintText: 'Optional',
                  ),
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  validator: (value) {
                    if (value != null && value.trim().isNotEmpty) {
                      final parsed = double.tryParse(value.trim());
                      if (parsed == null || parsed <= 0) {
                        return 'Enter a valid capacity';
                      }
                      if (parsed > 250) {
                        return 'Tank capacity over 250 L seems too large';
                      }
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 32),
                FilledButton(
                  onPressed:
                      notifierState is AsyncLoading
                          ? null
                          : () => _update(vehicle),
                  child: notifierState is AsyncLoading
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child:
                              CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Update Vehicle'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _update(Vehicle existing) {
    if (!_formKey.currentState!.validate()) return;

    final tank = _tankController.text.trim().isEmpty
        ? null
        : double.parse(_tankController.text.trim());

    final updated = existing.copyWith(
      name: _nameController.text.trim(),
      type: _selectedType,
      mileageKmPerLiter: double.parse(_mileageController.text.trim()),
      fuelTankCapacityLiters: tank,
      updatedAt: DateTime.now(),
    );

    ref.read(vehicleNotifierProvider.notifier).updateVehicle(updated);
  }

  void _confirmDelete(Vehicle vehicle) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Vehicle'),
        content: Text('Delete "${vehicle.name}"? This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              setState(() => _isDeleting = true);
              Navigator.of(ctx).pop();
              ref
                  .read(vehicleNotifierProvider.notifier)
                  .deleteVehicle(vehicle.id);
            },
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }
}
