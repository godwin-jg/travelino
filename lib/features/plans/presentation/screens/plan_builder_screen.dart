import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';
import 'package:travelino/features/home/presentation/widgets/place_search_bar.dart';
import 'package:travelino/features/plans/data/builder_event.dart';
import 'package:travelino/features/plans/presentation/providers/plan_builder_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/trip.dart';

/// First-class manual plan builder. Users curate real places into days, set
/// durations/notes, optionally hand-edit times, and one-tap auto-schedule —
/// producing the same `ai_itinerary` JSON the AI builder makes.
class PlanBuilderScreen extends ConsumerWidget {
  const PlanBuilderScreen({super.key, required this.tripId});

  final String tripId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tripAsync = ref.watch(tripDetailProvider(tripId));
    final controller = ref.read(planBuilderControllerProvider(tripId).notifier);
    final state = ref.watch(planBuilderControllerProvider(tripId));

    // Seed the builder from the trip's existing itinerary once it loads.
    tripAsync.whenData((trip) {
      if (trip != null && !state.initialized) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          controller.initialize(trip);
        });
      }
    });

    return BackToFallback(
      fallback: '/home',
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => popOrGo(context, '/home'),
          ),
          title: const Text('Build your plan'),
          actions: [
            IconButton(
              tooltip: 'Add day',
              icon: const Icon(Icons.add_box_outlined),
              onPressed: controller.addDay,
            ),
          ],
        ),
        body: tripAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) =>
              const Center(child: Text('Could not load this trip.')),
          data: (trip) {
            if (trip == null) {
              return const Center(child: Text('Trip not found.'));
            }
            return _Body(tripId: tripId, trip: trip, state: state);
          },
        ),
        bottomNavigationBar: tripAsync.valueOrNull == null
            ? null
            : _BottomBar(tripId: tripId, trip: tripAsync.value!, state: state),
      ),
    );
  }
}

class _Body extends ConsumerWidget {
  const _Body({required this.tripId, required this.trip, required this.state});

  final String tripId;
  final Trip trip;
  final PlanBuilderState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(planBuilderControllerProvider(tripId).notifier);

    // Computed start times keyed by event localId, from the live schedule.
    final startTimes = <String, String>{};
    for (final e in (state.preview['timeline'] as List)) {
      final id = (e as Map)['_local_id'];
      if (id is String) startTimes[id] = e['time'] as String? ?? '';
    }
    final totalKm = (state.preview['total_distance_km'] as num?) ?? 0;
    final totalCost = (state.preview['total_cost_estimate'] as num?) ?? 0;

    if (state.events.isEmpty) {
      return _EmptyState(onAdd: () => _addToDay(context, ref, 1));
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        // Summary chips
        Wrap(
          spacing: 8,
          children: [
            if (totalKm > 0)
              Chip(
                avatar: const Icon(Icons.route_rounded, size: 16),
                label: Text('${totalKm.round()} km'),
              ),
            if (totalCost > 0)
              Chip(
                avatar: const Icon(Icons.payments_rounded, size: 16),
                label: Text('~${totalCost.round()} ${trip.currency ?? ''}'.trim()),
              ),
          ],
        ),
        const SizedBox(height: 8),
        for (int day = 1; day <= state.dayCount; day++)
          _DaySection(
            day: day,
            events: state.eventsForDay(day),
            startTimes: startTimes,
            currency: trip.currency,
            onReorder: (o, n) => controller.reorderWithinDay(day, o, n),
            onEdit: (e) => _editEvent(context, ref, e),
            onAdd: () => _addToDay(context, ref, day),
          ),
      ],
    );
  }

  Future<void> _addToDay(BuildContext context, WidgetRef ref, int day) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.place_rounded),
              title: const Text('Add a place'),
              subtitle: const Text('Search a real attraction, viewpoint, hotel…'),
              onTap: () => Navigator.pop(ctx, 'place'),
            ),
            const Divider(height: 1),
            for (final m in kManualEventTypes)
              ListTile(
                leading: Icon(m.icon),
                title: Text(m.label),
                onTap: () => Navigator.pop(ctx, 'type:${m.type}'),
              ),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return;

    final controller = ref.read(planBuilderControllerProvider(tripId).notifier);
    if (choice == 'place') {
      await _addPlace(context, ref, day);
    } else if (choice.startsWith('type:')) {
      controller.addManualEvent(day: day, type: choice.substring(5));
    }
  }

  Future<void> _addPlace(BuildContext context, WidgetRef ref, int day) async {
    final places = ref.read(placesServiceProvider);
    final controller = ref.read(planBuilderControllerProvider(tripId).notifier);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
          top: 4,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Add a place to Day $day',
                style: Theme.of(ctx).textTheme.titleMedium),
            const SizedBox(height: 12),
            PlaceSearchBar(
              placesService: places,
              hintText: 'Search a place…',
              onPlaceSelected: (name, placeId, lat, lng) async {
                double? plat = lat, plng = lng;
                if (plat == null || plng == null) {
                  // Autocomplete didn't carry coords — resolve via details.
                  try {
                    final d = await places.getPlaceDetails(
                      placeId: placeId,
                      fields: PlaceFields.location,
                    );
                    final loc = (d['geometry'] as Map?)?['location'] as Map?;
                    plat = (loc?['lat'] as num?)?.toDouble();
                    plng = (loc?['lng'] as num?)?.toDouble();
                  } catch (_) {}
                }
                if (plat == null || plng == null) {
                  if (ctx.mounted) Navigator.pop(ctx);
                  return;
                }
                controller.addPlace(
                  day: day,
                  name: name,
                  lat: plat,
                  lng: plng,
                  placeId: placeId,
                );
                if (ctx.mounted) Navigator.pop(ctx);
              },
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Future<void> _editEvent(
      BuildContext context, WidgetRef ref, BuilderEvent event) async {
    final controller = ref.read(planBuilderControllerProvider(tripId).notifier);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _EventEditSheet(
        event: event,
        dayCount: state.dayCount,
        onSave: controller.updateEvent,
        onDelete: () => controller.removeEvent(event.localId),
      ),
    );
  }
}

class _DaySection extends StatelessWidget {
  const _DaySection({
    required this.day,
    required this.events,
    required this.startTimes,
    required this.currency,
    required this.onReorder,
    required this.onEdit,
    required this.onAdd,
  });

  final int day;
  final List<BuilderEvent> events;
  final Map<String, String> startTimes;
  final String? currency;
  final void Function(int oldIndex, int newIndex) onReorder;
  final void Function(BuilderEvent event) onEdit;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
          child: Text(
            'Day $day',
            style: theme.textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
        if (events.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('Nothing planned yet.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          )
        else
          ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: events.length,
            onReorder: onReorder,
            itemBuilder: (context, i) {
              final e = events[i];
              return _EventRow(
                key: ValueKey(e.localId),
                index: i,
                event: e,
                startTime: startTimes[e.localId],
                currency: currency,
                onTap: () => onEdit(e),
              );
            },
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: onAdd,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: Text('Add to Day $day'),
          ),
        ),
      ],
    );
  }
}

class _EventRow extends StatelessWidget {
  const _EventRow({
    super.key,
    required this.index,
    required this.event,
    required this.startTime,
    required this.currency,
    required this.onTap,
  });

  final int index;
  final BuilderEvent event;
  final String? startTime;
  final String? currency;
  final VoidCallback onTap;

  IconData get _icon {
    for (final m in kManualEventTypes) {
      if (m.type == event.type) return m.icon;
    }
    return switch (event.type) {
      'hidden_gem' => Icons.diamond_rounded,
      'viewpoint' => Icons.landscape_rounded,
      'photo_op' => Icons.photo_camera_rounded,
      'hotel' => Icons.hotel_rounded,
      _ => Icons.place_rounded,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final meta = <String>[
      if (startTime != null && startTime!.isNotEmpty) startTime!,
      if (event.durationMinutes > 0) '${event.durationMinutes}m',
      if (event.costEstimate != null)
        '${event.costEstimate!.round()} ${currency ?? ''}'.trim(),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(_icon, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(event.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w700)),
                      if (meta.isNotEmpty)
                        Text(meta.join(' · '),
                            style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                ReorderableDragStartListener(
                  index: index,
                  child: Icon(Icons.drag_handle_rounded,
                      color: theme.colorScheme.onSurfaceVariant
                          .withValues(alpha: 0.6)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BottomBar extends ConsumerWidget {
  const _BottomBar({required this.tripId, required this.trip, required this.state});

  final String tripId;
  final Trip trip;
  final PlanBuilderState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(planBuilderControllerProvider(tripId).notifier);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: state.events.isEmpty ? null : controller.autoSchedule,
                icon: const Icon(Icons.auto_fix_high_rounded, size: 18),
                label: const Text('Auto-schedule'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                onPressed: state.saving || state.events.isEmpty
                    ? null
                    : () async {
                        final ok = await controller.save(trip);
                        if (!context.mounted) return;
                        if (ok) {
                          context.showSuccessToast('Plan saved');
                          context.go('/trip/$tripId');
                        } else {
                          context.showErrorToast("Couldn't save your plan.");
                        }
                      },
                icon: state.saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.check_rounded, size: 18),
                label: Text(state.saving ? 'Saving…' : 'Save plan'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onAdd});
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.edit_location_alt_rounded,
                size: 56, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 16),
            Text('Start building your plan',
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text(
              'Add real places and stops day by day, then auto-schedule to fill '
              'in times and drives.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add your first place'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Per-event editor: type, day, optional fixed start time, duration, cost,
/// tip, hidden-gem flag.
class _EventEditSheet extends StatefulWidget {
  const _EventEditSheet({
    required this.event,
    required this.dayCount,
    required this.onSave,
    required this.onDelete,
  });

  final BuilderEvent event;
  final int dayCount;
  final void Function(BuilderEvent) onSave;
  final VoidCallback onDelete;

  @override
  State<_EventEditSheet> createState() => _EventEditSheetState();
}

class _EventEditSheetState extends State<_EventEditSheet> {
  late final TextEditingController _title;
  late final TextEditingController _tip;
  late final TextEditingController _costCtrl;
  late int _day;
  late int _duration;
  double? _cost;
  late bool _hiddenGem;
  TimeOfDay? _time;

  @override
  void initState() {
    super.initState();
    final e = widget.event;
    _title = TextEditingController(text: e.title);
    _tip = TextEditingController(text: e.tip ?? '');
    _costCtrl = TextEditingController(
        text: e.costEstimate == null ? '' : e.costEstimate!.round().toString());
    _day = e.day;
    _duration = e.durationMinutes;
    _cost = e.costEstimate;
    _hiddenGem = e.isHiddenGem;
    final parts = e.time?.split(':');
    if (parts != null && parts.length == 2) {
      _time = TimeOfDay(
        hour: int.tryParse(parts[0]) ?? 9,
        minute: int.tryParse(parts[1]) ?? 0,
      );
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _tip.dispose();
    _costCtrl.dispose();
    super.dispose();
  }

  void _commit() {
    final timeStr = _time == null
        ? null
        : '${_time!.hour.toString().padLeft(2, '0')}:'
            '${_time!.minute.toString().padLeft(2, '0')}';
    widget.onSave(widget.event.copyWith(
      title: _title.text.trim().isEmpty ? widget.event.title : _title.text.trim(),
      day: _day,
      durationMinutes: _duration,
      costEstimate: _cost,
      clearCost: _cost == null,
      tip: _tip.text.trim(),
      isHiddenGem: _hiddenGem,
      time: timeStr,
      clearTime: timeStr == null,
    ));
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 4,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _title,
              decoration: const InputDecoration(labelText: 'Title'),
              textCapitalization: TextCapitalization.sentences,
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<int>(
                    initialValue: _day,
                    decoration: const InputDecoration(labelText: 'Day'),
                    items: [
                      for (int d = 1; d <= widget.dayCount; d++)
                        DropdownMenuItem(value: d, child: Text('Day $d')),
                    ],
                    onChanged: (v) => setState(() => _day = v ?? _day),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: InkWell(
                    onTap: () async {
                      final picked = await showTimePicker(
                        context: context,
                        initialTime: _time ?? const TimeOfDay(hour: 9, minute: 0),
                      );
                      if (picked != null) setState(() => _time = picked);
                    },
                    child: InputDecorator(
                      decoration: InputDecoration(
                        labelText: 'Start time',
                        suffixIcon: _time != null
                            ? IconButton(
                                icon: const Icon(Icons.clear, size: 18),
                                onPressed: () => setState(() => _time = null),
                              )
                            : const Icon(Icons.schedule_rounded),
                      ),
                      child: Text(_time?.format(context) ?? 'Auto'),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Duration: $_duration min',
                style: theme.textTheme.labelLarge),
            Slider(
              value: _duration.toDouble().clamp(0, 300),
              min: 0,
              max: 300,
              divisions: 20,
              label: '$_duration min',
              onChanged: (v) => setState(() => _duration = v.round()),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _costCtrl,
              decoration: const InputDecoration(labelText: 'Cost estimate'),
              keyboardType: TextInputType.number,
              onChanged: (v) => _cost = double.tryParse(v.trim()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _tip,
              decoration: const InputDecoration(
                labelText: 'Tip / note',
                hintText: 'Anything fellow travellers should know',
              ),
              maxLines: 2,
              textCapitalization: TextCapitalization.sentences,
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Hidden gem'),
              value: _hiddenGem,
              onChanged: (v) => setState(() => _hiddenGem = v),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton.icon(
                  onPressed: () {
                    widget.onDelete();
                    Navigator.pop(context);
                  },
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Remove'),
                  style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.error),
                ),
                const Spacer(),
                FilledButton(onPressed: _commit, child: const Text('Done')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
