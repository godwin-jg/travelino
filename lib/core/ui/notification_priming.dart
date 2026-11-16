import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:travelino/core/services/notification_service.dart';

const _primingShownKey = 'notif_priming_shown';

/// Set when the user switched reminders off in settings (as opposed to "Not
/// now" in the explainer). The explainer is then never offered again; only
/// the settings toggle turns reminders back on.
const _offInSettingsKey = 'notif_off_in_settings';

/// How long "Not now" is respected before the explainer may be shown again.
const _reaskAfter = Duration(days: 30);

/// Soft-asks for notification permission with an in-context explainer *before*
/// triggering the one-shot OS permission dialog — the industry-standard
/// "priming" pattern that protects the single system prompt from being spent
/// on users who'd reflexively decline.
///
/// Returns true if notifications end up enabled. Safe to call repeatedly: the
/// explainer is only shown the first time; afterwards it defers to the OS,
/// which manages its own granted/denied state. An explicit "Not now" is
/// remembered as an opt-out (no reminders are scheduled, even where the OS
/// needs no runtime permission) and the explainer is offered again after
/// [_reaskAfter]. Dismissing the dialog (tap outside, back) decides nothing:
/// the explainer is simply offered again next time.
Future<bool> ensureNotificationPermission(BuildContext context) async {
  final service = NotificationService.instance;
  final prefs = await SharedPreferences.getInstance();
  final alreadyPrimed = prefs.getBool(_primingShownKey) ?? false;

  final declinedAt = await service.optedOutSince();
  if (declinedAt != null) {
    if (prefs.getBool(_offInSettingsKey) ?? false) return false;
    if (DateTime.now().difference(declinedAt) < _reaskAfter) return false;
    // Long enough ago: fall through and offer the explainer again.
  } else if (alreadyPrimed) {
    // After the first time, skip our explainer and let the OS decide.
    return service.requestPermissions();
  }

  if (!context.mounted) return false;
  final agreed = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      return AlertDialog(
        icon: Icon(Icons.notifications_active_rounded,
            color: theme.colorScheme.primary, size: 32),
        title: const Text('Stay in the loop?'),
        content: const Text(
          'We\'ll send a few helpful nudges:\n\n'
          '• Meal-stop reminders while you\'re on the road\n'
          '• A gentle ping when it\'s a good time to plan your next trip\n\n'
          'No spam — you can turn these off anytime.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Enable'),
          ),
        ],
      );
    },
  );

  // Dismissed without choosing: undecided. Record nothing, ask again later.
  if (agreed == null) return false;

  await prefs.setBool(_primingShownKey, true);
  if (!agreed) {
    await service.setOptedOut(true);
    return false;
  }

  await service.setOptedOut(false);
  return service.requestPermissions();
}

/// Whether reminders are switched on in the app (the OS may still block
/// them). For the initial value of a settings toggle.
Future<bool> notificationRemindersEnabled() async =>
    !(await NotificationService.instance.isOptedOut());

/// For a settings toggle. Off cancels everything scheduled and stops the
/// explainer from being offered again. On clears the opt-out, asks the OS for
/// permission if needed and reschedules the re-engagement nudges (meal
/// reminders are rescheduled the next time the trip map opens).
///
/// Returns whether the OS allows notifications after turning them on (false:
/// the user must enable them in system settings), or true after turning off.
Future<bool> setNotificationRemindersEnabled(bool enabled) async {
  final service = NotificationService.instance;
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool(_primingShownKey, true);
  if (!enabled) {
    await prefs.setBool(_offInSettingsKey, true);
    await service.setOptedOut(true);
    return true;
  }
  await prefs.remove(_offInSettingsKey);
  await service.setOptedOut(false);
  final granted = await service.requestPermissions();
  if (granted) await service.scheduleReengagementNudges();
  return granted;
}
