import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/profile/presentation/widgets/vehicle_card.dart';
import 'package:travelino/shared/models/vehicle.dart';

import 'package:travelino/core/ui/widgets/app_toast.dart';

class AddVehicleScreen extends ConsumerStatefulWidget {
  const AddVehicleScreen({super.key});

  @override
  ConsumerState<AddVehicleScreen> createState() => _AddVehicleScreenState();
}

class _AddVehicleScreenState extends ConsumerState<AddVehicleScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _mileageController = TextEditingController();
  final _tankController = TextEditingController();
  String _selectedType = AppConstants.vehicleTypes.first;

  @override
  void dispose() {
    _nameController.dispose();
    _mileageController.dispose();
    _tankController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final notifierState = ref.watch(vehicleNotifierProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Add Vehicle'),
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
              onPressed: notifierState is AsyncLoading ? null : _save,
              child: notifierState is AsyncLoading
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save Vehicle'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;

    final userId = ref.read(currentUserProvider)?.id;
    if (userId == null) {
      context.showErrorToast('Please sign in again to add a vehicle.');
      return;
    }

    final now = DateTime.now();
    final tank = _tankController.text.trim().isEmpty
        ? null
        : double.parse(_tankController.text.trim());

    final vehicle = Vehicle(
      id: const Uuid().v4(),
      userId: userId,
      name: _nameController.text.trim(),
      type: _selectedType,
      mileageKmPerLiter: double.parse(_mileageController.text.trim()),
      fuelTankCapacityLiters: tank,
      createdAt: now,
      updatedAt: now,
    );

    try {
      await ref.read(vehicleNotifierProvider.notifier).addVehicle(vehicle);
      if (!mounted) return;
      context.showSuccessToast('Vehicle added');
      context.pop();
    } catch (e) {
      debugPrint('Failed to add vehicle: $e');
      if (mounted) context.showErrorToast('Could not add vehicle. Please try again.');
    }
  }
}
