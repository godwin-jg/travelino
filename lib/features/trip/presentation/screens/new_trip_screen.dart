import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/shared/models/trip.dart';

class NewTripScreen extends ConsumerStatefulWidget {
  const NewTripScreen({
    super.key,
    this.startName,
    this.startLat,
    this.startLng,
    this.endName,
    this.endLat,
    this.endLng,
  });

  final String? startName;
  final double? startLat;
  final double? startLng;
  final String? endName;
  final double? endLat;
  final double? endLng;

  @override
  ConsumerState<NewTripScreen> createState() => _NewTripScreenState();
}

class _NewTripScreenState extends ConsumerState<NewTripScreen> {
  final _formKey = GlobalKey<FormState>();
  final _titleController = TextEditingController();
  final _budgetController = TextEditingController();
  final _vibeController = TextEditingController();

  String? _selectedVehicleId;
  String _stayPreference = 'without';
  final List<String> _vibeTags = [];
  int? _durationDays;
  bool _isCreating = false;

  @override
  void dispose() {
    _titleController.dispose();
    _budgetController.dispose();
    _vibeController.dispose();
    super.dispose();
  }

  void _addVibeTag() {
    final tag = _vibeController.text.trim();
    if (tag.isNotEmpty && !_vibeTags.contains(tag)) {
      setState(() {
        _vibeTags.add(tag);
        _vibeController.clear();
      });
    }
  }

  Future<void> _createTrip() async {
    if (widget.startName == null || widget.endName == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Start and end locations are required')),
      );
      return;
    }

    setState(() => _isCreating = true);

    try {
      final user = ref.read(currentUserProvider);
      if (user == null) throw Exception('Not logged in');

      final now = DateTime.now();
      final budgetText = _budgetController.text.trim();
      final budget = budgetText.isNotEmpty ? double.tryParse(budgetText) : null;

      final trip = Trip(
        id: const Uuid().v4(),
        userId: user.id,
        title: _titleController.text.trim().isNotEmpty
            ? _titleController.text.trim()
            : null,
        startLocationName: widget.startName!,
        startLat: widget.startLat!,
        startLng: widget.startLng!,
        endLocationName: widget.endName!,
        endLat: widget.endLat!,
        endLng: widget.endLng!,
        budget: budget,
        budgetSpent: 0,
        vehicleId: _selectedVehicleId,
        status: 'draft',
        vibeTags: _vibeTags,
        stayPreference: _stayPreference,
        durationDays: _durationDays,
        createdAt: now,
        updatedAt: now,
      );

      final created = await ref.read(tripRepositoryProvider).createTrip(trip);
      if (mounted) {
        context.go('/trip/${created.id}');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to create trip: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isCreating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final vehiclesAsync = ref.watch(vehiclesProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('New Trip')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            TextField(
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: 'Trip Title',
                hintText: 'Weekend Getaway, Road Trip...',
                prefixIcon: Icon(Icons.edit_outlined),
              ),
              textCapitalization: TextCapitalization.words,
            ),
            const SizedBox(height: 20),
            _LocationTile(
              label: 'Start Location',
              name: widget.startName,
              icon: Icons.trip_origin,
              iconColor: colorScheme.primary,
            ),
            const SizedBox(height: 12),
            _LocationTile(
              label: 'End Location',
              name: widget.endName,
              icon: Icons.location_on,
              iconColor: Colors.redAccent,
            ),
            const SizedBox(height: 20),
            TextField(
              controller: _budgetController,
              decoration: const InputDecoration(
                labelText: 'Budget',
                hintText: '5000',
                prefixIcon: Icon(Icons.currency_rupee),
              ),
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[\d.]')),
              ],
            ),
            const SizedBox(height: 20),
            vehiclesAsync.when(
              data: (vehicles) =>               DropdownButtonFormField<String>(
                initialValue: _selectedVehicleId,
                decoration: const InputDecoration(
                  labelText: 'Vehicle',
                  prefixIcon: Icon(Icons.directions_car_outlined),
                ),
                hint: const Text('Select a vehicle'),
                items: vehicles
                    .map((v) => DropdownMenuItem(
                          value: v.id,
                          child: Text('${v.name} (${v.type})'),
                        ))
                    .toList(),
                onChanged: (val) => setState(() => _selectedVehicleId = val),
              ),
              loading: () => const InputDecorator(
                decoration: InputDecoration(
                  labelText: 'Vehicle',
                  prefixIcon: Icon(Icons.directions_car_outlined),
                ),
                child: Text('Loading vehicles...'),
              ),
              error: (e, st) => const InputDecorator(
                decoration: InputDecoration(
                  labelText: 'Vehicle',
                  prefixIcon: Icon(Icons.directions_car_outlined),
                ),
                child: Text('Could not load vehicles'),
              ),
            ),
            const SizedBox(height: 20),
            Text('Stay Preference', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'without',
                  label: Text('Without Stay'),
                  icon: Icon(Icons.directions_car_outlined),
                ),
                ButtonSegment(
                  value: 'with',
                  label: Text('With Stay'),
                  icon: Icon(Icons.hotel_outlined),
                ),
              ],
              selected: {_stayPreference},
              onSelectionChanged: (val) =>
                  setState(() => _stayPreference = val.first),
            ),
            const SizedBox(height: 20),
            Text('Duration (Days)', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    children: [null, 1, 2, 3, 5, 7].map((days) {
                      final isSelected = _durationDays == days;
                      return ChoiceChip(
                        label: Text(days == null ? 'Auto' : '$days day${days > 1 ? 's' : ''}'),
                        selected: isSelected,
                        selectedColor: Theme.of(context).colorScheme.primary,
                        labelStyle: TextStyle(
                          color: isSelected
                              ? Theme.of(context).colorScheme.onPrimary
                              : null,
                          fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                        ),
                        onSelected: (_) => setState(() => _durationDays = days),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text('Vibe Tags', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _vibeController,
                    decoration: const InputDecoration(
                      hintText: 'adventure, chill, scenic...',
                      prefixIcon: Icon(Icons.tag),
                    ),
                    onSubmitted: (_) => _addVibeTag(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: _addVibeTag,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
            if (_vibeTags.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: _vibeTags
                    .map((tag) => Chip(
                          label: Text(tag),
                          deleteIcon: const Icon(Icons.close, size: 16),
                          onDeleted: () =>
                              setState(() => _vibeTags.remove(tag)),
                        ))
                    .toList(),
              ),
            ],
            const SizedBox(height: 32),
            FilledButton.icon(
              onPressed: _isCreating ? null : _createTrip,
              icon: _isCreating
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.route_outlined, size: 20),
              label: Text(_isCreating ? 'Creating...' : 'Create Trip'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(56),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LocationTile extends StatelessWidget {
  const _LocationTile({
    required this.label,
    required this.name,
    required this.icon,
    required this.iconColor,
  });

  final String label;
  final String? name;
  final IconData icon;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withAlpha(60),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(40)),
      ),
      child: Row(
        children: [
          Icon(icon, color: iconColor, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  name ?? 'Not selected',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: name != null
                        ? colorScheme.onSurface
                        : colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (name != null)
            Icon(Icons.check_circle, color: Colors.green, size: 18),
        ],
      ),
    );
  }
}
