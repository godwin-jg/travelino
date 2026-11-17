import 'package:flutter/foundation.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What Google's UMP SDK said about consent on this device (see
/// lib/features/billing/data/ads_service.dart). Analytics uses it to tell
/// regions that require consent (GDPR: EEA, UK, Switzerland) from the rest.
enum UmpConsentSignal {
  /// Consent is required and not given yet: a GDPR region.
  required,

  /// The user answered UMP's consent form.
  obtained,

  /// No consent needed here (US state rules are opt-out, not consent).
  notRequired,

  /// UMP couldn't tell (offline on the very first launch, not configured).
  unknown,
}

/// Whether analytics needs the user's opt-in on this device.
enum AnalyticsConsentRegion { required, notRequired, unknown }

/// Thin wrapper over PostHog for product-funnel events. Centralizes event
/// names and property shapes so call sites stay tidy and the schema is
/// consistent. All methods are fire-and-forget and never throw — analytics
/// must never break a user flow.
///
/// Consent: where UMP reports that consent is required (GDPR regions),
/// analytics and session replay stay off until the user opts in (a
/// one-time choice, changeable in Profile → Privacy). Elsewhere they are on
/// by default (sampled, masked) with an opt-out. Until UMP has answered
/// once, nothing is collected. PostHog isn't even set up while collection
/// isn't allowed, so nothing leaves the device before consent.
class Analytics {
  Analytics._();

  /// Legacy flag (true = the user turned analytics off); still honoured.
  static const _optOutKey = 'analytics_opt_out';

  /// The user's explicit choice: 'granted' or 'denied'.
  static const _choiceKey = 'analytics_consent';

  /// 'required' or 'not_required', from UMP. 'required' is sticky.
  static const _regionKey = 'analytics_consent_region';

  static PostHogConfig Function()? _config;
  static String? Function()? _currentUserId;
  static bool _started = false;
  static bool _enabled = false;

  /// Replaces PostHog in tests (setup / enable / disable / identify).
  @visibleForTesting
  static AnalyticsBackend? debugBackend;

  static AnalyticsBackend get _backend => debugBackend ?? const _PostHogBackend();

  @visibleForTesting
  static void debugReset() {
    _config = null;
    _currentUserId = null;
    _started = false;
    _enabled = false;
  }

  /// Remembers how to set PostHog up and starts it now if collection is
  /// allowed (otherwise as soon as it is). Called once from main().
  static Future<void> start({
    required PostHogConfig Function() config,
    required String? Function() currentUserId,
  }) async {
    _config = config;
    _currentUserId = currentUserId;
    await _apply();
  }

  /// Whether events and session replay may be collected right now.
  static Future<bool> isCollectionAllowed() async {
    final prefs = await _prefs();
    if (prefs == null) return false;
    return collects(choice: _choice(prefs), region: _region(prefs));
  }

  /// The rule: an explicit choice wins; without one, collect only where no
  /// consent is needed.
  @visibleForTesting
  static bool collects({
    required bool? choice,
    required AnalyticsConsentRegion region,
  }) =>
      choice ?? region == AnalyticsConsentRegion.notRequired;

  /// Whether to ask the user (once): consent is required here and they
  /// haven't chosen yet.
  static Future<bool> needsConsentPrompt() async {
    final prefs = await _prefs();
    if (prefs == null) return false;
    return _choice(prefs) == null &&
        _region(prefs) == AnalyticsConsentRegion.required;
  }

  static Future<AnalyticsConsentRegion> consentRegion() async {
    final prefs = await _prefs();
    return prefs == null ? AnalyticsConsentRegion.unknown : _region(prefs);
  }

  /// Records what UMP reported this launch and starts or stops collection
  /// to match. Once a device has been in a consent region it stays one (a
  /// trip abroad doesn't switch analytics on without the user's opt-in).
  static Future<void> recordUmpSignal(UmpConsentSignal signal) async {
    final prefs = await _prefs();
    if (prefs == null) return;
    final current = _region(prefs);
    final next = regionAfter(current, signal);
    if (next != current) {
      try {
        await prefs.setString(
          _regionKey,
          next == AnalyticsConsentRegion.required ? 'required' : 'not_required',
        );
      } catch (e) {
        debugPrint('[Analytics] saving consent region failed: $e');
      }
    }
    await _apply();
  }

  /// How the stored region changes with a UMP [signal].
  @visibleForTesting
  static AnalyticsConsentRegion regionAfter(
    AnalyticsConsentRegion current,
    UmpConsentSignal signal,
  ) {
    if (current == AnalyticsConsentRegion.required) return current;
    switch (signal) {
      case UmpConsentSignal.required:
        return AnalyticsConsentRegion.required;
      case UmpConsentSignal.obtained:
        // Consent was asked for, so it's a consent region, unless this
        // device was already known not to be one (a US user who opened the
        // privacy options form).
        return current == AnalyticsConsentRegion.notRequired
            ? current
            : AnalyticsConsentRegion.required;
      case UmpConsentSignal.notRequired:
        return AnalyticsConsentRegion.notRequired;
      case UmpConsentSignal.unknown:
        return current;
    }
  }

  /// The user's own choice (the consent prompt or the Privacy switch).
  static Future<void> setConsent(bool granted) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_choiceKey, granted ? 'granted' : 'denied');
    await prefs.setBool(_optOutKey, !granted);
    await _apply();
  }

  /// Whether the user turned analytics off, or it is off until they opt in.
  static Future<bool> isOptedOut() async => !await isCollectionAllowed();

  /// Turns all analytics events and session replay off (or back on) and
  /// remembers the choice across launches. For a privacy toggle in settings.
  static Future<void> setOptedOut(bool optedOut) => setConsent(!optedOut);

  /// Ties events to the signed-in user by opaque id only (no email or other
  /// person properties).
  static Future<void> identify(String userId) async {
    if (!_started || !_enabled) return;
    try {
      await _backend.identify(userId);
    } catch (e) {
      debugPrint('[Analytics] identify failed: $e');
    }
  }

  /// Clears the identity on sign-out.
  static Future<void> reset() async {
    if (!_started) return;
    try {
      await _backend.reset();
    } catch (e) {
      debugPrint('[Analytics] reset failed: $e');
    }
  }

  static Future<void> _applying = Future<void>.value();

  /// Starts, enables or disables PostHog to match the consent state (one
  /// change at a time, so it is never set up twice).
  static Future<void> _apply() =>
      _applying = _applying.then((_) => _applyNow(), onError: (_) => _applyNow());

  static Future<void> _applyNow() async {
    final config = _config;
    if (config == null) return;
    final allowed = await isCollectionAllowed();
    try {
      if (allowed) {
        if (!_started) {
          final c = config()..optOut = false;
          await _backend.setup(c);
          _started = true;
          _enabled = true;
          final userId = _currentUserId?.call();
          if (userId != null) await _backend.identify(userId);
        } else if (!_enabled) {
          await _backend.enable();
          _enabled = true;
        }
      } else if (_started && _enabled) {
        await _backend.disable();
        _enabled = false;
      }
    } catch (e) {
      debugPrint('[Analytics] applying consent failed: $e');
    }
  }

  static Future<SharedPreferences?> _prefs() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  static bool? _choice(SharedPreferences prefs) {
    switch (prefs.getString(_choiceKey)) {
      case 'granted':
        return true;
      case 'denied':
        return false;
    }
    // Earlier versions only stored an opt-out.
    return prefs.getBool(_optOutKey) == true ? false : null;
  }

  static AnalyticsConsentRegion _region(SharedPreferences prefs) {
    switch (prefs.getString(_regionKey)) {
      case 'required':
        return AnalyticsConsentRegion.required;
      case 'not_required':
        return AnalyticsConsentRegion.notRequired;
    }
    return AnalyticsConsentRegion.unknown;
  }

  static Future<void> _capture(String event, Map<String, Object> props) async {
    if (!_started || !_enabled) return;
    try {
      await _backend.capture(event, props);
    } catch (e) {
      debugPrint('[Analytics] capture "$event" failed: $e');
    }
  }

  /// A new trip was created.
  static Future<void> tripCreated({
    required String tripId,
    String? destination,
    int? durationDays,
  }) =>
      _capture('trip_created', {
        'trip_id': tripId,
        'destination': ?destination,
        'duration_days': ?durationDays,
      });

  /// An AI itinerary finished generating.
  static Future<void> planGenerated({
    required String tripId,
    int? stopCount,
    int? durationMs,
  }) =>
      _capture('plan_generated', {
        'trip_id': tripId,
        'stop_count': ?stopCount,
        'duration_ms': ?durationMs,
      });

  /// A place was added to a trip. [source] distinguishes the entry point:
  /// 'discovery' (nearby sheet), 'explore', 'quick_add'.
  static Future<void> placeAdded({
    required String tripId,
    required String source,
    String? placeName,
    String? category,
  }) =>
      _capture('place_added', {
        'trip_id': tripId,
        'source': source,
        'place_name': ?placeName,
        'category': ?category,
      });

  /// The Travelino Pro screen opened. [source]: 'profile', 'quota_sheet',
  /// or another entry point.
  static Future<void> paywallViewed({required String source}) =>
      _capture('paywall_viewed', {'source': source});

  /// The user tapped a purchase option ('monthly', 'yearly', 'trip_pass').
  static Future<void> purchaseStarted({required String option}) =>
      _capture('purchase_started', {'option': option});

  /// The server confirmed a purchase.
  static Future<void> purchaseVerified({
    required String productId,
    required bool restored,
  }) =>
      _capture('purchase_verified', {
        'product_id': productId,
        'restored': restored,
      });

  /// The upgrade sheet opened after a daily limit. [variant]: 'upgrade' or
  /// 'plain'.
  static Future<void> quotaSheetShown({
    required String bucket,
    required String scope,
    required String variant,
  }) =>
      _capture('quota_sheet_shown', {
        'bucket': bucket,
        'scope': scope,
        'variant': variant,
      });

  /// A rewarded ad ended. [result]: 'rewarded', 'dismissed', 'unavailable',
  /// 'not_allowed', 'failed'.
  static Future<void> rewardedAdFinished({required String result}) =>
      _capture('rewarded_ad_finished', {'result': result});

  /// An affiliate booking link was opened (partner and link kind only; no
  /// place names, coordinates or dates).
  static Future<void> affiliateLinkOpened({
    required String partner,
    required String kind,
  }) =>
      _capture('affiliate_link_opened', {'partner': partner, 'kind': kind});
}

/// What [Analytics] needs from PostHog (replaced in tests).
abstract class AnalyticsBackend {
  Future<void> setup(PostHogConfig config);
  Future<void> enable();
  Future<void> disable();
  Future<void> identify(String userId);
  Future<void> reset();
  Future<void> capture(String event, Map<String, Object> properties);
}

class _PostHogBackend implements AnalyticsBackend {
  const _PostHogBackend();

  @override
  Future<void> setup(PostHogConfig config) => Posthog().setup(config);

  @override
  Future<void> enable() => Posthog().enable();

  @override
  Future<void> disable() => Posthog().disable();

  @override
  Future<void> identify(String userId) => Posthog().identify(userId: userId);

  @override
  Future<void> reset() => Posthog().reset();

  @override
  Future<void> capture(String event, Map<String, Object> properties) =>
      Posthog().capture(eventName: event, properties: properties);
}
