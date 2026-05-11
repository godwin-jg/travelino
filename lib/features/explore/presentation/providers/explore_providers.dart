import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/services/places_service.dart';

/// Currently selected vibe filter on the Explore tab.
/// null = no filter, shows general tourist attractions.
final selectedExploreVibeProvider = StateProvider<String?>((ref) => null);

/// Maps each vibe to Places API types that represent it.
const vibeToPlaceTypes = <String, List<String>>{
  'Spiritual': ['hindu_temple', 'place_of_worship', 'buddhist_temple'],
  'Adventure': ['hiking_area', 'national_park', 'campground'],
  'Scenic': ['scenic_spot', 'park', 'beach'],
  'Foodie': ['restaurant', 'cafe', 'market'],
  'Heritage': ['museum', 'cultural_landmark', 'historical_landmark'],
  'Nature': ['national_park', 'botanical_garden', 'wildlife_park'],
};

/// Nearby places based on user location and optional vibe filter.
final exploreNearbyProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final placesService = ref.watch(placesServiceProvider);
  final location = ref.watch(userLocationProvider);
  final selectedVibe = ref.watch(selectedExploreVibeProvider);

  if (location == null) return const [];

  final types =
      selectedVibe != null && vibeToPlaceTypes.containsKey(selectedVibe)
          ? vibeToPlaceTypes[selectedVibe]!
          : ['tourist_attraction'];

  return placesService.searchNearby(
    lat: location.latitude,
    lng: location.longitude,
    radius: 30000,
    types: types,
  );
});
