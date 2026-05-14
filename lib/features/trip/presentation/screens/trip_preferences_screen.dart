import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/ui/ui.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/shared/widgets/bottom_action_bar.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

/// Collects travel preferences (date/time, vibe, pace) before discovery.
///
/// Inserted between [NewTripScreen] and [RouteDiscoveryScreen] so that the
/// discovery pass can use the user's mood and schedule to rank results.
class TripPreferencesScreen extends ConsumerStatefulWidget {
  const TripPreferencesScreen({
    super.key,
    required this.trip,
    required this.stops,
    this.vehicle,
  });

  final Trip trip;
  final List<Stop> stops;
  final Vehicle? vehicle;

  @override
  ConsumerState<TripPreferencesScreen> createState() =>
      _TripPreferencesScreenState();
}

class _TripPreferencesScreenState extends ConsumerState<TripPreferencesScreen> {
  late DateTime _startDate;
  late List<TimeOfDay> _dailyTimes;
  bool _pickedCustomDate = false;
  bool _customizePerDay = false;

  final _selectedVibes = <String>{};
  String _selectedPace = 'Moderate';

  static const _vibeOptions = <_VibeOption>[
    _VibeOption('Adventure', Icons.terrain_rounded, 'Thrilling roads & trails'),
    _VibeOption('Spiritual', Icons.temple_hindu_rounded, 'Temples & sacred sites'),
    _VibeOption('Scenic', Icons.landscape_rounded, 'Views & photo stops'),
    _VibeOption('Foodie', Icons.restaurant_rounded, 'Local food & markets'),
    _VibeOption('Budget', Icons.savings_rounded, 'Free & low-cost spots'),
    _VibeOption('Offbeat', Icons.explore_rounded, 'Hidden gems & less-known'),
  ];

  static const _paceDescriptions = {
    'Relaxed': 'Fewer stops, longer stays',
    'Moderate': 'Balanced sightseeing',
    'Full': 'See as much as possible',
  };

  static const _paceIcons = {
    'Relaxed': Icons.self_improvement_rounded,
    'Moderate': Icons.directions_walk_rounded,
    'Full': Icons.speed_rounded,
  };

  @override
  void initState() {
    super.initState();
    _startDate = DateTime.now().add(const Duration(days: 1));

    final days = widget.trip.durationDays ?? 1;
    final initialTime = widget.trip.startedAt != null
        ? TimeOfDay.fromDateTime(widget.trip.startedAt!)
        : const TimeOfDay(hour: 7, minute: 0);
    // Start with a uniform schedule across every day. Per-day overrides are
    // opt-in via the "Customize per day" toggle so the default view stays
    // calm even for a 10-day trip.
    _dailyTimes = List.generate(days, (_) => initialTime);

    // Pre-fill from trip if vibes were already set (e.g. re-visiting prefs)
    _selectedVibes.addAll(widget.trip.vibeTags.where(
      (v) => !v.startsWith('Pace:'),
    ));
    final existingPace = widget.trip.vibeTags
        .where((v) => v.startsWith('Pace:'))
        .map((v) => v.replaceFirst('Pace: ', ''))
        .firstOrNull;
    if (existingPace != null &&
        _paceDescriptions.containsKey(existingPace)) {
      _selectedPace = existingPace;
    }
  }

  void _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _startDate,
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked != null && mounted) {
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      setState(() {
        _startDate = picked;
        _pickedCustomDate =
            !_isSameDay(picked, DateTime.now()) && !_isSameDay(picked, tomorrow);
      });
    }
  }

  Future<void> _pickDayTime(int dayIndex) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _dailyTimes[dayIndex],
    );
    if (picked != null && mounted) {
      setState(() => _dailyTimes[dayIndex] = picked);
    }
  }

  Future<void> _pickUniformTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _dailyTimes[0],
    );
    if (picked != null && mounted) {
      setState(() {
        _dailyTimes = List.filled(_dailyTimes.length, picked);
      });
    }
  }

  void _toggleCustomizePerDay() {
    setState(() {
      if (_customizePerDay) {
        // Collapsing back to uniform — flatten every day to Day 1's time so
        // the collapsed row has a single, unambiguous value to display.
        _dailyTimes = List.filled(_dailyTimes.length, _dailyTimes[0]);
      }
      _customizePerDay = !_customizePerDay;
    });
  }

  bool _isSaving = false;

  Future<void> _continue() async {
    setState(() => _isSaving = true);

    final vibeTags = [
      ..._selectedVibes,
      'Pace: $_selectedPace',
    ];

    // Combine the date picker + time picker into one DateTime so that:
    //   • Gemini's crowd-awareness prompt uses the actual travel date
    //   • estimatedArrivalTimesProvider uses the correct departure time
    //     to stamp marker "ETA" labels in the map view
    final day1Time = _dailyTimes[0];
    final plannedDeparture = DateTime(
      _startDate.year,
      _startDate.month,
      _startDate.day,
      day1Time.hour,
      day1Time.minute,
    );

    final updatedTrip = widget.trip.copyWith(
      vibeTags: vibeTags,
      startedAt: plannedDeparture,
    );

    try {
      // Persist both changes so every screen that reads from the DB
      // (tripDetailProvider → estimatedArrivalTimesProvider, etc.)
      // gets the planned departure without needing in-memory threading.
      await ref
          .read(tripDetailRepositoryProvider)
          .updateTrip(updatedTrip);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save trip preferences. Please try again.'),
        ),
      );
      debugPrint('Failed to save trip preferences: $e');
      return;
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }

    if (!mounted) return;
    context.push('/trip/${widget.trip.id}/discover', extra: {
      'trip': updatedTrip,
      'stops': widget.stops,
      'vehicle': widget.vehicle,
      'dailyTimes': _dailyTimes,
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Trip Preferences')),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.sm,
                AppSpacing.lg,
                AppSpacing.xl,
              ),
              children: [
                // Route summary
                _RouteBanner(trip: widget.trip),
                const SizedBox(height: AppSpacing.xxl),

                // ── Date & Time ────────────────────────────────────────────
                _SectionLabel(
                  icon: Icons.calendar_month_rounded,
                  label: 'When do you start?',
                ),
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    _DateShortcutChip(
                      label: 'Today',
                      selected: _isSameDay(_startDate, DateTime.now()),
                      onTap: () => setState(() {
                        _startDate = DateTime.now();
                        _pickedCustomDate = false;
                      }),
                    ),
                    const SizedBox(width: 8),
                    _DateShortcutChip(
                      label: 'Tomorrow',
                      selected: _isSameDay(_startDate,
                          DateTime.now().add(const Duration(days: 1))),
                      disabled: _pickedCustomDate,
                      onTap: () => setState(() {
                        _startDate =
                            DateTime.now().add(const Duration(days: 1));
                        _pickedCustomDate = false;
                      }),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _DateTimeCard(
                  icon: Icons.event_rounded,
                  label: _formatDate(_startDate),
                  sublabel: 'Start date',
                  onTap: _pickDate,
                ),
                const SizedBox(height: AppSpacing.md),
                if ((widget.trip.durationDays ?? 1) == 1)
                  _DateTimeCard(
                    icon: Icons.schedule_rounded,
                    label: _dailyTimes[0].format(context),
                    sublabel: 'Departure time',
                    onTap: () => _pickDayTime(0),
                  )
                else
                  _DailyTimesEditor(
                    dailyTimes: _dailyTimes,
                    customizePerDay: _customizePerDay,
                    onPickUniformTime: _pickUniformTime,
                    onPickDayTime: _pickDayTime,
                    onToggleCustomize: _toggleCustomizePerDay,
                  ),
                const SizedBox(height: AppSpacing.xxxl),

                // ── Pace ───────────────────────────────────────────────────
                _SectionLabel(
                  icon: Icons.speed_rounded,
                  label: 'Travel pace',
                ),
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: _paceDescriptions.entries.map((e) {
                    final isActive = _selectedPace == e.key;
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: e.key != _paceDescriptions.keys.last
                              ? AppSpacing.sm
                              : 0,
                        ),
                        child: _PaceCard(
                          label: e.key,
                          description: e.value,
                          icon: _paceIcons[e.key]!,
                          isActive: isActive,
                          onTap: () =>
                              setState(() => _selectedPace = e.key),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: AppSpacing.xxxl),

                // ── Vibes ──────────────────────────────────────────────────
                _SectionLabel(
                  icon: Icons.auto_awesome_rounded,
                  label: 'Trip vibes',
                  trailing: _selectedVibes.isNotEmpty
                      ? Text(
                          '${_selectedVibes.length} selected',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: cs.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        )
                      : null,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Pick what matters — we\'ll prioritize matching places',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: _vibeOptions.map((vibe) {
                    final isActive = _selectedVibes.contains(vibe.label);
                    return AppPill(
                      label: vibe.label,
                      icon: vibe.icon,
                      selected: isActive,
                      onTap: () {
                        setState(() {
                          if (isActive) {
                            _selectedVibes.remove(vibe.label);
                          } else {
                            _selectedVibes.add(vibe.label);
                          }
                        });
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: AppSpacing.huge),
              ],
            ),
          ),

          // ── Bottom CTA ─────────────────────────────────────────────────
          BottomActionBar(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              AppSpacing.md,
              AppSpacing.xl,
              AppSpacing.md,
            ),
            child: SizedBox(
              width: double.infinity,
              height: 56,
              child: FilledButton.icon(
                onPressed: _isSaving ? null : _continue,
                icon: _isSaving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.travel_explore_rounded, size: 20),
                label: const Text(
                  'Discover Places',
                  style: TextStyle(fontSize: 16),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  String _formatDate(DateTime d) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return '${days[d.weekday - 1]}, ${d.day} ${months[d.month - 1]}';
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Private helpers
// ─────────────────────────────────────────────────────────────────────────────

class _VibeOption {
  const _VibeOption(this.label, this.icon, this.description);
  final String label;
  final IconData icon;
  final String description;
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({
    required this.icon,
    required this.label,
    this.trailing,
  });
  final IconData icon;
  final String label;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 18, color: theme.colorScheme.primary),
        const SizedBox(width: AppSpacing.sm),
        Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        if (trailing != null) ...[
          const Spacer(),
          trailing!,
        ],
      ],
    );
  }
}

class _RouteBanner extends StatelessWidget {
  const _RouteBanner({required this.trip});
  final Trip trip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Container(
      padding: AppInsets.card,
      decoration: BoxDecoration(
        color: cs.secondary.withAlpha(15),
        borderRadius: AppRadii.brLg,
        border: Border.all(color: cs.secondary.withAlpha(30)),
      ),
      child: Row(
        children: [
          Column(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: cs.secondary,
                  shape: BoxShape.circle,
                ),
              ),
              Container(
                width: 1.5,
                height: 24,
                color: cs.secondary.withAlpha(60),
              ),
              Icon(
                Icons.location_on_rounded,
                size: 16,
                color: cs.tertiary,
              ),
            ],
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  trip.startLocationName,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppSpacing.lg),
                Text(
                  trip.endLocationName,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Column(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs,
                ),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.12),
                  borderRadius: AppRadii.brSm,
                ),
                child: Text(
                  '${trip.durationDays ?? 1}d',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.brightness == Brightness.dark ? cs.primary : AppTheme.darkGreen,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (trip.stayPreference == 'with') ...[
                const SizedBox(height: AppSpacing.xs),
                Icon(
                  Icons.hotel_rounded,
                  size: 14,
                  color: cs.onSurfaceVariant,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _DateTimeCard extends StatelessWidget {
  const _DateTimeCard({
    required this.icon,
    required this.label,
    required this.sublabel,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String sublabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: AppInsets.card,
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: AppRadii.brLg,
          border: Border.all(color: cs.outline),
        ),
        child: Row(
          children: [
            Icon(icon, size: 20, color: cs.primary),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    sublabel,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontSize: 10,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    label,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.edit_rounded,
              size: 14,
              color: cs.onSurfaceVariant.withAlpha(120),
            ),
          ],
        ),
      ),
    );
  }
}

class _PaceCard extends StatelessWidget {
  const _PaceCard({
    required this.label,
    required this.description,
    required this.icon,
    required this.isActive,
    required this.onTap,
  });

  final String label;
  final String description;
  final IconData icon;
  final bool isActive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: AppDurations.fast,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.lg,
        ),
        decoration: BoxDecoration(
          color: isActive
              ? cs.primary.withValues(alpha: 0.12)
              : cs.surfaceContainerLow,
          borderRadius: AppRadii.brLg,
          border: Border.all(
            color: isActive ? cs.primary : cs.outline,
            width: isActive ? 2 : 1,
          ),
        ),
        child: Column(
          children: [
            Icon(
              icon,
              size: 24,
              color: isActive 
                  ? (theme.brightness == Brightness.dark ? cs.primary : AppTheme.darkGreen) 
                  : cs.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: isActive 
                    ? (theme.brightness == Brightness.dark ? cs.primary : AppTheme.darkGreen) 
                    : cs.onSurface,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              description,
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontSize: 10,
              ),
              textAlign: TextAlign.center,
              maxLines: 2,
            ),
          ],
        ),
      ),
    );
  }
}

class _DateShortcutChip extends StatelessWidget {
  const _DateShortcutChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.disabled = false,
  });

  final String label;
  final bool selected;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Opacity(
      opacity: disabled ? 0.35 : 1.0,
      child: GestureDetector(
        onTap: disabled ? null : onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: selected
                ? cs.primary.withAlpha(20)
                : cs.surfaceContainerHighest.withAlpha(40),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? cs.primary : cs.outlineVariant,
            ),
          ),
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
          ),
        ),
      ),
    );
  }
}

class _DailyTimesEditor extends StatelessWidget {
  const _DailyTimesEditor({
    required this.dailyTimes,
    required this.customizePerDay,
    required this.onPickUniformTime,
    required this.onPickDayTime,
    required this.onToggleCustomize,
  });

  final List<TimeOfDay> dailyTimes;
  final bool customizePerDay;
  final VoidCallback onPickUniformTime;
  final void Function(int dayIndex) onPickDayTime;
  final VoidCallback onToggleCustomize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final dayCount = dailyTimes.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedSize(
          duration: AppDurations.fast,
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: customizePerDay
              ? _PerDayList(
                  dailyTimes: dailyTimes,
                  onPickTime: onPickDayTime,
                )
              : _DateTimeCard(
                  icon: Icons.schedule_rounded,
                  label:
                      '${dailyTimes[0].format(context)}  ·  all $dayCount days',
                  sublabel: 'Daily start time',
                  onTap: onPickUniformTime,
                ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: onToggleCustomize,
            icon: Icon(
              customizePerDay
                  ? Icons.unfold_less_rounded
                  : Icons.tune_rounded,
              size: 16,
            ),
            label: Text(
              customizePerDay
                  ? 'Use same time every day'
                  : 'Customize per day',
            ),
            style: TextButton.styleFrom(
              foregroundColor: cs.primary,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: 4,
              ),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _PerDayList extends StatelessWidget {
  const _PerDayList({
    required this.dailyTimes,
    required this.onPickTime,
  });

  final List<TimeOfDay> dailyTimes;
  final void Function(int dayIndex) onPickTime;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Container(
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: AppRadii.brLg,
        border: Border.all(color: cs.outline),
      ),
      child: Column(
        children: [
          for (var i = 0; i < dailyTimes.length; i++) ...[
            if (i > 0)
              Divider(height: 1, thickness: 1, color: cs.outlineVariant),
            InkWell(
              onTap: () => onPickTime(i),
              borderRadius: BorderRadius.vertical(
                top: i == 0 ? const Radius.circular(16) : Radius.zero,
                bottom: i == dailyTimes.length - 1
                    ? const Radius.circular(16)
                    : Radius.zero,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.md,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: cs.primary.withAlpha(20),
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        '${i + 1}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: cs.primary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Text(
                      'Day ${i + 1}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      dailyTimes[i].format(context),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Icon(
                      Icons.edit_rounded,
                      size: 14,
                      color: cs.onSurfaceVariant.withAlpha(120),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
