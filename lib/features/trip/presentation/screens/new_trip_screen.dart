import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/core/services/analytics.dart';
import 'package:travelino/core/services/geocoding_service.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/widgets/bottom_action_bar.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';

class NewTripScreen extends ConsumerStatefulWidget {
  const NewTripScreen({
    super.key,
    this.startName,
    this.startLat,
    this.startLng,
    this.endName,
    this.endLat,
    this.endLng,
    this.waypoints,
  });

  final String? startName;
  final double? startLat;
  final double? startLng;
  final String? endName;
  final double? endLat;
  final double? endLng;
  final List<dynamic>? waypoints;

  @override
  ConsumerState<NewTripScreen> createState() => _NewTripScreenState();
}

class _NewTripScreenState extends ConsumerState<NewTripScreen> {
  final _titleController = TextEditingController();
  final _budgetController = TextEditingController();

  String? _selectedVehicleId;
  String _stayPreference = 'without';
  int _durationDays = 1;
  bool _isCreating = false;
  bool _showOptional = false;
  String? _budgetError;

  /// A trip this screen created in an attempt that then failed, and that
  /// couldn't be rolled back. The next attempt removes it first, so a retry
  /// never leaves a duplicate draft behind.
  String? _orphanTripId;

  /// Digits with at most one decimal point and two decimals.
  static final _budgetPattern = RegExp(r'^\d*\.?\d{0,2}');

  @override
  void initState() {
    super.initState();
    if (widget.endName != null && widget.endName!.isNotEmpty) {
      _titleController.text = 'Trip to ${widget.endName}';
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _budgetController.dispose();
    super.dispose();
  }

  Future<void> _createTrip({bool manual = false}) async {
    if (widget.startName == null ||
        widget.endName == null ||
        widget.startLat == null ||
        widget.startLng == null ||
        widget.endLat == null ||
        widget.endLng == null) {
      context.showErrorToast('Start and end locations are required');
      return;
    }

    final budgetText = _budgetController.text.trim();
    final budget = budgetText.isNotEmpty ? double.tryParse(budgetText) : null;
    if (budgetText.isNotEmpty && (budget == null || budget <= 0)) {
      setState(() {
        _showOptional = true;
        _budgetError = 'Enter an amount like 5000 or 2500.50';
      });
      return;
    }

    setState(() {
      _isCreating = true;
      _budgetError = null;
    });

    final tripRepo = ref.read(tripRepositoryProvider);
    final stopRepo = ref.read(stopRepositoryProvider);
    Trip? created;
    try {
      final user = ref.read(currentUserProvider);
      if (user == null) throw Exception('Not logged in');

      if (_orphanTripId != null) {
        await tripRepo.deleteTrip(_orphanTripId!);
        _orphanTripId = null;
      }

      final now = DateTime.now();

      // Detect the trip's currency from the start location. Best-effort —
      // null on failure, in which case the UI falls back to profile currency.
      final detectedCountry = await ref
          .read(geocodingServiceProvider)
          .countryCodeForCoordinates(widget.startLat!, widget.startLng!);
      final tripCurrency = currencyForCountry(detectedCountry);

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
        vibeTags: const [],
        stayPreference: _stayPreference,
        durationDays: _durationDays,
        currency: tripCurrency,
        createdAt: now,
        updatedAt: now,
      );

      final newTrip = await tripRepo.createTrip(trip);
      created = newTrip;

      final stopsToAdd = <Stop>[];
      // Save any waypoints as selected stops
      if (widget.waypoints != null && widget.waypoints!.isNotEmpty) {
        for (var i = 0; i < widget.waypoints!.length; i++) {
          final wp = widget.waypoints![i] as Map<String, dynamic>;
          final lat = (wp['lat'] as num?)?.toDouble();
          final lng = (wp['lng'] as num?)?.toDouble();
          if (lat == null || lng == null) continue;
          final stop = Stop(
            id: '',
            tripId: newTrip.id,
            name: wp['name'] as String? ?? 'Waypoint',
            lat: lat,
            lng: lng,
            entryFee: 0.0,
            vibeTags: const [],
            isHiddenGem: false,
            isSelected: true,
            orderIndex: i,
            photoUrls: const [],
            createdAt: now,
            updatedAt: now,
          );
          stopsToAdd.add(stop);
        }
      }
      var savedStops = const <Stop>[];
      if (stopsToAdd.isNotEmpty) {
        // One INSERT, so the waypoints are saved all-or-nothing. Read them
        // back for their real ids: discovery keys places by stop id.
        await stopRepo.addStops(stopsToAdd);
        savedStops = await stopRepo.getStopsForTrip(newTrip.id);
      }

      Analytics.tripCreated(
        tripId: newTrip.id,
        destination: newTrip.endLocationName,
        durationDays: newTrip.durationDays,
      );
      if (mounted) {
        ref.invalidate(recentTripsProvider);
        if (manual) {
          // Skip AI discovery — go straight to the hand-built plan editor.
          context.push('/trip/${newTrip.id}/build');
        } else {
          final vehicle = ref
              .read(vehiclesProvider)
              .valueOrNull
              ?.where((v) => v.id == _selectedVehicleId)
              .firstOrNull;
          context.push(
            '/trip/${newTrip.id}/preferences',
            extra: {'trip': newTrip, 'stops': savedStops, 'vehicle': vehicle},
          );
        }
      }
    } catch (e) {
      debugPrint('Trip creation failed: $e');
      // Roll back a half-created trip (its stops cascade) so the retry the
      // error invites doesn't leave a duplicate behind.
      final orphan = created;
      if (orphan != null) {
        try {
          await tripRepo.deleteTrip(orphan.id);
        } catch (_) {
          _orphanTripId = orphan.id;
        }
      }
      if (mounted) {
        context.showErrorToast('Could not create trip. Please try again.');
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

    return PopScope(
      canPop: !_isCreating,
      child: Scaffold(
        appBar: AppBar(title: const Text('Trip Details')),
        body: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                children: [
                  // Route summary
                  _RouteSummary(
                    startName: widget.startName,
                    endName: widget.endName,
                    waypoints: widget.waypoints,
                  ),
                  const SizedBox(height: 28),

                  // Trip title
                  TextField(
                    onTapOutside: (_) =>
                        FocusManager.instance.primaryFocus?.unfocus(),
                    controller: _titleController,
                    decoration: InputDecoration(
                      hintText: 'Give your trip a name',
                      prefixIcon: Icon(
                        Icons.edit_rounded,
                        color: colorScheme.onSurfaceVariant,
                        size: 20,
                      ),
                      filled: true,
                    ),
                    textCapitalization: TextCapitalization.words,
                  ),
                  const SizedBox(height: 24),

                  // Stay preference
                  Text('Trip Type', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: _OptionCard(
                          icon: Icons.directions_car_rounded,
                          label: 'Without stay',
                          sublabel: 'No overnight stay',
                          isSelected: _stayPreference == 'without',
                          onTap: () =>
                              setState(() => _stayPreference = 'without'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _OptionCard(
                          icon: Icons.hotel_rounded,
                          label: 'With stay',
                          sublabel: 'Include hotels',
                          isSelected: _stayPreference == 'with',
                          onTap: () => setState(() => _stayPreference = 'with'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),

                  // Duration
                  Text('Duration', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ...[1, 2, 3, 4, 5, 6, 7].map((days) {
                          final isSelected = _durationDays == days;
                          return Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text('$days day${days > 1 ? 's' : ''}'),
                              selected: isSelected,
                              onSelected: (_) =>
                                  setState(() => _durationDays = days),
                            ),
                          );
                        }),
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(
                              ![1, 2, 3, 4, 5, 6, 7].contains(_durationDays)
                                  ? '$_durationDays days'
                                  : 'Custom',
                            ),
                            selected: ![
                              1,
                              2,
                              3,
                              4,
                              5,
                              6,
                              7,
                            ].contains(_durationDays),
                            avatar: const Icon(Icons.edit_rounded, size: 14),
                            onSelected: (_) async {
                              final result = await showDialog<int>(
                                context: context,
                                builder: (ctx) {
                                  int val = _durationDays;
                                  return AlertDialog(
                                    title: const Text('Custom Duration'),
                                    content: StatefulBuilder(
                                      builder: (ctx2, setstate) => Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          IconButton(
                                            icon: const Icon(
                                              Icons.remove_rounded,
                                            ),
                                            onPressed: val > 1
                                                ? () => setstate(() => val--)
                                                : null,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            '$val',
                                            style: Theme.of(ctx2)
                                                .textTheme
                                                .headlineSmall
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                          const SizedBox(width: 8),
                                          IconButton(
                                            icon: const Icon(Icons.add_rounded),
                                            onPressed: val < 30
                                                ? () => setstate(() => val++)
                                                : null,
                                          ),
                                        ],
                                      ),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(ctx),
                                        child: const Text('Cancel'),
                                      ),
                                      FilledButton(
                                        onPressed: () =>
                                            Navigator.pop(ctx, val),
                                        child: const Text('Set'),
                                      ),
                                    ],
                                  );
                                },
                              );
                              if (result != null)
                                setState(() => _durationDays = result);
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),

                  // Optional section toggle
                  GestureDetector(
                    onTap: () => setState(() => _showOptional = !_showOptional),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHighest.withAlpha(
                          50,
                        ),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _showOptional
                                ? Icons.keyboard_arrow_up_rounded
                                : Icons.keyboard_arrow_down_rounded,
                            color: colorScheme.onSurfaceVariant,
                            size: 22,
                          ),
                          const SizedBox(width: 10),
                          Text(
                            'Budget & Vehicle',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                        ],
                      ),
                    ),
                  ),

                  // Optional fields
                  AnimatedCrossFade(
                    firstChild: const SizedBox.shrink(),
                    secondChild: Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            onTapOutside: (_) =>
                                FocusManager.instance.primaryFocus?.unfocus(),
                            controller: _budgetController,
                            onChanged: (_) {
                              if (_budgetError != null) {
                                setState(() => _budgetError = null);
                              }
                            },
                            decoration: InputDecoration(
                              hintText: 'Budget (optional)',
                              errorText: _budgetError,
                              prefixIcon: Icon(
                                Icons.account_balance_wallet_outlined,
                                color: colorScheme.onSurfaceVariant,
                                size: 20,
                              ),
                              filled: true,
                            ),
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            inputFormatters: [
                              FilteringTextInputFormatter.allow(
                                _budgetPattern,
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          vehiclesAsync.when(
                            data: (vehicles) {
                              if (vehicles.isEmpty) {
                                return GestureDetector(
                                  onTap: () => context.push('/vehicles'),
                                  child: Container(
                                    padding: const EdgeInsets.all(16),
                                    decoration: BoxDecoration(
                                      color: colorScheme.surfaceContainerHighest
                                          .withAlpha(50),
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(
                                        color: colorScheme.outlineVariant,
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.directions_car_outlined,
                                          color: colorScheme.onSurfaceVariant,
                                          size: 20,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Text(
                                            'Add a vehicle for fuel estimates',
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(
                                                  color: colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                          ),
                                        ),
                                        Icon(
                                          Icons.add_rounded,
                                          color: colorScheme.secondary,
                                          size: 20,
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              }
                              return DropdownButtonFormField<String>(
                                initialValue: _selectedVehicleId,
                                decoration: InputDecoration(
                                  hintText: 'Select vehicle',
                                  prefixIcon: Icon(
                                    Icons.directions_car_outlined,
                                    color: colorScheme.onSurfaceVariant,
                                    size: 20,
                                  ),
                                  filled: true,
                                ),
                                items: vehicles
                                    .map(
                                      (v) => DropdownMenuItem(
                                        value: v.id,
                                        child: Text(
                                          '${v.name} · ${v.mileageKmPerLiter} km/L',
                                        ),
                                      ),
                                    )
                                    .toList(),
                                onChanged: (val) =>
                                    setState(() => _selectedVehicleId = val),
                              );
                            },
                            loading: () => const LinearProgressIndicator(),
                            error: (_, _) => const SizedBox.shrink(),
                          ),
                        ],
                      ),
                    ),
                    crossFadeState: _showOptional
                        ? CrossFadeState.showSecond
                        : CrossFadeState.showFirst,
                    duration: const Duration(milliseconds: 250),
                  ),
                ],
              ),
            ),

            // Bottom CTA
            BottomActionBar(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: double.infinity,
                    height: 56,
                    child: FilledButton.icon(
                      onPressed: _isCreating ? null : () => _createTrip(),
                      icon: _isCreating
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.auto_awesome_rounded),
                      label: Text(
                        _isCreating ? 'Creating…' : 'Plan with AI',
                        style: const TextStyle(fontSize: 16),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: OutlinedButton.icon(
                      onPressed: _isCreating ? null : () => _createTrip(manual: true),
                      icon: const Icon(Icons.edit_note_rounded),
                      label: const Text('Build it myself',
                          style: TextStyle(fontSize: 15)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RouteSummary extends StatelessWidget {
  const _RouteSummary({this.startName, this.endName, this.waypoints});

  final String? startName;
  final String? endName;
  final List<dynamic>? waypoints;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    // Show at most 3 waypoints; if more, show a "+N more" label.
    final allWaypoints = waypoints ?? const [];
    final displayWaypoints = allWaypoints.take(3).toList();
    final extraCount = allWaypoints.length - displayWaypoints.length;

    // Each segment between stops needs a connector line.
    // Total segments = 1 (start→wp1) + (wpN→end); height scales with count.
    final connectorHeight = 24.0;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.secondary.withAlpha(15),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colorScheme.secondary.withAlpha(30)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Left gutter: dots and connectors
          Column(
            children: [
              // Start dot
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: colorScheme.secondary,
                  shape: BoxShape.circle,
                ),
              ),
              // Connector + waypoint dot for each waypoint
              ...displayWaypoints.map(
                (_) => Column(
                  children: [
                    Container(
                      width: 1.5,
                      height: connectorHeight,
                      color: colorScheme.secondary.withAlpha(60),
                    ),
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: colorScheme.secondary.withAlpha(160),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ],
                ),
              ),
              // Connector to end
              Container(
                width: 1.5,
                height: connectorHeight,
                color: colorScheme.secondary.withAlpha(60),
              ),
              Icon(
                Icons.location_on_rounded,
                size: 16,
                color: colorScheme.tertiary,
              ),
            ],
          ),
          const SizedBox(width: 14),
          // Right column: labels
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  startName ?? 'Starting point',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                ...displayWaypoints.map((wp) {
                  final name =
                      (wp as Map<String, dynamic>)['name'] as String? ?? '';
                  return Padding(
                    padding: EdgeInsets.only(top: connectorHeight - 4),
                    child: Text(
                      name,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                }),
                if (extraCount > 0)
                  Padding(
                    padding: EdgeInsets.only(top: connectorHeight - 4),
                    child: Text(
                      '+ $extraCount more',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                SizedBox(
                  height: (displayWaypoints.isEmpty && extraCount == 0)
                      ? connectorHeight
                      : connectorHeight - 4,
                ),
                Text(
                  endName ?? 'Destination',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OptionCard extends StatelessWidget {
  const _OptionCard({
    required this.icon,
    required this.label,
    required this.sublabel,
    required this.isSelected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String sublabel;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: isSelected
              ? colorScheme.secondary.withAlpha(15)
              : colorScheme.surfaceContainerHighest.withAlpha(40),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected
                ? colorScheme.secondary
                : colorScheme.outlineVariant,
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              color: isSelected
                  ? colorScheme.secondary
                  : colorScheme.onSurfaceVariant,
              size: 28,
            ),
            const SizedBox(height: 10),
            Text(
              label,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: isSelected
                    ? colorScheme.secondary
                    : colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              sublabel,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
