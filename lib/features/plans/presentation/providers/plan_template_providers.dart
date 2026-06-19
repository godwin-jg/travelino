import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/features/plans/data/plan_template.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';

typedef LatLngPair = ({double lat, double lng});

/// Best-effort current location for ranking nearby plans and showing city-based
/// teasers. Requests permission on first run (shows the system dialog once;
/// subsequent calls return the cached result without prompting). Returns null
/// on denial or GPS failure — callers fall back gracefully.
final userLocationProvider = FutureProvider<LatLngPair?>((ref) async {
  final service = ref.watch(locationServiceProvider);
  try {
    final granted = await service.requestLocationPermission();
    if (!granted) return null;
    final pos = await service.getCurrentLocation();
    return (lat: pos.latitude, lng: pos.longitude);
  } catch (_) {
    return null;
  }
});

/// Curated plans for the home carousel, ranked by distance from the user (or
/// by popularity when location is unavailable).
final nearbyPlanTemplatesProvider =
    FutureProvider<List<PlanTemplate>>((ref) async {
  final location = await ref.watch(userLocationProvider.future);
  final repo = ref.watch(planTemplateRepositoryProvider);
  return repo.nearbyTemplates(
    lat: location?.lat,
    lng: location?.lng,
    limit: 10,
  );
});

/// A single template by id — used by the preview screen when opened via a deep
/// link (no template passed through navigation `extra`).
final planTemplateByIdProvider =
    FutureProvider.family<PlanTemplate?, String>((ref, id) async {
  return ref.watch(planTemplateRepositoryProvider).getTemplate(id);
});
