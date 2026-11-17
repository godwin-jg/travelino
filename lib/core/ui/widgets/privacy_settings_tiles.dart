import 'package:flutter/material.dart';

import 'package:travelino/core/services/analytics.dart';
import 'package:travelino/core/ui/notification_priming.dart';

/// Settings switch for usage analytics + session replay (PostHog). The choice
/// is stored on the device and takes effect immediately. Where consent is
/// required (GDPR regions) it is off until the user turns it on here or in
/// the first-launch prompt ([showAnalyticsConsentDialog]).
class AnalyticsOptOutTile extends StatefulWidget {
  const AnalyticsOptOutTile({super.key});

  @override
  State<AnalyticsOptOutTile> createState() => _AnalyticsOptOutTileState();
}

class _AnalyticsOptOutTileState extends State<AnalyticsOptOutTile> {
  bool? _enabled;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    Analytics.isCollectionAllowed().then((allowed) {
      if (mounted) setState(() => _enabled = allowed);
    });
  }

  Future<void> _set(bool enabled) async {
    setState(() => _busy = true);
    try {
      await Analytics.setConsent(enabled);
      if (!mounted) return;
      setState(() => _enabled = enabled);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Couldn\'t save your analytics choice. Try again.')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SwitchListTile.adaptive(
      secondary: Icon(Icons.insights_outlined,
          size: 20, color: colorScheme.onSurfaceVariant),
      title: const Text('Share usage analytics'),
      subtitle: const Text(
          'Usage stats and some screen recordings, with all text and images hidden, help us improve Travelino.'),
      value: _enabled ?? false,
      onChanged: _enabled == null || _busy ? null : _set,
    );
  }
}

/// The one-time analytics choice where consent is required (GDPR regions).
/// Both answers carry the same weight; the user must pick one. Returns true
/// to allow, false to decline (null only if the dialog was torn down).
Future<bool?> showAnalyticsConsentDialog(BuildContext context) {
  return showDialog<bool>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: false,
    builder: (dialogContext) => PopScope(
      canPop: false,
      child: AlertDialog(
        icon: const Icon(Icons.insights_outlined),
        title: const Text('Help improve Travelino?'),
        content: const Text(
          'With your permission, Travelino collects usage statistics and '
          'some screen recordings, with all text and images hidden, to find '
          'bugs and improve the app. Nothing is collected unless you allow '
          'it. You can change this anytime in Profile → Privacy.',
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text("Don't allow"),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Allow'),
          ),
        ],
      ),
    ),
  );
}

/// Settings switch for meal-stop reminders and "plan your next trip" nudges.
/// Turning it on asks the OS for permission if needed and explains when the
/// OS still blocks notifications.
class NotificationRemindersTile extends StatefulWidget {
  const NotificationRemindersTile({super.key});

  @override
  State<NotificationRemindersTile> createState() =>
      _NotificationRemindersTileState();
}

class _NotificationRemindersTileState extends State<NotificationRemindersTile> {
  bool? _enabled;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    notificationRemindersEnabled().then((enabled) {
      if (mounted) setState(() => _enabled = enabled);
    });
  }

  Future<void> _set(bool enabled) async {
    setState(() => _busy = true);
    try {
      final osAllows = await setNotificationRemindersEnabled(enabled);
      if (!mounted) return;
      setState(() => _enabled = enabled);
      if (enabled && !osAllows) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'Notifications are turned off for Travelino. Allow them in your phone\'s settings to get reminders.'),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Couldn\'t update reminders. Try again.')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SwitchListTile.adaptive(
      secondary: Icon(Icons.notifications_outlined,
          size: 20, color: colorScheme.onSurfaceVariant),
      title: const Text('Trip reminders'),
      subtitle: const Text('Meal-stop reminders and the occasional trip idea.'),
      value: _enabled ?? false,
      onChanged: _enabled == null || _busy ? null : _set,
    );
  }
}
