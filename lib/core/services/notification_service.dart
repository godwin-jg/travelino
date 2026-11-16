import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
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

  /// Meal reminders are scheduled at most this many days ahead (a rolling
  /// window, refreshed whenever the trip map opens), which keeps every meal
  /// ID inside the 1000-1999 range.
  static const maxMealDays = 30;

  /// Deterministic ID per (day offset, slot index) so rescheduling
  /// upserts the same alarms instead of duplicating them.
  static int mealId({required int dayOffset, required int slotIndex}) =>
      mealsBase + dayOffset * 10 + slotIndex;

  static bool isMealId(int id) => id >= mealsBase && id < reengageBase;

  /// Re-engagement "plan your next trip" nudges (2000-2099 range).
  static const reengageBase = 2000;
  static const reengageCount = 2;
}

const _optOutKey = 'notif_opt_out_at';

/// Tie-breakers when several IANA zones match the device clock, in order of
/// preference (home market first).
const _preferredZones = <String>[
  'Asia/Kolkata', 'UTC', 'Asia/Kathmandu', 'Asia/Colombo', 'Asia/Dhaka',
  'Asia/Karachi', 'Asia/Dubai', 'Asia/Bangkok', 'Asia/Singapore',
  'Asia/Kuala_Lumpur', 'Asia/Jakarta', 'Asia/Shanghai', 'Asia/Hong_Kong',
  'Asia/Tokyo', 'Asia/Seoul', 'Asia/Riyadh', 'Asia/Jerusalem',
  'Europe/London', 'Europe/Dublin', 'Europe/Lisbon', 'Europe/Paris',
  'Europe/Berlin', 'Europe/Athens', 'Europe/Istanbul', 'Europe/Moscow',
  'Africa/Johannesburg', 'Africa/Nairobi', 'Africa/Cairo',
  'America/New_York', 'America/Chicago', 'America/Denver', 'America/Phoenix',
  'America/Los_Angeles', 'America/Anchorage', 'Pacific/Honolulu',
  'America/Toronto', 'America/Mexico_City', 'America/Sao_Paulo',
  'Australia/Sydney', 'Australia/Brisbane', 'Australia/Adelaide',
  'Australia/Perth', 'Pacific/Auckland',
];

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  DateTime? _lastReconcile;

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
    _syncLocalTimezone();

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
  /// `type:arg[:arg…]` (see [_tripIdOf]). Unknown types fall back to home.
  static String routeForPayload(String payload) {
    final tripId = _tripIdOf(payload);
    if (tripId == null || tripId.isEmpty) return '/home';
    // time-to-leave:tripId → straight to the live map
    if (payload.startsWith('time-to-leave:')) return '/trip/$tripId/map';
    return '/trip/$tripId';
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
      // Reminders use inexact alarms, so no exact-alarm permission is needed
      // (or declared). Only the Android 13+ notification prompt.
      final notifGranted =
          await androidImpl.requestNotificationsPermission() ?? false;
      granted = granted && notifGranted;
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

  /// Records whether the user declined reminders ("Not now" in the priming
  /// dialog, or a settings toggle). Opting out cancels everything already
  /// scheduled; opting back in lets the next schedule call through.
  Future<void> setOptedOut(bool optedOut) async {
    final prefs = await SharedPreferences.getInstance();
    if (optedOut) {
      await prefs.setInt(_optOutKey, DateTime.now().millisecondsSinceEpoch);
      await initialize();
      await cancelMealReminders();
      await _cancelReengagementNudges();
    } else {
      await prefs.remove(_optOutKey);
    }
  }

  Future<bool> isOptedOut() async => (await optedOutSince()) != null;

  /// When the user last declined reminders, or null if they haven't.
  Future<DateTime?> optedOutSince() async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(_optOutKey);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// False when the user opted out, or when Android reports notifications
  /// disabled for the app (permission denied on 13+, or switched off in
  /// system settings on any version).
  Future<bool> _canNotify() async {
    if (await isOptedOut()) return false;
    final androidImpl = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (androidImpl != null) {
      return await androidImpl.areNotificationsEnabled() ?? true;
    }
    return true;
  }

  /// Schedules the four daily meal reminders for the remaining days of the
  /// trip, up to [NotificationIds.maxMealDays] ahead.
  /// Past meal slots (e.g. scheduling at 3pm on the trip-start day means
  /// breakfast + lunch have already passed) are skipped silently. Does
  /// nothing when the user opted out or notifications are disabled.
  Future<void> scheduleMealReminders({
    required String tripId,
    required DateTime startDate,
    required int durationDays,
  }) async {
    await initialize();
    await cancelMealReminders();
    if (!await _canNotify()) return;
    _syncLocalTimezone();

    // A rolling window: from today (or the trip start, if that's later) to
    // the trip end, at most maxMealDays long. A trip longer than the window
    // gets its remaining days the next time this runs (the trip map calls it
    // on open). IDs count from the window start; everything was cancelled
    // above, so they can't clash with an earlier window.
    final localStart = startDate.toLocal();
    final today = DateTime.now();
    final tripStartDay =
        DateTime(localStart.year, localStart.month, localStart.day);
    final todayDay = DateTime(today.year, today.month, today.day);
    final windowStart =
        todayDay.isAfter(tripStartDay) ? todayDay : tripStartDay;
    // Calendar-day arithmetic (not +24h) so DST changes can't skip a day.
    final tripEndDay = DateTime(tripStartDay.year, tripStartDay.month,
        tripStartDay.day + (durationDays < 1 ? 1 : durationDays));
    final now = tz.TZDateTime.now(tz.local);
    for (var day = 0; day < NotificationIds.maxMealDays; day++) {
      final baseDate =
          DateTime(windowStart.year, windowStart.month, windowStart.day + day);
      if (!baseDate.isBefore(tripEndDay)) break;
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
            // Inexact: a meal nudge a few minutes late is fine, and exact
            // alarms need a Play-restricted permission.
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            payload: 'meal:${slot.id}:$tripId',
          );
        } catch (e) {
          debugPrint('[NotificationService] Failed to schedule ${slot.id} for day $day: $e');
        }
      }
    }
  }

  /// Cancel all meal reminders, whichever trip they belong to.
  Future<void> cancelMealReminders() async {
    await initialize();
    final pending = await _pendingOrNull();
    if (pending == null) {
      // Couldn't list them: cancel the whole reserved ID range instead.
      for (var day = 0; day < NotificationIds.maxMealDays; day++) {
        for (var i = 0; i < kMealSlots.length; i++) {
          await _plugin.cancel(
            id: NotificationIds.mealId(dayOffset: day, slotIndex: i),
          );
        }
      }
      return;
    }
    for (final p in pending) {
      if (NotificationIds.isMealId(p.id)) await _plugin.cancel(id: p.id);
    }
  }

  /// Cancel every reminder scheduled for [tripId]. Call when that trip is
  /// completed, deleted, or replanned with new dates, so stale alerts don't
  /// keep firing (and deep-linking to a trip that no longer exists).
  Future<void> cancelTripReminders(String tripId) async {
    await initialize();
    final pending = await _pendingOrNull();
    if (pending == null) {
      await cancelMealReminders();
      return;
    }
    for (final p in pending) {
      if (_tripIdOf(p.payload) == tripId) await _plugin.cancel(id: p.id);
    }
  }

  /// Drops reminders whose trip was completed or deleted (or that this user
  /// can no longer see) while the app wasn't the one doing it, e.g. on
  /// another device or by a collaborator. Safe to call often: it runs at
  /// most every few minutes, only hits the network when trip reminders are
  /// pending, and never cancels on a network error.
  Future<void> reconcileTripReminders() async {
    final last = _lastReconcile;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 10)) {
      return;
    }
    try {
      await initialize();
      final auth = Supabase.instance.client.auth;
      if (auth.currentSession == null) return;
      _lastReconcile = DateTime.now();
      final pending = await _pendingOrNull();
      if (pending == null) return;
      final tripIds = {
        for (final p in pending) ?_tripIdOf(p.payload),
      };
      if (tripIds.isEmpty) return;

      final rows = await Supabase.instance.client
          .from('trips')
          .select('id, status, completed_at')
          .inFilter('id', tripIds.toList());
      final live = <String>{
        for (final row in rows)
          if (row['status'] != 'completed' && row['completed_at'] == null)
            row['id'].toString(),
      };
      for (final id in tripIds.difference(live)) {
        await cancelTripReminders(id);
      }
    } catch (e) {
      debugPrint('[NotificationService] reconcile failed: $e');
    }
  }

  /// Cancel everything this service scheduled. Called on sign-out so the
  /// next person to use the device doesn't get the previous user's alerts.
  Future<void> cancelAll() async {
    try {
      await initialize();
      await cancelMealReminders();
      await _cancelReengagementNudges();
    } catch (e) {
      debugPrint('[NotificationService] cancelAll failed: $e');
    }
  }

  Future<List<PendingNotificationRequest>?> _pendingOrNull() async {
    try {
      return await _plugin.pendingNotificationRequests();
    } catch (e) {
      debugPrint('[NotificationService] pendingNotificationRequests failed: $e');
      return null;
    }
  }

  /// Trip id carried by a trip-specific payload: `meal:slot:tripId`,
  /// `trip-tomorrow:tripId`, `trip-start:tripId` or `time-to-leave:tripId`.
  static String? _tripIdOf(String? payload) {
    if (payload == null) return null;
    final parts = payload.split(':');
    switch (parts.first) {
      case 'meal':
        return parts.length >= 3 ? parts[2] : null;
      case 'trip-tomorrow':
      case 'trip-start':
      case 'time-to-leave':
        return parts.length >= 2 ? parts[1] : null;
      default:
        return null;
    }
  }

  Future<void> _cancelReengagementNudges() async {
    for (var i = 0; i < NotificationIds.reengageCount; i++) {
      await _plugin.cancel(id: NotificationIds.reengageBase + i);
    }
  }

  /// Re-engagement nudges that invite the user back to plan a trip. These are
  /// rescheduled on every app open/resume so they push further into the future
  /// each time — meaning they only ever fire after several days of inactivity,
  /// the classic "we miss you" pattern. Inexact scheduling keeps them battery-
  /// friendly and avoids needing the exact-alarm permission.
  Future<void> scheduleReengagementNudges() async {
    await initialize();
    // Cancel the prior set first so re-scheduling moves them out, never stacks.
    await _cancelReengagementNudges();
    if (!await _canNotify()) return;
    _syncLocalTimezone();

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
    assert(nudges.length == NotificationIds.reengageCount);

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

  /// Fingerprint of the device zone [tz.local] was last resolved for.
  String? _tzFingerprint;

  /// Points [tz.local] at an IANA zone that matches the device clock. Dart
  /// only exposes an abbreviation ("IST", "BST", "+04", "GMT+05:30"), which is
  /// ambiguous or not an IANA name, so match zones by UTC offset now and twice
  /// a month across the year (which captures DST rules and transition dates),
  /// then prefer a zone whose abbreviation matches. Cheap when nothing
  /// changed, and re-run before each schedule because travellers cross zones.
  void _syncLocalTimezone() {
    final now = DateTime.now();
    final probes = [
      now,
      for (var month = 1; month <= 12; month++) ...[
        DateTime(now.year, month, 1, 12),
        DateTime(now.year, month, 15, 12),
      ],
    ];
    final offsets = [for (final p in probes) p.timeZoneOffset];
    final abbreviation = now.timeZoneName;
    final fingerprint =
        '$abbreviation|${offsets.map((o) => o.inMinutes).join(',')}';
    if (fingerprint == _tzFingerprint) return;

    // Ranking among zones with matching offsets: same abbreviation first, then
    // a well-known zone (stable rules that the native scheduler's tzdata
    // agrees on), then any regional zone over Etc/ and Antarctic ones.
    int rank(tz.Location loc) {
      final preferred = _preferredZones.indexOf(loc.name);
      return (loc.currentTimeZone.abbreviation == abbreviation ? 4000 : 0) +
          (preferred >= 0 ? 2000 - preferred : 0) +
          (loc.name.contains('/') &&
                  !loc.name.startsWith('Etc/') &&
                  !loc.name.startsWith('Antarctica/')
              ? 1
              : 0);
    }

    tz.Location? pick(int probeCount) {
      tz.Location? best;
      var bestRank = -1;
      for (final loc in tz.timeZoneDatabase.locations.values) {
        var matches = true;
        for (var i = 0; i < probeCount; i++) {
          if (loc.timeZone(probes[i].millisecondsSinceEpoch).offset !=
              offsets[i]) {
            matches = false;
            break;
          }
        }
        if (!matches) continue;
        final r = rank(loc);
        if (r > bestRank ||
            (r == bestRank && loc.name.compareTo(best!.name) < 0)) {
          best = loc;
          bestRank = r;
        }
      }
      return best;
    }

    // All probes first; if the device's DST rules match no zone, settle for
    // one with the right offset today.
    final location = pick(probes.length) ?? pick(1) ?? tz.UTC;
    tz.setLocalLocation(location);
    _tzFingerprint = fingerprint;
    debugPrint('[NotificationService] local zone: ${location.name} '
        '($abbreviation, ${offsets.first})');
  }
}
