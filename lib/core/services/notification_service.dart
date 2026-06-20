import 'dart:async';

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

  /// Re-engagement "plan your next trip" nudges (2000-2099 range).
  static const reengageBase = 2000;
}

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  /// Emits a notification's [payload] whenever the user taps one while the app
  /// is running. The app listens and deep-links to the relevant screen.
  final StreamController<String> _tapController =
      StreamController<String>.broadcast();
  Stream<String> get onNotificationTap => _tapController.stream;

  /// Payload of the notification that cold-started the app (tapped while the
  /// app was terminated), or null. Consumed once at startup so it can't
  /// re-fire on later rebuilds.
  bool _launchConsumed = false;
  Future<String?> consumeLaunchPayload() async {
    if (_launchConsumed) return null;
    _launchConsumed = true;
    await initialize();
    final details = await _plugin.getNotificationAppLaunchDetails();
    if (details?.didNotificationLaunchApp ?? false) {
      return details!.notificationResponse?.payload;
    }
    return null;
  }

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

    await _plugin.initialize(
      settings: initSettings,
      onDidReceiveNotificationResponse: (response) {
        final payload = response.payload;
        if (payload != null && payload.isNotEmpty) {
          _tapController.add(payload);
        }
      },
    );
    _initialized = true;
  }

  /// Maps a notification [payload] to an in-app route. Payloads follow
  /// `type:arg[:arg…]`. Unknown types fall back to home.
  static String routeForPayload(String payload) {
    final parts = payload.split(':');
    final type = parts.isNotEmpty ? parts.first : '';
    switch (type) {
      // meal:slot:tripId
      case 'meal':
        final tripId = parts.length >= 3 ? parts[2] : null;
        return tripId != null ? '/trip/$tripId' : '/home';
      // trip-tomorrow:tripId  /  trip-start:tripId
      case 'trip-tomorrow':
      case 'trip-start':
        final tripId = parts.length >= 2 ? parts[1] : null;
        return tripId != null ? '/trip/$tripId' : '/home';
      // time-to-leave:tripId → straight to the live map
      case 'time-to-leave':
        final tripId = parts.length >= 2 ? parts[1] : null;
        return tripId != null ? '/trip/$tripId/map' : '/home';
      default:
        return '/home';
    }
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

  /// Re-engagement nudges that invite the user back to plan a trip. These are
  /// rescheduled on every app open/resume so they push further into the future
  /// each time — meaning they only ever fire after several days of inactivity,
  /// the classic "we miss you" pattern. Inexact scheduling keeps them battery-
  /// friendly and avoids needing the exact-alarm permission.
  Future<void> scheduleReengagementNudges() async {
    await initialize();

    const nudges = [
      (
        offsetDays: 4,
        title: '✈️ Where to next?',
        body: 'Your next adventure is one tap away — plan a trip with Travelino.',
      ),
      (
        offsetDays: 12,
        title: '🧭 Still dreaming of a getaway?',
        body: 'Let\'s turn it into a plan. Tap to start exploring.',
      ),
    ];

    // Cancel the prior set first so re-scheduling moves them out, never stacks.
    for (var i = 0; i < nudges.length; i++) {
      await _plugin.cancel(id: NotificationIds.reengageBase + i);
    }

    final now = tz.TZDateTime.now(tz.local);
    for (var i = 0; i < nudges.length; i++) {
      final n = nudges[i];
      final day = now.add(Duration(days: n.offsetDays));
      // Land at a friendly 6pm local rather than whenever the app was opened.
      final when =
          tz.TZDateTime(tz.local, day.year, day.month, day.day, 18, 0);
      if (!when.isAfter(now)) continue;
      try {
        await _plugin.zonedSchedule(
          id: NotificationIds.reengageBase + i,
          title: n.title,
          body: n.body,
          scheduledDate: when,
          notificationDetails: _reengageDetails(),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          payload: 'home',
        );
      } catch (e) {
        debugPrint('[NotificationService] Failed to schedule re-engage $i: $e');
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

  NotificationDetails _reengageDetails() {
    return const NotificationDetails(
      android: AndroidNotificationDetails(
        'reengagement',
        'Trip inspiration',
        channelDescription:
            'Occasional nudges to plan your next trip when you\'ve been away.',
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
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
