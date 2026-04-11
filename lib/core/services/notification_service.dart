import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Meal slots we schedule on active trip days. Times tuned for Indian road
/// trip rhythms: early breakfast before the traffic builds, lunch at the
/// 1pm dhaba rush, snack in the afternoon dip, dinner when the day winds
/// down. Each slot gets a stable ID offset so we can cancel selectively.
class MealSlot {
  const MealSlot({
    required this.id,
    required this.label,
    required this.hour,
    required this.minute,
    required this.emoji,
  });
  final String id;
  final String label;
  final int hour;
  final int minute;
  final String emoji;
}

const kMealSlots = <MealSlot>[
  MealSlot(id: 'breakfast', label: 'Breakfast', hour: 8, minute: 30, emoji: '🍳'),
  MealSlot(id: 'lunch', label: 'Lunch', hour: 13, minute: 0, emoji: '🍛'),
  MealSlot(id: 'snack', label: 'Snack', hour: 17, minute: 30, emoji: '🍵'),
  MealSlot(id: 'dinner', label: 'Dinner', hour: 19, minute: 30, emoji: '🍽️'),
];

/// Channels and notification IDs — we reserve the 1000-1999 range for meal
/// reminders so the offsets can't collide with other notification types
/// we add later (replan alerts, arrival pings, etc.).
class NotificationIds {
  static const mealsBase = 1000;
  /// Deterministic ID per (day offset, slot index) so rescheduling
  /// upserts the same alarms instead of duplicating them.
  static int mealId({required int dayOffset, required int slotIndex}) =>
      mealsBase + dayOffset * 10 + slotIndex;
}

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  /// One-shot initialization — safe to call multiple times. Must complete
  /// before any scheduling call. Called from main() so everything else can
  /// assume the plugin is ready.
  Future<void> initialize() async {
    if (_initialized) return;

    tzdata.initializeTimeZones();
    // Use the device's local zone so 13:00 means 1pm wherever the user is.
    // A more robust setup would sync with flutter_timezone, but the default
    // local offset works fine for meal reminders which are hour-of-day
    // scheduled regardless of timezone name.
    try {
      final localName = DateTime.now().timeZoneName;
      // Many Android devices report short names like "IST" — fall back to
      // the system default on lookup failure.
      tz.setLocalLocation(tz.getLocation(_mapTimeZoneName(localName)));
    } catch (_) {
      tz.setLocalLocation(tz.getLocation('Asia/Kolkata'));
    }

    const androidInit = AndroidInitializationSettings('@mipmap/launcher_icon');
    const darwinInit = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    const initSettings = InitializationSettings(
      android: androidInit,
      iOS: darwinInit,
    );

    await _plugin.initialize(settings: initSettings);
    _initialized = true;
  }

  /// Asks the OS for permission to post notifications. Must be called at a
  /// UI-appropriate moment (e.g. when the user first starts a trip) — NOT
  /// during app startup, because Android 13 shows a runtime dialog.
  Future<bool> requestPermissions() async {
    await initialize();

    final androidImpl = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    final iosImpl = _plugin.resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin>();

    var granted = true;
    if (androidImpl != null) {
      final notifGranted =
          await androidImpl.requestNotificationsPermission() ?? false;
      granted = granted && notifGranted;
      // Exact alarms: required for zonedSchedule with AndroidScheduleMode
      // .exactAllowWhileIdle. The USE_EXACT_ALARM manifest permission
      // covers most users automatically; this call handles the edge case
      // where the user has to grant it manually in system settings.
      await androidImpl.requestExactAlarmsPermission();
    }
    if (iosImpl != null) {
      final iosGranted = await iosImpl.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
          ) ??
          false;
      granted = granted && iosGranted;
    }
    return granted;
  }

  /// Schedules the four daily meal reminders for every day of the trip.
  /// Past meal slots (e.g. scheduling at 3pm on the trip-start day means
  /// breakfast + lunch have already passed) are skipped silently.
  Future<void> scheduleMealReminders({
    required String tripId,
    required DateTime startDate,
    required int durationDays,
  }) async {
    await initialize();
    await cancelMealReminders();

    final now = tz.TZDateTime.now(tz.local);
    for (var day = 0; day < durationDays; day++) {
      final baseDate = startDate.add(Duration(days: day));
      for (var i = 0; i < kMealSlots.length; i++) {
        final slot = kMealSlots[i];
        final when = tz.TZDateTime(
          tz.local,
          baseDate.year,
          baseDate.month,
          baseDate.day,
          slot.hour,
          slot.minute,
        );
        if (!when.isAfter(now)) continue;

        try {
          await _plugin.zonedSchedule(
            id: NotificationIds.mealId(dayOffset: day, slotIndex: i),
            title: '${slot.emoji} ${slot.label} time',
            body: _bodyFor(slot),
            scheduledDate: when,
            notificationDetails: _androidDetails(),
            androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
            payload: 'meal:${slot.id}:$tripId',
          );
        } catch (e) {
          debugPrint('[NotificationService] Failed to schedule ${slot.id} for day $day: $e');
        }
      }
    }
  }

  /// Cancel all meal reminders — call when the trip ends or is replanned
  /// with a new date, so the old schedule doesn't fire stale alerts.
  Future<void> cancelMealReminders() async {
    for (var day = 0; day < 30; day++) {
      for (var i = 0; i < kMealSlots.length; i++) {
        await _plugin.cancel(
          id: NotificationIds.mealId(dayOffset: day, slotIndex: i),
        );
      }
    }
  }

  /// Show an ad-hoc notification immediately. Used to back the in-app
  /// banner system — when a meal window opens while the app is foregrounded,
  /// we rely on the in-app banner; when backgrounded, the scheduled alarm
  /// already fires. This is the escape hatch for manual triggers like
  /// "test notification" buttons in debug builds.
  Future<void> showNow({
    required int id,
    required String title,
    required String body,
    String? payload,
  }) async {
    await initialize();
    await _plugin.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: _androidDetails(),
      payload: payload,
    );
  }

  NotificationDetails _androidDetails() {
    return const NotificationDetails(
      android: AndroidNotificationDetails(
        'meals',
        'Meal reminders',
        channelDescription: 'Breakfast, lunch, snack and dinner reminders during an active trip.',
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.reminder,
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      ),
    );
  }

  String _bodyFor(MealSlot slot) {
    switch (slot.id) {
      case 'breakfast':
        return 'Good morning — grab something before you hit the road.';
      case 'lunch':
        return 'Pull over for a thali or a quick dhaba stop.';
      case 'snack':
        return 'Tea time. Stretch your legs and refuel.';
      case 'dinner':
        return 'Wind down with a proper dinner before the next leg.';
      default:
        return 'Time to eat.';
    }
  }

  /// Map short time-zone names (e.g. "IST") to full IANA zone names that
  /// the `timezone` package can look up. Keep this tiny — we only need the
  /// zones our users actually fly through.
  String _mapTimeZoneName(String name) {
    const map = <String, String>{
      'IST': 'Asia/Kolkata',
      'UTC': 'UTC',
      'GMT': 'UTC',
      'PST': 'America/Los_Angeles',
      'PDT': 'America/Los_Angeles',
      'EST': 'America/New_York',
      'EDT': 'America/New_York',
      'CET': 'Europe/Berlin',
      'CEST': 'Europe/Berlin',
      'JST': 'Asia/Tokyo',
      'AEST': 'Australia/Sydney',
      'AEDT': 'Australia/Sydney',
    };
    return map[name] ?? name;
  }
}
