import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/features/plans/data/plan_template.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';

typedef LatLngPair = ({double lat, double lng});

/// Best-effort current location for ranking nearby plans. Only reads the GPS
/// when permission is *already* granted — never triggers a permission prompt on
/// home load. Returns null otherwise (callers fall back to popular plans).
final userLocationProvider = FutureProvider<LatLngPair?>((ref) async {
  final service = ref.watch(locationServiceProvider);
  try {
    if (!await service.checkLocationPermission()) return null;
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
