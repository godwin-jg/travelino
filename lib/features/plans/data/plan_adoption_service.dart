import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/plans/data/plan_privacy.dart';
import 'package:travelino/features/plans/data/plan_template.dart';
import 'package:travelino/shared/models/trip.dart';

/// The adopted trip was created, but materializing its stops failed. The trip
/// already carries the full itinerary, so callers should open it (stops can
/// be applied from the plan view) instead of retrying, which would create a
/// duplicate trip and count the adoption twice.
class PartialAdoptionException implements Exception {
  PartialAdoptionException(this.trip, this.cause);

  final Trip trip;
  final Object cause;

  @override
  String toString() => 'PartialAdoptionException(${trip.id}): $cause';
}

/// Clones a curated [PlanTemplate] into a personal trip for the current user.
///
/// Reuses the existing pipeline end to end: [TripRepository.createTrip] to
/// persist the trip (its insert trigger bumps the template's adoption count),
/// then [PlanApplicationService.applyItinerary] to materialize, select and
/// order the stops from the cached itinerary.
class PlanAdoptionService {
  PlanAdoptionService(this._ref);

  final Ref _ref;

  Future<Trip> adoptTemplate(PlanTemplate template) async {
    final client = _ref.read(tripRepositoryProvider);
    final user = _ref.read(supabaseUserIdProvider);
    if (user == null) {
      throw StateError('Must be signed in to adopt a plan');
    }

    // Plans published before start points were generalized can still carry
    // the author's raw GPS start ("Current Location") — never inherit a
    // stranger's origin; start those at the hub instead.
    final gpsStart = PlanPrivacy.isGpsLabel(template.startLocationName);
    // Only public itinerary fields are cloned (drops e.g. the author's
    // custom_narrative, which the journal would show as the adopter's own).
    final itinerary = PlanPrivacy.itinerary(
      template.aiItinerary,
      privateOrigin:
          gpsStart ? (lat: template.startLat, lng: template.startLng) : null,
      publicStartName: gpsStart ? template.hubName : null,
    );

    final now = DateTime.now();
    final draft = Trip(
      id: const Uuid().v4(),
      userId: user,
      title: template.title,
      // Keep the template's canonical endpoints so the cached itinerary stays
      // valid; origin personalization is a later phase.
      startLocationName:
          gpsStart ? template.hubName : template.startLocationName,
      startLat: gpsStart ? template.hubLat : template.startLat,
      startLng: gpsStart ? template.hubLng : template.startLng,
      endLocationName: template.endLocationName,
      endLat: template.endLat,
      endLng: template.endLng,
      budgetSpent: 0,
      status: 'planned',
      aiItinerary: itinerary,
      vibeTags: template.tags,
      stayPreference: 'without',
      durationDays: template.durationDays,
      currency: template.currency,
      templateId: template.id,
      createdAt: now,
      updatedAt: now,
    );

    final created = await client.createTrip(draft);
    _ref.invalidate(recentTripsProvider);

    if (itinerary != null && itinerary.isNotEmpty) {
      try {
        await _ref.read(planApplicationServiceProvider).applyItinerary(
              trip: created,
              itinerary: itinerary,
              // The template's plan is the whole route of the new trip.
              deselectUnplanned: true,
              knownPlaces: _knownPlaces(template.stops),
            );
      } catch (e) {
        throw PartialAdoptionException(created, e);
      }
    }

    return created;
  }

  /// The template's enriched anchor stops as known places, so adopted stops
  /// carry place IDs, coordinates and photos. Rows are untrusted JSON.
  List<PlanPlaceRef> _knownPlaces(List<Map<String, dynamic>> stops) {
    return [
      for (final stop in stops)
        if ((stop['name']?.toString().trim() ?? '').isNotEmpty)
          PlanPlaceRef(
            name: stop['name'].toString().trim(),
            placeId: stop['place_id']?.toString(),
            lat: (stop['lat'] as num?)?.toDouble(),
            lng: (stop['lng'] as num?)?.toDouble(),
            // Older rows may still embed the Maps key; stops persist key-less
            // (applyItinerary strips it too).
            photoUrl: _photoUrl(stop['photo_url']),
          ),
    ];
  }

  String? _photoUrl(Object? raw) {
    final url = raw?.toString().trim();
    if (url == null || url.isEmpty) return null;
    return PlacePhotoUrls.stripKey(url);
  }
}

/// Current user id, or null when signed out. Reactive: recomputes whenever the
/// auth state changes (sign in / out / switch account) by watching the auth
/// stream, so dependents never read a stale identity. Reading
/// `auth.currentUser` once would cache the first user forever.
final supabaseUserIdProvider = Provider<String?>((ref) {
  final authState = ref.watch(authStateProvider);
  final streamUser = authState.whenOrNull(data: (s) => s.session?.user);
  return (streamUser ?? SupabaseService.client.auth.currentUser)?.id;
});

final planAdoptionServiceProvider = Provider<PlanAdoptionService>((ref) {
  return PlanAdoptionService(ref);
});
