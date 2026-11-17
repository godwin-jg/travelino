import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/features/map/data/hidden_gem_service.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';

final discoveryModeProvider =
    StateProvider<DiscoveryMode>((ref) => DiscoveryMode.all);

final filteredPlacesProvider =
    FutureProvider.autoDispose.family<List<Map<String, dynamic>>, NearbyQuery>(
        (ref, query) async {
  final places = await ref.watch(nearbyPlacesProvider(query).future);
  final mode = ref.watch(discoveryModeProvider);
  final service = ref.watch(hiddenGemServiceProvider);
  return filterNearbyPlaces(places, mode, service);
});

/// The nearby list for [mode]. Google results go through [service] as
/// before; OSM places have no Google reviews unless one was merged in, so
/// they are judged by `DiscoveredPlace`'s notability rules instead: Tourist
/// keeps must-visit places, Local keeps local ones, and both sort with the
/// notability equivalents of rating and review count.
List<Map<String, dynamic>> filterNearbyPlaces(
  List<Map<String, dynamic>> places,
  DiscoveryMode mode,
  HiddenGemService service,
) {
  if (!OsmPlaceMaps.containsOsm(places)) {
    // Google only: exactly the previous behaviour.
    final filtered = service.filterPlaces(places, mode);
    switch (mode) {
      case DiscoveryMode.tourist:
        filtered.sort((a, b) {
          final ra = (a['user_ratings_total'] as num?)?.toInt() ?? 0;
          final rb = (b['user_ratings_total'] as num?)?.toInt() ?? 0;
          return rb.compareTo(ra);
        });
        return filtered;
      case DiscoveryMode.local:
      case DiscoveryMode.all:
        return service.sortByGemScore(filtered);
    }
  }

  final googleKept = Set<Map<String, dynamic>>.identity()
    ..addAll(service.filterPlaces(
      places.where((p) => !OsmPlaceMaps.isOsm(p)).toList(),
      mode,
    ));
  final kept = <({Map<String, dynamic> place, double reviews, double gem})>[];
  for (final place in places) {
    final ({double reviews, double gem}) rank;
    if (OsmPlaceMaps.isOsm(place)) {
      final osm = OsmPlaceMaps.toDiscoveredPlace(place);
      final keep = switch (mode) {
        DiscoveryMode.tourist => osm.isMustVisit,
        DiscoveryMode.local => osm.isLocal,
        DiscoveryMode.all => true,
      };
      if (!keep) continue;
      final reviews = osm.rankingReviewCount;
      rank = (
        reviews: reviews,
        gem: ((osm.rankingRating / 5.0) *
                (1.0 - (reviews / 500.0).clamp(0.0, 1.0)))
            .clamp(0.0, 1.0),
      );
    } else {
      if (!googleKept.contains(place)) continue;
      rank = (
        reviews: (place['user_ratings_total'] as num?)?.toDouble() ?? 0,
        gem: service.calculateGemScore(place),
      );
    }
    kept.add((place: place, reviews: rank.reviews, gem: rank.gem));
  }
  final byTourist = mode == DiscoveryMode.tourist;
  final ordered = [
    for (var i = 0; i < kept.length; i++) (index: i, entry: kept[i]),
  ]..sort((a, b) {
      final byScore = byTourist
          ? b.entry.reviews.compareTo(a.entry.reviews)
          : b.entry.gem.compareTo(a.entry.gem);
      return byScore != 0 ? byScore : a.index.compareTo(b.index);
    });
  return [for (final e in ordered) e.entry.place];
}
