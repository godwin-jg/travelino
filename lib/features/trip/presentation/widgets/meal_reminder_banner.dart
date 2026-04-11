import 'dart:async';

import 'package:flutter/material.dart';
import 'package:travelino/core/services/notification_service.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/ui/ui.dart';

/// Swiggy-style in-app meal banner. Renders as an overlay at the bottom of
/// the map while a meal window is active (e.g. 13:00-13:15 for lunch) and
/// auto-dismisses after 15 minutes or when the user taps close.
///
/// The OS-level notification via [NotificationService.scheduleMealReminders]
/// handles the case where the app is backgrounded. This widget is strictly
/// the foreground complement — same trigger, richer UI.
class MealReminderBanner extends StatefulWidget {
  const MealReminderBanner({
    super.key,
    this.onTap,
    this.windowMinutes = 15,
    this.bottomOffset = 0,
  });

  /// Called when the user taps the banner body (typically to open a
  /// nearby-food search or the next timeline meal event).
  final VoidCallback? onTap;

  /// How long after the meal hour the banner stays visible. After this the
  /// widget hides itself until the next meal slot opens.
  final int windowMinutes;

  /// Pixels to offset the banner from the bottom of its parent stack.
  /// Useful for stacking above other floating UI (route summary card, FABs).
  final double bottomOffset;

  @override
  State<MealReminderBanner> createState() => _MealReminderBannerState();
}

class _MealReminderBannerState extends State<MealReminderBanner> {
  MealSlot? _activeSlot;
  Timer? _ticker;
  bool _dismissedFor = false;
  String? _dismissedSlotId;

  @override
  void initState() {
    super.initState();
    _refresh();
    // Poll once a minute — meal banners only change state 4 times a day so
    // this is far below any perf concern. A 60s tick also gives us clean
    // behaviour across the minute boundary without any timing edge cases.
    _ticker = Timer.periodic(const Duration(minutes: 1), (_) => _refresh());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  /// Pick the meal slot whose window is currently open, if any.
  void _refresh() {
    final now = DateTime.now();
    MealSlot? match;
    for (final slot in kMealSlots) {
      final slotStart = DateTime(now.year, now.month, now.day, slot.hour, slot.minute);
      final slotEnd = slotStart.add(Duration(minutes: widget.windowMinutes));
      if (now.isAfter(slotStart) && now.isBefore(slotEnd)) {
        match = slot;
        break;
      }
    }

    // Reset the dismiss flag when we move to a different slot so the next
    // meal still shows even if the user dismissed the previous one.
    if (match?.id != _dismissedSlotId) {
      _dismissedFor = false;
      _dismissedSlotId = null;
    }

    if (match != _activeSlot && mounted) {
      setState(() => _activeSlot = match);
    }
  }

  @override
  Widget build(BuildContext context) {
    final slot = _activeSlot;
    if (slot == null || _dismissedFor) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Positioned(
      left: AppSpacing.md,
      right: AppSpacing.md,
      bottom: widget.bottomOffset + AppSpacing.md,
      child: SafeArea(
        top: false,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: AppRadii.brLg,
            onTap: widget.onTap,
            child: Ink(
              decoration: BoxDecoration(
                color: colorScheme.surface,
                borderRadius: AppRadii.brLg,
                boxShadow: AppShadows.raised(context),
                border: Border.all(
                  color: AppTheme.limeGreen.withValues(alpha: 0.35),
                  width: 1.5,
                ),
              ),
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.sm + 2,
                AppSpacing.sm,
                AppSpacing.sm + 2,
              ),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: AppTheme.limeGreen.withValues(alpha: 0.18),
                      borderRadius: AppRadii.brMd,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      slot.emoji,
                      style: const TextStyle(fontSize: 24),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${slot.label} time',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _tapHintFor(slot),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() {
                      _dismissedFor = true;
                      _dismissedSlotId = slot.id;
                    }),
                    tooltip: 'Dismiss',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _tapHintFor(MealSlot slot) {
    switch (slot.id) {
      case 'breakfast':
        return 'Tap to find breakfast spots nearby';
      case 'lunch':
        return 'Tap to find a good lunch stop';
      case 'snack':
        return 'Tap to grab chai or a quick bite';
      case 'dinner':
        return 'Tap to find dinner options nearby';
      default:
        return 'Tap to find food nearby';
    }
  }
}
