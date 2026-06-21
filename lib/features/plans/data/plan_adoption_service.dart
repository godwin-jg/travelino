import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/plans/data/plan_template.dart';
import 'package:travelino/shared/models/trip.dart';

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

    final now = DateTime.now();
    final draft = Trip(
      id: const Uuid().v4(),
      userId: user,
      title: template.title,
      // Keep the template's canonical endpoints so the cached itinerary stays
      // valid; origin personalization is a later phase.
      startLocationName: template.startLocationName,
      startLat: template.startLat,
      startLng: template.startLng,
      endLocationName: template.endLocationName,
      endLat: template.endLat,
      endLng: template.endLng,
      budgetSpent: 0,
      status: 'planned',
      aiItinerary: template.aiItinerary,
      vibeTags: template.tags,
      stayPreference: 'without',
      durationDays: template.durationDays,
      currency: template.currency,
      templateId: template.id,
      createdAt: now,
      updatedAt: now,
    );

    final created = await client.createTrip(draft);

    final itinerary = template.aiItinerary;
    if (itinerary != null && itinerary.isNotEmpty) {
      final (placeIdLookup, photoUrlLookup) = _buildLookups(template.stops);
      await _ref.read(planApplicationServiceProvider).applyItinerary(
            trip: created,
            itinerary: itinerary,
            placeIdLookup: placeIdLookup,
            photoUrlLookup: photoUrlLookup,
          );
    }

    _ref.invalidate(recentTripsProvider);
    return created;
  }

  /// Builds normalized-name → place_id / photo_url maps from a template's
  /// enriched anchor stops, so adopted stops carry place IDs and photos.
  (Map<String, String>, Map<String, String>) _buildLookups(
    List<Map<String, dynamic>> stops,
  ) {
    final placeIds = <String, String>{};
    final photos = <String, String>{};
    for (final stop in stops) {
      final name = (stop['name'] as String?)?.trim();
      if (name == null || name.isEmpty) continue;
      final key = _normalizeName(name);
      final placeId = stop['place_id'] as String?;
      final photoUrl = stop['photo_url'] as String?;
      if (placeId != null && placeId.isNotEmpty) placeIds[key] = placeId;
      if (photoUrl != null && photoUrl.isNotEmpty) photos[key] = photoUrl;
    }
    return (placeIds, photos);
  }

  String _normalizeName(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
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
