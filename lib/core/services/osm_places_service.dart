import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/ai/data/place_dedupe.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/shared/models/photo_credit.dart';

/// Travelino's own tourist-places table (`public.osm_places`, built from
/// OpenStreetMap + Wikidata + Wikimedia Commons by `tool/osm_import.py`),
/// read through two SECURITY INVOKER RPCs with the signed-in user's session:
///
///  - `osm_places_nearby(p_lat, p_lng, p_radius_m, p_categories, p_limit)`
///  - `osm_places_along_route(p_points, p_buffer_m, p_categories, p_limit)`
///
/// Discovery (route discovery, Explore, the trip map's nearby sheet) asks
/// this table first: it costs no Google call. Google Nearby Search is only
/// the fallback where the table is thin, which is also how places outside
/// the imported regions keep working.
///
/// Results are cached in memory per (cell, radius, categories, limit) and
/// (route points, buffer, categories, limit); concurrent identical calls
/// share one request, and failures are not cached.
class OsmPlacesService {
  OsmPlacesService({
    required OsmRpc rpc,
    DateTime Function()? clock,
    Duration timeout = const Duration(seconds: 10),
  })  : _rpc = rpc,
        _now = clock ?? DateTime.now,
        _timeout = timeout;

  final OsmRpc _rpc;
  final DateTime Function() _now;
  final Duration _timeout;

  static const nearbyFunction = 'osm_places_nearby';
  static const alongRouteFunction = 'osm_places_along_route';

  /// The RPCs clamp to these; the client does too, so cache keys match what
  /// was actually searched.
  static const maxNearbyRadiusMeters = 50000;
  static const maxLimit = 200;
  static const maxRoutePoints = 300;
  static const maxRouteBufferMeters = 30000;

  /// Nearby centres are snapped to this grid (~1.1 km) and searched from the
  /// snapped point, so every request inside one cell is the same request.
  /// Searches cover several kilometres, so the snap doesn't change results.
  static const cellDegrees = 0.01;

  static const _ttl = Duration(hours: 1);
  static const _maxCacheEntries = 100;

  final _cache = <String, _CacheEntry>{};
  final _inflight = <String, Future<List<OsmPlace>>>{};

  /// Rows within [radiusMeters] of ([lat], [lng]), most important first
  /// (then nearest). [categories]: only rows of these categories (null =
  /// every category; empty = nothing, without a request).
  Future<List<OsmPlace>> fetchNearby({
    required double lat,
    required double lng,
    required double radiusMeters,
    List<String>? categories,
    int limit = 60,
  }) async {
    final cats = _categoriesParam(categories);
    if (cats != null && cats.isEmpty) return const [];
    final cellLat = _snap(lat);
    final cellLng = _snap(lng);
    final radius = radiusMeters.round().clamp(1, maxNearbyRadiusMeters);
    final capped = limit.clamp(1, maxLimit);
    final key = 'nearby|$cellLat|$cellLng|$radius|${cats?.join(',') ?? '*'}|'
        '$capped';
    return _cached(
      key,
      () => _call(nearbyFunction, {
        'p_lat': cellLat,
        'p_lng': cellLng,
        'p_radius_m': radius,
        // Omitted, not null, so the function's default (every category)
        // applies.
        'p_categories': ?cats,
        'p_limit': capped,
      }),
    );
  }

  /// [fetchNearby] as [DiscoveredPlace]s (`placeId` = the `osm:` id,
  /// `distanceFromRouteKm` = distance from the centre).
  Future<List<DiscoveredPlace>> nearby({
    required double lat,
    required double lng,
    required double radiusMeters,
    List<String>? categories,
    int limit = 60,
  }) async {
    final rows = await fetchNearby(
      lat: lat,
      lng: lng,
      radiusMeters: radiusMeters,
      categories: categories,
      limit: limit,
    );
    return [for (final row in rows) row.toDiscoveredPlace()];
  }

  /// Rows within [bufferMeters] of any of [points] (a route sampled every
  /// few km, at most [maxRoutePoints]; extra points are dropped evenly),
  /// each once with its distance to the nearest point.
  Future<List<OsmPlace>> fetchAlongRoute({
    required List<LatLng> points,
    required double bufferMeters,
    List<String>? categories,
    int limit = 150,
  }) async {
    final cats = _categoriesParam(categories);
    if (points.isEmpty || (cats != null && cats.isEmpty)) return const [];
    final sampled = _thin(points, maxRoutePoints);
    final pointsParam = [
      for (final p in sampled) [_round5(p.latitude), _round5(p.longitude)],
    ];
    final buffer = bufferMeters.round().clamp(1, maxRouteBufferMeters);
    final capped = limit.clamp(1, maxLimit);
    final key = 'route|${pointsParam.map((p) => '${p[0]},${p[1]}').join(';')}|'
        '$buffer|${cats?.join(',') ?? '*'}|$capped';
    return _cached(
      key,
      () => _call(alongRouteFunction, {
        'p_points': pointsParam,
        'p_buffer_m': buffer,
        'p_categories': ?cats,
        'p_limit': capped,
      }),
    );
  }

  /// [fetchAlongRoute] as [DiscoveredPlace]s; `distanceFromRouteKm` is the
  /// distance to the nearest point (route discovery recomputes it against
  /// each route).
  Future<List<DiscoveredPlace>> alongRoute({
    required List<LatLng> points,
    required double bufferMeters,
    List<String>? categories,
    int limit = 150,
  }) async {
    final rows = await fetchAlongRoute(
      points: points,
      bufferMeters: bufferMeters,
      categories: categories,
      limit: limit,
    );
    return [for (final row in rows) row.toDiscoveredPlace()];
  }

  /// Drops every cached result (e.g. on sign-out).
  void clearCache() => _cache.clear();

  Future<List<OsmPlace>> _cached(
    String key,
    Future<List<OsmPlace>> Function() load,
  ) async {
    final hit = _cache[key];
    if (hit != null && _now().isBefore(hit.expiresAt)) return hit.rows;
    final inflight = _inflight[key];
    if (inflight != null) return inflight;
    final future = load();
    _inflight[key] = future;
    try {
      final rows = await future;
      _evictIfNeeded();
      _cache[key] = _CacheEntry(rows, _now().add(_ttl));
      return rows;
    } finally {
      _inflight.remove(key);
    }
  }

  Future<List<OsmPlace>> _call(
    String function,
    Map<String, dynamic> params,
  ) async {
    final Object? data;
    try {
      data = await _rpc(function, params).timeout(_timeout);
    } on TimeoutException catch (e) {
      throw OsmPlacesException('$function timed out', e);
    } catch (e) {
      throw OsmPlacesException('$function failed', e);
    }
    if (data == null) return const [];
    if (data is! List) {
      throw OsmPlacesException(
        '$function returned ${data.runtimeType}, expected rows',
      );
    }
    final rows = <OsmPlace>[];
    var skipped = 0;
    for (final raw in data) {
      final row = OsmPlace.fromRow(raw);
      if (row == null) {
        skipped++;
      } else {
        rows.add(row);
      }
    }
    if (skipped > 0) {
      debugPrint('[OsmPlaces] $function: skipped $skipped malformed rows');
    }
    return List.unmodifiable(rows);
  }

  void _evictIfNeeded() {
    if (_cache.length < _maxCacheEntries) return;
    final now = _now();
    _cache.removeWhere((_, e) => !now.isBefore(e.expiresAt));
    if (_cache.length >= _maxCacheEntries) {
      final oldest = _cache.keys.take(_cache.length ~/ 4).toList();
      oldest.forEach(_cache.remove);
    }
  }

  /// Sorted, de-duplicated, lower-case categories; null for every category.
  static List<String>? _categoriesParam(List<String>? categories) {
    if (categories == null) return null;
    final set = {
      for (final c in categories)
        if (c.trim().isNotEmpty) c.trim().toLowerCase(),
    };
    return set.toList()..sort();
  }

  static double _snap(double degrees) => (degrees / cellDegrees).round() /
      (1 / cellDegrees).round();

  static double _round5(double degrees) =>
      (degrees * 100000).round() / 100000;

  /// At most [max] of [points], evenly spread, first and last kept.
  static List<LatLng> _thin(List<LatLng> points, int max) {
    if (points.length <= max) return points;
    final step = (points.length - 1) / (max - 1);
    return [for (var i = 0; i < max; i++) points[(i * step).round()]];
  }
}

final osmPlacesServiceProvider = Provider<OsmPlacesService>((ref) {
  return OsmPlacesService(
    // Read lazily so building the service never needs Supabase initialized.
    rpc: (function, params) async =>
        await ref.read(supabaseClientProvider).rpc(function, params: params),
  );
});

/// Calls a Postgres function through PostgREST (`supabase.rpc`) and returns
/// its decoded JSON result (a list of rows for the OSM functions).
typedef OsmRpc = Future<Object?> Function(
  String function,
  Map<String, dynamic> params,
);

/// A call to the OSM places table failed (network, RPC error, timeout, an
/// unexpected response). Callers fall back to Google.
class OsmPlacesException implements Exception {
  const OsmPlacesException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() =>
      'OsmPlacesException: $message${cause == null ? '' : ' ($cause)'}';
}

class _CacheEntry {
  const _CacheEntry(this.rows, this.expiresAt);

  final List<OsmPlace> rows;
  final DateTime expiresAt;
}

// ---------------------------------------------------------------------------
// Rows
// ---------------------------------------------------------------------------

/// One row returned by the OSM RPCs.
@immutable
class OsmPlace {
  const OsmPlace({
    required this.id,
    required this.name,
    required this.lat,
    required this.lng,
    required this.category,
    this.nameEn,
    this.kind,
    this.sitelinks = 0,
    this.importance = 0,
    this.description,
    this.imageUrl,
    this.imagePageUrl,
    this.imageAuthor,
    this.imageLicense,
    this.imageLicenseUrl,
    this.wikipedia,
    this.wikidata,
    this.distanceMeters,
    this.routeIndex,
  });

  /// Every id in the table starts with this (`osm:n123`, `osm:w456`,
  /// `osm:r789`), which is what keeps it away from Google's APIs.
  static const idPrefix = 'osm:';

  final String id;

  /// The OSM `name` (often in the local language and script).
  final String name;

  /// The English name, when OSM or Wikidata has one.
  final String? nameEn;
  final double lat;
  final double lng;

  /// One of [OsmCategories.sightCategories].
  final String category;

  /// Finer OSM kind ("fort", "lake", "palace", ...).
  final String? kind;
  final int sitelinks;

  /// 0..1.
  final double importance;
  final String? description;

  /// Commons thumbnail (https).
  final String? imageUrl;
  final String? imagePageUrl;
  final String? imageAuthor;
  final String? imageLicense;
  final String? imageLicenseUrl;
  final String? wikipedia;
  final String? wikidata;

  /// From the search centre, or (along a route) from the nearest point.
  final double? distanceMeters;

  /// Along a route: index of the nearest point.
  final int? routeIndex;

  /// The title to show: the English name when there is one.
  String get displayName => nameEn ?? name;

  /// The local name, shown as a secondary line when it differs from
  /// [displayName].
  String? get localName {
    final en = nameEn;
    if (en == null) return null;
    return PlaceDedupe.normalizeName(en) == PlaceDedupe.normalizeName(name)
        ? null
        : name;
  }

  PhotoCredit? get imageCredit {
    final url = imageUrl;
    if (url == null) return null;
    return PhotoCredit(
      author: imageAuthor,
      license: imageLicense,
      licenseUrl: imageLicenseUrl,
      pageUrl: imagePageUrl ?? CommonsUrls.filePageFor(url),
    );
  }

  bool get isArea => PlaceDedupe.isAreaLike(category: category, kind: kind);

  DedupeKey get dedupeKey => DedupeKey(
        names: [displayName, ?localName],
        lat: lat,
        lng: lng,
        isArea: isArea,
        wikipedia: wikipedia,
        wikidata: wikidata,
      );

  /// Parses one RPC row leniently (numbers may arrive as strings, unknown
  /// keys are ignored). Null for a row without an id, a name or valid
  /// coordinates.
  static OsmPlace? fromRow(Object? raw) {
    if (raw is! Map) return null;
    var id = _str(raw['id']);
    final localName = _str(raw['name']);
    final nameEn = _str(raw['name_en']);
    final lat = _double(raw['lat']);
    final lng = _double(raw['lng']);
    if (id == null || (localName == null && nameEn == null)) return null;
    if (lat == null || lng == null || lat.abs() > 90 || lng.abs() > 180) {
      return null;
    }
    // The contract says every id is prefixed; make sure, since the prefix is
    // what keeps the id away from Google's APIs.
    if (!id.startsWith(idPrefix)) id = '$idPrefix$id';
    final description = _str(raw['description']);
    return OsmPlace(
      id: id,
      name: localName ?? nameEn!,
      nameEn: nameEn,
      lat: lat,
      lng: lng,
      category: OsmCategories.normalize(_str(raw['category'])),
      kind: _str(raw['kind'])?.toLowerCase(),
      sitelinks: (_double(raw['sitelinks']) ?? 0.0).round().clamp(0, 100000),
      importance: (_double(raw['importance']) ?? 0.0).clamp(0.0, 1.0),
      description: description == null || description.length <= 300
          ? description
          : '${description.substring(0, 297)}...',
      imageUrl: _url(raw['image_url'], httpsOnly: true),
      imagePageUrl: _url(raw['image_page_url']),
      imageAuthor: _str(raw['image_author']),
      imageLicense: _str(raw['image_license']),
      imageLicenseUrl: _url(raw['image_license_url']),
      wikipedia: _str(raw['wikipedia']),
      wikidata: _str(raw['wikidata']),
      distanceMeters: _double(raw['distance_m']),
      routeIndex: _double(raw['route_index'])?.round(),
    );
  }

  /// As a [DiscoveredPlace]: `placeId` = [id], `name` = [displayName],
  /// `category` = the discovery category (see
  /// [OsmCategories.discoveryCategory]), no rating.
  DiscoveredPlace toDiscoveredPlace({
    List<int> onRouteIndices = const [],
    double? distanceFromRouteKm,
  }) {
    return DiscoveredPlace(
      placeId: id,
      name: displayName,
      lat: lat,
      lng: lng,
      category: OsmCategories.discoveryCategory(category, kind),
      onRouteIndices: onRouteIndices,
      distanceFromRouteKm:
          distanceFromRouteKm ?? (distanceMeters ?? 0) / 1000,
      source: DiscoveredPlace.sourceOsm,
      imageUrl: imageUrl,
      imageCredit: imageCredit,
      description: description,
      importance: importance,
      sitelinks: sitelinks,
      wikipedia: wikipedia,
      kind: kind,
      localName: localName,
    );
  }

  /// A Nearby-Search-shaped map (`place_id`, `name`, `geometry.location`)
  /// with the OSM fields under the keys [OsmPlaceMaps] reads, for the lists
  /// that hold raw results (Explore, the trip map's nearby sheet).
  Map<String, dynamic> toPlaceMap() {
    final credit = imageCredit;
    return {
      'place_id': id,
      'name': displayName,
      'local_name': ?localName,
      'geometry': {
        'location': {'lat': lat, 'lng': lng},
      },
      OsmPlaceMaps.sourceKey: DiscoveredPlace.sourceOsm,
      'osm_category': category,
      'kind': ?kind,
      'sitelinks': sitelinks,
      'importance': importance,
      'description': ?description,
      'wikipedia': ?wikipedia,
      'image_url': ?imageUrl,
      if (credit != null) 'image_credit': credit.toJson(),
      'distance_m': ?distanceMeters,
    };
  }

  static String? _str(Object? value) {
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }

  static double? _double(Object? value) {
    if (value is num) return value.isFinite ? value.toDouble() : null;
    if (value is String) return double.tryParse(value.trim());
    return null;
  }

  static String? _url(Object? value, {bool httpsOnly = false}) {
    final text = _str(value);
    if (text == null) return null;
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.scheme == 'https') return text;
    if (!httpsOnly && uri.scheme == 'http') return text;
    return null;
  }
}

// ---------------------------------------------------------------------------
// Categories
// ---------------------------------------------------------------------------

/// Categories and kinds of rows in `public.osm_places`.
class OsmCategories {
  OsmCategories._();

  /// The table's categories, a subset of `AppConstants.categories` that the
  /// stops table accepts: it holds sights only, never food, fuel, lodging,
  /// parking or markets.
  static const sightCategories = {
    'temple',
    'mountain',
    'beach',
    'waterfall',
    'museum',
    'viewpoint',
    'park',
    'other',
  };

  // The import (tool/osm_import.py) always sets a kind and files many kinds
  // under a broad stop category: forts, palaces, monuments, lakes,
  // lighthouses and generic attractions are all 'viewpoint', zoos 'park',
  // aquariums 'museum'. So the kind decides what a place is; the category
  // only matters when the kind is unknown.

  /// Historic sites and landmarks.
  static const heritageKinds = {
    'fort',
    'castle',
    'palace',
    'monument',
    'memorial',
    'ruins',
    'archaeological_site',
    'lighthouse',
    'heritage',
    'tomb',
    'mausoleum',
    'city_gate',
    'citywalls',
    'stepwell',
    'manor',
    'battlefield',
    'observatory',
  };

  /// Natural and scenic sights.
  static const natureKinds = {
    'waterfall',
    'beach',
    'hot_spring',
    'cave',
    'cave_entrance',
    'peak',
    'mountain',
    'hill',
    'volcano',
    'lake',
    'reservoir',
    'viewpoint',
    'observation_tower',
    'island',
    'river',
    'dam',
    'valley',
    'glacier',
    'gorge',
    'spring',
    'forest',
    'bay',
    'cliff',
  };

  /// Places of worship.
  static const templeKinds = {
    'temple',
    'church',
    'mosque',
    'gurudwara',
    'synagogue',
    'shrine',
    'monastery',
    'dargah',
    'place_of_worship',
    'cathedral',
    'basilica',
    'chapel',
    'stupa',
    'pagoda',
  };

  /// Parks, gardens and protected areas.
  static const parkKinds = {
    'park',
    'garden',
    'national_park',
    'wildlife_sanctuary',
    'nature_reserve',
    'protected_area',
  };

  static const _museumKinds = {'museum', 'gallery'};

  /// Entertainment, as Google's zoo / aquarium / amusement park types are.
  static const _attractionKinds = {
    'zoo',
    'aquarium',
    'theme_park',
    'attraction',
  };

  /// A known sight category, else 'other'.
  static String normalize(String? category) {
    final c = category?.trim().toLowerCase();
    return c != null && sightCategories.contains(c) ? c : 'other';
  }

  /// The discovery category ([DiscoveredPlace.category]: temple, museum,
  /// park, landmark, nature or attraction) for a row, so OSM places group,
  /// rank and match vibes like Google ones. The kind decides; the category
  /// only when the kind is unknown.
  static String discoveryCategory(String category, String? kind) {
    if (kind != null) {
      if (heritageKinds.contains(kind)) return 'landmark';
      if (templeKinds.contains(kind)) return 'temple';
      if (_museumKinds.contains(kind)) return 'museum';
      if (_attractionKinds.contains(kind)) return 'attraction';
      if (parkKinds.contains(kind)) return 'park';
      if (natureKinds.contains(kind)) return 'nature';
    }
    switch (category) {
      case 'temple':
        return 'temple';
      case 'museum':
        return 'museum';
      case 'park':
        return 'park';
      case 'viewpoint':
      case 'beach':
      case 'waterfall':
      case 'mountain':
        return 'nature';
    }
    return 'attraction';
  }

  /// A `stops.category` value for a row.
  static String stopCategory(String category) => normalize(category);

  /// Explore's card and sheet label for a row.
  static String displayLabel(String category, String? kind) {
    switch (discoveryCategory(category, kind)) {
      case 'temple':
        return 'Temple';
      case 'museum':
        return 'Museum';
      case 'park':
        return 'Park';
      case 'landmark':
        return 'Heritage';
      case 'nature':
        return 'Nature';
      default:
        return 'Attraction';
    }
  }

  /// "archaeological_site" -> "Archaeological site". Null for none.
  static String? kindLabel(String? kind) {
    final k = kind?.trim().replaceAll('_', ' ');
    if (k == null || k.isEmpty) return null;
    return '${k[0].toUpperCase()}${k.substring(1)}';
  }
}

/// Which OSM rows one request wants: rows of [categories] or of [kinds].
@immutable
class OsmCategoryFilter {
  const OsmCategoryFilter({this.categories, this.kinds = const {}});

  /// Every row.
  static const all = OsmCategoryFilter();

  /// Categories to keep. Null with no [kinds]: every row.
  final Set<String>? categories;

  /// Rows of these kinds are kept too, whatever their category (a fort is
  /// filed under 'viewpoint').
  final Set<String> kinds;

  bool get isAll => categories == null && kinds.isEmpty;

  /// The RPC's `p_categories`, which matches a row's category OR kind, so
  /// both sets go in. Null = every row.
  List<String>? get rpcCategories =>
      isAll ? null : ({...?categories, ...kinds}.toList()..sort());

  /// A kind that is also a category name ('viewpoint') makes the RPC return
  /// that whole category as well; [accepts] drops the extra rows on the
  /// device, so more rows are fetched.
  bool get filtersOnDevice => kinds.any(
        (k) =>
            OsmCategories.sightCategories.contains(k) &&
            !(categories?.contains(k) ?? false),
      );

  bool accepts(OsmPlace place) =>
      isAll ||
      (categories?.contains(place.category) ?? false) ||
      kinds.contains(place.kind);

  /// The filter for a nearby-sheet category chip (one of
  /// `AppConstants.categories`; null = All). Null when the table has no rows
  /// of that category (food, fuel, lodging, parking, markets): those
  /// requests go straight to Google.
  static OsmCategoryFilter? forStopCategory(String? category) {
    if (category == null || category.isEmpty) return all;
    if (!OsmCategories.sightCategories.contains(category)) return null;
    return OsmCategoryFilter(categories: {category});
  }

  /// What each traveller vibe (trip preferences, Explore) wants from the
  /// table. The import files forts, palaces, lakes and generic attractions
  /// under 'viewpoint', so the vibes that care pick them by kind. A vibe
  /// without an entry (Foodie, Budget, Offbeat) has no specific rows: food
  /// isn't in the table, the others want anything.
  static const vibes = <String, OsmCategoryFilter>{
    'Spiritual': OsmCategoryFilter(categories: {'temple'}),
    // Peaks and caves are 'mountain'.
    'Adventure': OsmCategoryFilter(
      categories: {'mountain', 'waterfall'},
      kinds: {
        'national_park',
        'wildlife_sanctuary',
        'nature_reserve',
        'hot_spring',
      },
    ),
    // Real viewpoints only, not every 'viewpoint' row (forts...).
    'Scenic': OsmCategoryFilter(
      categories: {'beach', 'waterfall'},
      kinds: {
        'viewpoint',
        'observation_tower',
        'lake',
        'reservoir',
        'lighthouse',
        'island',
        'bay',
        'cliff',
      },
    ),
    'Heritage': OsmCategoryFilter(
      categories: {'museum'},
      kinds: OsmCategories.heritageKinds,
    ),
    'Nature': OsmCategoryFilter(
      categories: {'park', 'waterfall', 'mountain', 'beach'},
      kinds: {'lake', 'reservoir', 'hot_spring', 'island', 'forest'},
    ),
  };

  /// The rows a trip with [vibeTags] cares about: the union of its vibes'
  /// [vibes] filters, or [all] when none of them has one.
  static OsmCategoryFilter forVibes(Iterable<String> vibeTags) {
    final filters = [
      for (final tag in vibeTags) ?vibes[_vibeKey(tag)],
    ];
    if (filters.isEmpty) return all;
    return OsmCategoryFilter(
      categories: {for (final f in filters) ...?f.categories},
      kinds: {for (final f in filters) ...f.kinds},
    );
  }

  /// "spiritual" -> "Spiritual".
  static String _vibeKey(String tag) {
    final t = tag.trim().toLowerCase();
    return t.isEmpty ? t : '${t[0].toUpperCase()}${t.substring(1)}';
  }
}

// ---------------------------------------------------------------------------
// Nearby-shaped result maps (Explore, the trip map's nearby sheet)
// ---------------------------------------------------------------------------

/// Reads the OSM entries of a Nearby-shaped place list: [OsmPlace.toPlaceMap]
/// output, possibly with a Google match's rating and hours merged in (see
/// [mergePlaceMaps]). Google entries are left to the existing code.
class OsmPlaceMaps {
  OsmPlaceMaps._();

  static const sourceKey = 'source';

  static bool isOsm(Map<String, dynamic> place) =>
      place[sourceKey] == DiscoveredPlace.sourceOsm;

  static bool containsOsm(Iterable<Map<String, dynamic>> places) =>
      places.any(isOsm);

  static String? imageUrl(Map<String, dynamic> place) =>
      _str(place['image_url']);

  static PhotoCredit? imageCredit(Map<String, dynamic> place) {
    final url = imageUrl(place);
    if (url == null) return null;
    return PhotoCredit.fromJson(place['image_credit']) ??
        PhotoCredit.forCommonsImage(url);
  }

  static String? localName(Map<String, dynamic> place) =>
      _str(place['local_name']);

  static String? description(Map<String, dynamic> place) =>
      _str(place['description']);

  static String? wikipedia(Map<String, dynamic> place) =>
      _str(place['wikipedia']);

  static String? kind(Map<String, dynamic> place) => _str(place['kind']);

  static String osmCategory(Map<String, dynamic> place) =>
      OsmCategories.normalize(_str(place['osm_category']));

  /// A `stops.category` value for the entry.
  static String stopCategory(Map<String, dynamic> place) =>
      OsmCategories.stopCategory(osmCategory(place));

  static String displayLabel(Map<String, dynamic> place) =>
      OsmCategories.displayLabel(osmCategory(place), kind(place));

  static ({double lat, double lng})? location(Map<String, dynamic> place) {
    final geometry = place['geometry'];
    final loc = geometry is Map ? geometry['location'] : null;
    if (loc is! Map) return null;
    final lat = (loc['lat'] as num?)?.toDouble();
    final lng = (loc['lng'] as num?)?.toDouble();
    return lat == null || lng == null ? null : (lat: lat, lng: lng);
  }

  /// The entry as a [DiscoveredPlace] (with any merged Google rating,
  /// hours and photo).
  static DiscoveredPlace toDiscoveredPlace(
    Map<String, dynamic> place, {
    double distanceFromRouteKm = 0,
  }) {
    final loc = location(place);
    final photos = place['photos'];
    final firstPhoto = photos is List && photos.isNotEmpty ? photos.first : null;
    final hours = place['opening_hours'];
    final weekdayText = hours is Map ? hours['weekday_text'] : null;
    return DiscoveredPlace(
      placeId: _str(place['place_id']) ?? '',
      name: _str(place['name']) ?? 'Unknown',
      lat: loc?.lat ?? 0,
      lng: loc?.lng ?? 0,
      category:
          OsmCategories.discoveryCategory(osmCategory(place), kind(place)),
      rating: (place['rating'] as num?)?.toDouble(),
      userRatingsTotal: (place['user_ratings_total'] as num?)?.toInt(),
      photoReference:
          firstPhoto is Map ? _str(firstPhoto['photo_reference']) : null,
      onRouteIndices: const [],
      distanceFromRouteKm: distanceFromRouteKm,
      openNow: hours is Map ? hours['open_now'] as bool? : null,
      priceLevel: (place['price_level'] as num?)?.toInt(),
      openingHoursText: weekdayText is List
          ? [for (final line in weekdayText) line.toString()]
          : null,
      source: DiscoveredPlace.sourceOsm,
      imageUrl: imageUrl(place),
      imageCredit: imageCredit(place),
      description: description(place),
      importance: (place['importance'] as num?)?.toDouble(),
      sitelinks: (place['sitelinks'] as num?)?.toInt(),
      wikipedia: wikipedia(place),
      kind: kind(place),
      localName: localName(place),
    );
  }

  /// Popularity on [DiscoveredPlace.popularityScore]'s scale, for any entry
  /// (a Google one: rating x reviews).
  static double popularity(Map<String, dynamic> place) {
    if (isOsm(place)) return toDiscoveredPlace(place).popularityScore;
    final rating = (place['rating'] as num?)?.toDouble() ?? 0;
    final reviews = (place['user_ratings_total'] as num?)?.toDouble() ?? 0;
    return rating * reviews;
  }

  static DedupeKey? _dedupeKey(Map<String, dynamic> place) {
    final loc = location(place);
    if (loc == null) return null;
    final osm = isOsm(place);
    final types = place['types'];
    return DedupeKey(
      names: [?_str(place['name']), if (osm) ?localName(place)],
      lat: loc.lat,
      lng: loc.lng,
      isArea: osm &&
          PlaceDedupe.isAreaLike(
            category: osmCategory(place),
            kind: kind(place),
          ),
      wikipedia: osm ? wikipedia(place) : null,
      // A Google restaurant, hotel or shop matches only an equal name.
      exactNameOnly: !osm &&
          types is List &&
          PlaceDedupe.isNonSight([for (final t in types) t.toString()]),
    );
  }

  /// [osm] with a Google match merged in: its rating and review count (when
  /// it has more reviews than an earlier match), hours, price and address,
  /// and its photos only when the OSM row has no image.
  static Map<String, dynamic> _mergeGoogle(
    Map<String, dynamic> osm,
    Map<String, dynamic> google,
  ) {
    final out = Map<String, dynamic>.of(osm);
    final googleReviews = (google['user_ratings_total'] as num?)?.toInt() ?? 0;
    final ownReviews = (out['user_ratings_total'] as num?)?.toInt() ?? 0;
    if (google['rating'] != null &&
        (out['rating'] == null || googleReviews > ownReviews)) {
      out['rating'] = google['rating'];
      out['user_ratings_total'] = google['user_ratings_total'];
    }
    out['opening_hours'] ??= google['opening_hours'];
    out['price_level'] ??= google['price_level'];
    out['vicinity'] ??= google['vicinity'];
    if (imageUrl(out) == null) out['photos'] ??= google['photos'];
    out.removeWhere((_, v) => v == null);
    return out;
  }

  static String? _str(Object? value) {
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }
}

/// The [osm] entries (deduplicated, Google matches merged in, see
/// [PlaceDedupe]) and the [google] results that match none of them, most
/// popular first ([OsmPlaceMaps.popularity]; ties keep their order).
List<Map<String, dynamic>> mergePlaceMaps({
  required List<Map<String, dynamic>> osm,
  required List<Map<String, dynamic>> google,
}) {
  final merged = <Map<String, dynamic>>[];
  final keys = <DedupeKey>[];
  for (final o in osm) {
    final key = OsmPlaceMaps._dedupeKey(o);
    if (key == null) continue;
    if (keys.any((k) => PlaceDedupe.sameOsmPlaces(k, key))) continue;
    merged.add(o);
    keys.add(key);
  }
  final unmatched = <Map<String, dynamic>>[];
  for (final g in google) {
    final key = OsmPlaceMaps._dedupeKey(g);
    final i = key == null
        ? -1
        : keys.indexWhere((k) => PlaceDedupe.sameOsmAndGoogle(k, key));
    if (i < 0) {
      unmatched.add(g);
    } else {
      merged[i] = OsmPlaceMaps._mergeGoogle(merged[i], g);
    }
  }
  final all = [...merged, ...unmatched];
  final ranked = [
    for (var i = 0; i < all.length; i++)
      (index: i, place: all[i], score: OsmPlaceMaps.popularity(all[i])),
  ]..sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0 ? byScore : a.index.compareTo(b.index);
    });
  return [for (final e in ranked) e.place];
}

/// Explore and the trip map's nearby sheet skip Google Nearby Search for a
/// request once the OSM table has at least this many places for it.
const osmNearbyMinResults = 8;

/// OSM first, Google only where OSM is thin: the OSM rows [filter] accepts
/// within [radiusMeters] (at most [limit]); when there are fewer than
/// [minOsmResults], [searchGoogle] runs too and both are merged and
/// deduplicated ([mergePlaceMaps]).
///
/// [filter] null: the table has nothing for this request (food, fuel...),
/// so it is Google's alone. A failed OSM call counts as no OSM places. A
/// failed Google call is rethrown only when OSM found nothing either.
/// Without OSM places the Google list is returned untouched (its own
/// prominence order).
Future<List<Map<String, dynamic>>> osmFirstNearby({
  required OsmPlacesService? osm,
  required double lat,
  required double lng,
  required double radiusMeters,
  required OsmCategoryFilter? filter,
  required Future<List<Map<String, dynamic>>> Function() searchGoogle,
  int minOsmResults = osmNearbyMinResults,
  int limit = 60,
}) async {
  var osmPlaces = const <Map<String, dynamic>>[];
  if (osm != null && filter != null) {
    try {
      final rows = await osm.fetchNearby(
        lat: lat,
        lng: lng,
        radiusMeters: radiusMeters,
        categories: filter.rpcCategories,
        // The device drops some of the rows: fetch more of them.
        limit: filter.filtersOnDevice ? OsmPlacesService.maxLimit : limit,
      );
      final accepted = PlaceDedupe.dedupeOsm(
        rows.where(filter.accepts),
        (OsmPlace p) => p.dedupeKey,
      );
      osmPlaces = [for (final p in accepted.take(limit)) p.toPlaceMap()];
    } catch (e) {
      debugPrint('[OsmPlaces] nearby failed, using Google only: $e');
    }
  }
  if (osmPlaces.length >= minOsmResults) return osmPlaces;

  final List<Map<String, dynamic>> google;
  try {
    google = await searchGoogle();
  } catch (e) {
    if (osmPlaces.isEmpty) rethrow;
    debugPrint('[OsmPlaces] Google fallback failed, showing OSM only: $e');
    return osmPlaces;
  }
  if (osmPlaces.isEmpty) return google;
  return mergePlaceMaps(osm: osmPlaces, google: google);
}

// ---------------------------------------------------------------------------
// Links (no API calls, no cost)
// ---------------------------------------------------------------------------

class OsmLinks {
  OsmLinks._();

  static final _langPrefix = RegExp(r'^([a-z][a-z0-9-]{1,11}):(.+)$');

  /// The Wikipedia article for an OSM `wikipedia` value: "en:Mysore Palace"
  /// (OSM's tag format), a bare title (English), or an article URL. Null
  /// for none.
  static Uri? wikipediaUri(String? wikipedia) {
    final v = wikipedia?.trim();
    if (v == null || v.isEmpty) return null;
    final asUri = Uri.tryParse(v);
    if (asUri != null &&
        (asUri.scheme == 'https' || asUri.scheme == 'http') &&
        asUri.host.endsWith('wikipedia.org')) {
      return asUri.replace(scheme: 'https');
    }
    final match = _langPrefix.firstMatch(v);
    final lang = match?.group(1) ?? 'en';
    final title = (match?.group(2) ?? v).trim().replaceAll(' ', '_');
    if (title.isEmpty) return null;
    return Uri.https('$lang.wikipedia.org', '/wiki/$title');
  }

  /// A plain Google Maps link that drops a pin at the coordinates: a Maps
  /// URL, so it costs nothing (no Places API call).
  static Uri googleMapsUri({required double lat, required double lng}) =>
      Uri.https('www.google.com', '/maps/search/', {
        'api': '1',
        'query': '$lat,$lng',
      });
}
