import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/features/map/data/hidden_gem_service.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';

final discoveryModeProvider =
    StateProvider<DiscoveryMode>((ref) => DiscoveryMode.all);

final filteredPlacesProvider =
    FutureProvider.family<List<Map<String, dynamic>>, NearbyQuery>(
        (ref, query) async {
  final places = await ref.watch(nearbyPlacesProvider(query).future);
  final mode = ref.watch(discoveryModeProvider);
  final service = ref.watch(hiddenGemServiceProvider);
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
});

final gemScoreProvider = Provider.family<double, Map<String, dynamic>>((ref, place) {
  return ref.watch(hiddenGemServiceProvider).calculateGemScore(place);
});
