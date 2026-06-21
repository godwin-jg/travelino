import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/services/places_service.dart';

/// Currently selected vibe filter on the Explore tab.
/// null = no filter, shows general tourist attractions.
final selectedExploreVibeProvider = StateProvider<String?>((ref) => null);

/// Pinned search location set when the user searches for a city.
/// null = use the device's GPS location.
final exploreSearchLocationProvider =
    StateProvider<({double lat, double lng, String label})?>((ref) => null);

/// Maps each vibe to Places API types that represent it.
const vibeToPlaceTypes = <String, List<String>>{
  'Spiritual': ['hindu_temple', 'place_of_worship', 'buddhist_temple'],
  'Adventure': ['hiking_area', 'national_park', 'campground'],
  'Scenic': ['scenic_spot', 'park', 'beach'],
  'Foodie': ['restaurant', 'cafe', 'market'],
  'Heritage': ['museum', 'cultural_landmark', 'historical_landmark'],
  'Nature': ['national_park', 'botanical_garden', 'wildlife_park'],
};

/// Nearby places based on user/searched location and optional vibe filter.
final exploreNearbyProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final placesService = ref.watch(placesServiceProvider);
  final gpsLocation = ref.watch(userLocationProvider);
  final searchLocation = ref.watch(exploreSearchLocationProvider);
  final selectedVibe = ref.watch(selectedExploreVibeProvider);

  final lat = searchLocation?.lat ?? gpsLocation?.latitude;
  final lng = searchLocation?.lng ?? gpsLocation?.longitude;
  if (lat == null || lng == null) return const [];

  final types =
      selectedVibe != null && vibeToPlaceTypes.containsKey(selectedVibe)
          ? vibeToPlaceTypes[selectedVibe]!
          : ['tourist_attraction'];

  return placesService.searchNearby(
    lat: lat,
    lng: lng,
    radius: 30000,
    types: types,
  );
});

/// Bumped each time the user taps "Shuffle". 0 = the API's default prominence
/// order (famous places first); any other value reshuffles the *already
/// fetched* list client-side, so it's instant and costs no extra API calls.
final exploreShuffleSeedProvider = StateProvider<int>((ref) => 0);

/// The nearby list as actually displayed: prominence order by default,
/// deterministically reshuffled when the user has tapped Shuffle. Re-deriving
/// off the seed (rather than refetching) keeps it free and instant.
final exploreNearbyDisplayProvider =
    Provider.autoDispose<AsyncValue<List<Map<String, dynamic>>>>((ref) {
  final base = ref.watch(exploreNearbyProvider);
  final seed = ref.watch(exploreShuffleSeedProvider);
  return base.whenData((places) {
    if (seed == 0 || places.length < 2) return places;
    return [...places]..shuffle(Random(seed));
  });
});
