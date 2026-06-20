import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:travelino/core/services/notification_service.dart';

const _primingShownKey = 'notif_priming_shown';

/// Soft-asks for notification permission with an in-context explainer *before*
/// triggering the one-shot OS permission dialog — the industry-standard
/// "priming" pattern that protects the single system prompt from being spent
/// on users who'd reflexively decline.
///
/// Returns true if notifications end up enabled. Safe to call repeatedly: the
/// explainer is only shown the first time; afterwards it defers to the OS,
/// which manages its own granted/denied state.
Future<bool> ensureNotificationPermission(BuildContext context) async {
  final prefs = await SharedPreferences.getInstance();
  final alreadyPrimed = prefs.getBool(_primingShownKey) ?? false;

  // After the first time, skip our explainer and let the OS decide.
  if (alreadyPrimed) {
    return NotificationService.instance.requestPermissions();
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

  await prefs.setBool(_primingShownKey, true);
  if (agreed != true) return false;

  return NotificationService.instance.requestPermissions();
}
