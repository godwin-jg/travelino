import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/core/services/places_service.dart';

/// Currently selected vibe filter on the Explore tab.
/// null = no filter, shows general tourist attractions.
final selectedExploreVibeProvider = StateProvider<String?>((ref) => null);

/// Pinned search location set when the user searches for a city.
/// null = use the device's GPS location.
final exploreSearchLocationProvider =
    StateProvider<({double lat, double lng, String label})?>((ref) => null);

/// Maps each vibe to the categories searched for it. Every entry must be a
/// legacy Nearby Search "Table 1" type or an app category that
/// [PlacesService] maps to a Table 1 type + keyword — Places API (New) types
/// and response-only types are ignored by the legacy `type` filter (the call
/// is still billed). Each entry is one billed request, so keep it to two.
const vibeToPlaceTypes = <String, List<String>>{
  // hindu_temple + keyword "temple" (Jain, Buddhist, Sikh temples).
  'Spiritual': ['hindu_temple', 'place_of_worship'],
  // tourist_attraction + keyword "mountain", and campgrounds.
  'Adventure': ['mountain', 'campground'],
  // tourist_attraction + keyword "viewpoint" / "beach".
  'Scenic': ['viewpoint', 'beach'],
  'Foodie': ['restaurant', 'cafe'],
  // tourist_attraction is shared with the unfiltered "All" view (same cache
  // entry), so Heritage usually costs a single extra request.
  'Heritage': ['museum', 'tourist_attraction'],
  // park + tourist_attraction with keyword "nature".
  'Nature': ['park', 'natural_feature'],
};

/// What each vibe asks the OSM places table for (see [exploreOsmFilterFor]
/// and [OsmCategoryFilter.vibes]). A vibe without an entry (Foodie: the
/// table holds sights, not food) goes straight to Google.
const exploreOsmFilters = OsmCategoryFilter.vibes;

/// The OSM filter for Explore's [vibe] (null vibe = everything); null when
/// the table has nothing for it.
OsmCategoryFilter? exploreOsmFilterFor(String? vibe) {
  if (vibe == null || !vibeToPlaceTypes.containsKey(vibe)) {
    return OsmCategoryFilter.all;
  }
  return exploreOsmFilters[vibe];
}

/// Explore's search radius around the pinned city or GPS cell.
const exploreSearchRadiusMeters = 30000.0;

/// Places for Explore around ([lat], [lng]) and [vibe]: the OSM table first
/// (free); Google Nearby Search (one billed request per vibe type) only
/// when it has fewer than [osmNearbyMinResults] places for the request,
/// merged and deduplicated (see [osmFirstNearby]). Anywhere the table has
/// no data yet, this is the Google search Explore always made.
Future<List<Map<String, dynamic>>> exploreNearbyPlaces({
  required PlacesService places,
  required OsmPlacesService? osm,
  required double lat,
  required double lng,
  String? vibe,
}) {
  final types = vibe != null && vibeToPlaceTypes.containsKey(vibe)
      ? vibeToPlaceTypes[vibe]!
      : const ['tourist_attraction'];
  return osmFirstNearby(
    osm: osm,
    lat: lat,
    lng: lng,
    radiusMeters: exploreSearchRadiusMeters,
    filter: exploreOsmFilterFor(vibe),
    searchGoogle: () => places.searchNearby(
      lat: lat,
      lng: lng,
      radius: exploreSearchRadiusMeters,
      types: types,
    ),
  );
}

typedef ExploreCenter = ({double lat, double lng});

/// Snaps a GPS fix to a 0.05° (~5.5 km) grid. Explore searches a 30 km
/// radius, so a finer key would only re-bill near-identical results.
ExploreCenter? _gpsCell(LatLng? p) => p == null
    ? null
    : (
        lat: (p.latitude * 20).round() / 20,
        lng: (p.longitude * 20).round() / 20,
      );

/// How much closer (in metres) a fix must be to a neighbouring cell's centre
/// than to the current one before Explore switches cells. Without this band,
/// GPS jitter of a few metres at a cell edge flips the search back and forth.
const _cellSwitchMarginMeters = 1000.0;

/// Equirectangular distance — plenty accurate over a few kilometres.
double _metersBetween(double lat1, double lng1, double lat2, double lng2) {
  const earthRadius = 6371000.0;
  const rad = pi / 180;
  final x = (lng2 - lng1) * rad * cos((lat1 + lat2) / 2 * rad);
  final y = (lat2 - lat1) * rad;
  return sqrt(x * x + y * y) * earthRadius;
}

/// The cell to search around after [fix], given the [current] one: moves to
/// the fix's cell only once the fix is clearly inside it (see
/// [_cellSwitchMarginMeters]). A lost fix keeps the current cell.
ExploreCenter? _nextCenter(ExploreCenter? current, LatLng? fix) {
  final cell = _gpsCell(fix);
  if (cell == null) return current;
  if (current == null || cell == current) return cell;
  final toCurrent =
      _metersBetween(fix!.latitude, fix.longitude, current.lat, current.lng);
  final toCell = _metersBetween(fix.latitude, fix.longitude, cell.lat, cell.lng);
  return toCurrent - toCell > _cellSwitchMarginMeters ? cell : current;
}

/// The GPS point Explore searches around when no city is pinned.
///
/// Snapped to [_gpsCell], so moving around only triggers a new (billed)
/// Nearby Search after moving well into another ~5 km cell instead of on
/// every 10 m fix (with hysteresis, so jitter at a cell edge doesn't flip
/// between two result sets). Frozen while the Explore tab is not visible — it
/// stays mounted offstage in the shell's IndexedStack and under pushed routes
/// — so nothing is fetched for a screen nobody is looking at; the latest cell
/// is applied when the tab becomes visible again (see
/// [ExploreGpsCenterNotifier.setVisible]).
final exploreGpsCenterProvider =
    NotifierProvider.autoDispose<ExploreGpsCenterNotifier, ExploreCenter?>(
  ExploreGpsCenterNotifier.new,
);

class ExploreGpsCenterNotifier extends AutoDisposeNotifier<ExploreCenter?> {
  bool _visible = true;
  ExploreCenter? _latest;

  @override
  ExploreCenter? build() {
    ref.listen<LatLng?>(
      userLocationProvider,
      (_, fix) {
        final next = _nextCenter(_latest, fix);
        if (next == _latest) return;
        _latest = next;
        if (_visible) state = next;
      },
    );
    return _latest = _gpsCell(ref.read(userLocationProvider));
  }

  /// Called by the Explore screen when the tab is shown or hidden. Must not
  /// be called while the widget tree is building.
  void setVisible(bool visible) {
    _visible = visible;
    if (visible && _latest != null && _latest != state) state = _latest;
  }
}

/// Nearby places based on user/searched location and optional vibe filter
/// (OSM first, see [exploreNearbyPlaces]). Entries from the OSM table are
/// marked `OsmPlaceMaps.isOsm`.
final exploreNearbyProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final placesService = ref.watch(placesServiceProvider);
  final osm = ref.watch(osmPlacesServiceProvider);
  final searchLocation = ref.watch(exploreSearchLocationProvider);
  final selectedVibe = ref.watch(selectedExploreVibeProvider);

  // Only follow GPS when no city is pinned.
  final center = searchLocation != null
      ? (lat: searchLocation.lat, lng: searchLocation.lng)
      : ref.watch(exploreGpsCenterProvider);
  if (center == null) return const [];

  return exploreNearbyPlaces(
    places: placesService,
    osm: osm,
    lat: center.lat,
    lng: center.lng,
    vibe: selectedVibe,
  );
});

/// Bumped each time the user taps "Shuffle". 0 = the API's default prominence
/// order (famous places first); any other value reshuffles the *already
/// fetched* list client-side, so it's instant and costs no extra API calls.
final exploreShuffleSeedProvider = StateProvider<int>((ref) => 0);

/// The nearby list as actually displayed: prominence order by default,
/// deterministically reshuffled when the user has tapped Shuffle. Re-deriving
/// off the seed (rather than refetching) keeps it free and instant.
///
/// While a new search loads (vibe change, new GPS cell) the previous list
/// stays visible with `isLoading` set, instead of flashing a spinner and
/// losing the scroll position.
final exploreNearbyDisplayProvider =
    Provider.autoDispose<AsyncValue<List<Map<String, dynamic>>>>((ref) {
  final base = ref.watch(exploreNearbyProvider);
  final seed = ref.watch(exploreShuffleSeedProvider);
  List<Map<String, dynamic>> arrange(List<Map<String, dynamic>> places) {
    if (seed == 0 || places.length < 2) return places;
    return [...places]..shuffle(Random(seed));
  }

  final previous = base.valueOrNull;
  if (base.isLoading && previous != null) {
    return const AsyncLoading<List<Map<String, dynamic>>>()
        .copyWithPrevious(AsyncData(arrange(previous)));
  }
  return base.whenData(arrange);
});
