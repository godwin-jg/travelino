import 'package:flutter/foundation.dart';
import 'package:posthog_flutter/posthog_flutter.dart';

/// Thin wrapper over PostHog for product-funnel events. Centralizes event
/// names and property shapes so call sites stay tidy and the schema is
/// consistent. All methods are fire-and-forget and never throw — analytics
/// must never break a user flow.
class Analytics {
  Analytics._();

  static Future<void> _capture(String event, Map<String, Object> props) async {
    try {
      await Posthog().capture(eventName: event, properties: props);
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
        if (destination != null) 'destination': destination,
        if (durationDays != null) 'duration_days': durationDays,
      });

  /// An AI itinerary finished generating.
  static Future<void> planGenerated({
    required String tripId,
    int? stopCount,
    int? durationMs,
  }) =>
      _capture('plan_generated', {
        'trip_id': tripId,
        if (stopCount != null) 'stop_count': stopCount,
        if (durationMs != null) 'duration_ms': durationMs,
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
        if (placeName != null) 'place_name': placeName,
        if (category != null) 'category': category,
      });
}
