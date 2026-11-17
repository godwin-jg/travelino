import 'dart:math' as math;

import 'package:travelino/features/ai/data/route_discovery_models.dart';

/// What [PlaceDedupe] compares about a place.
class DedupeKey {
  const DedupeKey({
    required this.names,
    required this.lat,
    required this.lng,
    this.isArea = false,
    this.wikipedia,
    this.wikidata,
    this.exactNameOnly = false,
  });

  /// A [DiscoveredPlace]'s key: its display and local names, and for OSM
  /// places whether it is an area and its Wikipedia article.
  factory DedupeKey.of(DiscoveredPlace place, {bool exactNameOnly = false}) =>
      DedupeKey(
        names: [place.name, ?place.localName],
        lat: place.lat,
        lng: place.lng,
        // An OSM place's category is the discovery category ('park',
        // 'nature', ...); with its kind that is enough for the area test.
        isArea: place.isOsm &&
            PlaceDedupe.isAreaLike(category: place.category, kind: place.kind),
        wikipedia: place.wikipedia,
        exactNameOnly: exactNameOnly,
      );

  /// Matches only by an exactly equal name within the same-name distance:
  /// for Google results that are food, lodging or shops (never an OSM
  /// sight, yet often right next to one or named after it: "Palace View
  /// Hotel") and for the trip's own stops.
  final bool exactNameOnly;

  /// Every name the place goes by (an OSM row's English and local names).
  final List<String> names;
  final double lat;
  final double lng;

  /// Mapped as an area (park, lake, fort, ...): its position is the area's
  /// centre, which can sit far from Google's pin.
  final bool isArea;
  final String? wikipedia;
  final String? wikidata;
}

/// Finds and merges the same place returned by Travelino's OSM places table
/// and by Google Places (and duplicates inside the OSM results).
///
/// An OSM place and a Google result are one place when either
///  - they are within [sameSpotMeters] of each other, whatever their names,
///    or
///  - one of their names matches and they are within [sameNameMeters]
///    ([sameNameAreaMeters] when the OSM place is an area such as a park,
///    lake or fort).
/// A Google result that is food, lodging or a shop ([isNonSight]), and a
/// trip's own stop, match only an exactly equal name: a cafe 30 m from a
/// palace's centre, or a "Palace View Hotel", is not the palace.
/// Names are compared normalized and Unicode-aware (letters, marks and
/// digits of every script), and an OSM place's English and local names both
/// count, so a Google "Mysore Palace" matches an OSM row named
/// "ಮೈಸೂರು ಅರಮನೆ" whose `name_en` is "Mysore Palace". A name of two or more
/// words contained in the other as whole words also matches
/// ("Chamundeshwari Temple" in "Sri Chamundeshwari Temple"); a single
/// generic word ("Temple") never does.
///
/// Two OSM places are one place when they name the same Wikipedia article
/// or Wikidata item (OSM often maps a site twice, e.g. a garden as two
/// ways), or when a name matches within the same-name distance. The
/// same-spot rule is not used between OSM places: distinct features can be
/// that close (a shrine inside a fort).
class PlaceDedupe {
  PlaceDedupe._();

  /// Same spot: one place whatever the names (OSM vs Google).
  static const sameSpotMeters = 40.0;

  /// Same name within this distance: one place.
  static const sameNameMeters = 150.0;

  /// Same name within this distance when the OSM place is an area.
  static const sameNameAreaMeters = 1000.0;

  /// OSM kinds mapped as areas (their position is the area's centre).
  static const _areaKinds = {
    'park',
    'garden',
    'lake',
    'reservoir',
    'national_park',
    'wildlife_sanctuary',
    'nature_reserve',
    'protected_area',
    'beach',
    'island',
    'zoo',
    'theme_park',
    'fort',
    'castle',
    'palace',
    'archaeological_site',
    'ruins',
  };

  /// OSM and discovery categories whose places are areas.
  static const _areaCategories = {'park', 'beach'};

  static final _nonWordChars = RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true);
  static final _spaces = RegExp(r'\s+');

  /// Lower-case words, keeping letters (with combining marks, e.g.
  /// Devanagari vowel signs) and digits of every script.
  static String normalizeName(String name) => name
      .toLowerCase()
      .replaceAll(_nonWordChars, ' ')
      .replaceAll(_spaces, ' ')
      .trim();

  /// Whether any name in [a] matches any name in [b]: equal after
  /// [normalizeName], or a name of two or more words contained in the other
  /// as whole words.
  static bool namesMatch(Iterable<String> a, Iterable<String> b) {
    final keysA = {for (final n in a) normalizeName(n)}..remove('');
    final keysB = {for (final n in b) normalizeName(n)}..remove('');
    for (final ka in keysA) {
      for (final kb in keysB) {
        if (ka == kb) return true;
        final (shorter, longer) = ka.length <= kb.length ? (ka, kb) : (kb, ka);
        if (shorter.contains(' ') && ' $longer '.contains(' $shorter ')) {
          return true;
        }
      }
    }
    return false;
  }

  /// Great-circle distance in metres.
  static double distanceMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const earthRadius = 6371000.0;
    const rad = math.pi / 180;
    final dLat = (lat2 - lat1) * rad;
    final dLng = (lng2 - lng1) * rad;
    final sinLat = math.sin(dLat / 2);
    final sinLng = math.sin(dLng / 2);
    final h = sinLat * sinLat +
        math.cos(lat1 * rad) * math.cos(lat2 * rad) * sinLng * sinLng;
    return 2 * earthRadius * math.asin(math.min(1.0, math.sqrt(h)));
  }

  /// Whether a place of [category] / [kind] is mapped as an area.
  static bool isAreaLike({String? category, String? kind}) =>
      _areaCategories.contains(category) || _areaKinds.contains(kind);

  /// Whether OSM place [osm] and Google result [google] are one place. A
  /// key with [DedupeKey.exactNameOnly] matches only an equal name.
  static bool sameOsmAndGoogle(DedupeKey osm, DedupeKey google) {
    final d = distanceMeters(osm.lat, osm.lng, google.lat, google.lng);
    final limit = osm.isArea ? sameNameAreaMeters : sameNameMeters;
    if (osm.exactNameOnly || google.exactNameOnly) {
      return d <= limit && exactNamesMatch(osm.names, google.names);
    }
    if (d <= sameSpotMeters) return true;
    return d <= limit && namesMatch(osm.names, google.names);
  }

  /// Whether a name in [a] equals one in [b] after [normalizeName].
  static bool exactNamesMatch(Iterable<String> a, Iterable<String> b) {
    final keysA = {for (final n in a) normalizeName(n)}..remove('');
    return b.any((n) => keysA.contains(normalizeName(n)));
  }

  /// Google types of places that are never an OSM sight (the table holds no
  /// food, lodging or shops).
  static const _nonSightTypes = {
    'restaurant',
    'cafe',
    'bar',
    'bakery',
    'food',
    'meal_takeaway',
    'meal_delivery',
    'night_club',
    'lodging',
    'store',
    'shopping_mall',
    'supermarket',
    'gas_station',
    'parking',
  };

  /// Google types that make a result a sight even when it also has a
  /// [_nonSightTypes] type.
  static const _sightTypes = {
    'tourist_attraction',
    'museum',
    'park',
    'place_of_worship',
    'hindu_temple',
    'church',
    'mosque',
    'natural_feature',
    'zoo',
    'aquarium',
    'amusement_park',
  };

  /// Whether a Google result with [types] is food, lodging or a shop rather
  /// than a sight: it then needs an exactly equal name to match an OSM place
  /// ([DedupeKey.exactNameOnly]).
  static bool isNonSight(Iterable<String> types) =>
      types.any(_nonSightTypes.contains) && !types.any(_sightTypes.contains);

  /// Whether two OSM places are one place (see the class comment).
  static bool sameOsmPlaces(DedupeKey a, DedupeKey b) {
    final wikidata = a.wikidata;
    if (wikidata != null && wikidata.isNotEmpty && wikidata == b.wikidata) {
      return true;
    }
    final wikipedia = wikipediaKey(a.wikipedia);
    if (wikipedia != null && wikipedia == wikipediaKey(b.wikipedia)) {
      return true;
    }
    final d = distanceMeters(a.lat, a.lng, b.lat, b.lng);
    final limit = a.isArea || b.isArea ? sameNameAreaMeters : sameNameMeters;
    return d <= limit && namesMatch(a.names, b.names);
  }

  /// A comparable form of an OSM `wikipedia` value: "en:Mysore Palace",
  /// "en:Mysore_Palace" and its article URL are the same article.
  static String? wikipediaKey(String? wikipedia) {
    var v = wikipedia?.trim();
    if (v == null || v.isEmpty) return null;
    final uri = Uri.tryParse(v);
    if (uri != null &&
        uri.host.endsWith('wikipedia.org') &&
        uri.pathSegments.length >= 2 &&
        uri.pathSegments.first == 'wiki') {
      final lang = uri.host.split('.').first;
      v = '$lang:${uri.pathSegments.sublist(1).join('/')}';
    }
    return v.replaceAll('_', ' ').toLowerCase();
  }

  /// [osm] with what [google] adds: its rating and review count (when it has
  /// more reviews than a Google result merged earlier), open-now, price and
  /// hours, and its photo only when [osm] has none. [osm] keeps its id,
  /// names, coordinates, photo, credit and description. The route
  /// attribution is the union of both.
  static DiscoveredPlace mergeGoogleIntoOsm(
    DiscoveredPlace osm,
    DiscoveredPlace google,
  ) {
    final takeRating = google.rating != null &&
        (osm.rating == null ||
            (google.userRatingsTotal ?? 0) > (osm.userRatingsTotal ?? 0));
    final hasOwnPhoto = osm.imageUrl != null || osm.photoReference != null;
    // copyWith keeps a field that is passed as null.
    return osm.copyWith(
      rating: takeRating ? google.rating : null,
      userRatingsTotal: takeRating ? google.userRatingsTotal : null,
      openNow: osm.openNow ?? google.openNow,
      priceLevel: osm.priceLevel ?? google.priceLevel,
      openingHoursText: osm.openingHoursText ?? google.openingHoursText,
      photoReference: hasOwnPhoto ? null : google.photoReference,
      onRouteIndices: ({...osm.onRouteIndices, ...google.onRouteIndices}
            .toList()
          ..sort()),
      distanceFromRouteKm:
          math.min(osm.distanceFromRouteKm, google.distanceFromRouteKm),
    );
  }

  /// [places] without duplicates: of each group of entries for one place,
  /// the first (the most important, in the table's order) is kept.
  static List<T> dedupeOsm<T>(
    Iterable<T> places,
    DedupeKey Function(T place) keyOf,
  ) {
    final kept = <T>[];
    final keys = <DedupeKey>[];
    for (final place in places) {
      final key = keyOf(place);
      if (keys.any((k) => sameOsmPlaces(k, key))) continue;
      kept.add(place);
      keys.add(key);
    }
    return kept;
  }

  /// The [osm] places (deduplicated, with matching Google results merged
  /// in) followed by the [google] places that match none of them.
  static List<DiscoveredPlace> merge({
    required List<DiscoveredPlace> osm,
    required List<DiscoveredPlace> google,
  }) {
    final merged = dedupeOsm(osm, DedupeKey.of);
    final keys = [for (final o in merged) DedupeKey.of(o)];
    final unmatched = <DiscoveredPlace>[];
    for (final g in google) {
      final key = DedupeKey.of(g);
      final i = keys.indexWhere((k) => sameOsmAndGoogle(k, key));
      if (i < 0) {
        unmatched.add(g);
      } else {
        merged[i] = mergeGoogleIntoOsm(merged[i], g);
      }
    }
    return [...merged, ...unmatched];
  }
}
