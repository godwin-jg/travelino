import 'dart:math' as math;

import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/shared/models/photo_credit.dart';

class DiscoveredPlace {
  DiscoveredPlace({
    required this.placeId,
    required this.name,
    required this.lat,
    required this.lng,
    this.category,
    this.rating,
    this.userRatingsTotal,
    this.photoReference,
    required this.onRouteIndices,
    required this.distanceFromRouteKm,
    this.isSelected = false,
    this.openNow,
    this.priceLevel,
    this.openingHoursText,
    this.source = sourceGoogle,
    this.imageUrl,
    this.imageCredit,
    this.description,
    this.importance,
    this.sitelinks,
    this.wikipedia,
    this.kind,
    this.localName,
  });

  /// [source] of a Google Places (Nearby Search) result: the default.
  static const sourceGoogle = 'google';

  /// [source] of a place from Travelino's own tourist-places table, built
  /// from OpenStreetMap (ODbL) + Wikidata + Wikimedia Commons. Its
  /// [placeId] is the table's `osm:` id, which is never sent to Google (see
  /// `PlacesService.isGooglePlaceId`).
  static const sourceOsm = 'osm';

  final String placeId;

  /// Display name: the English name when the OSM row has one.
  final String name;
  final double lat;
  final double lng;
  final String? category;
  final double? rating;
  final int? userRatingsTotal;
  final String? photoReference;
  final List<int> onRouteIndices;
  final double distanceFromRouteKm;
  bool isSelected;
  final bool? openNow;
  final int? priceLevel;
  final List<String>? openingHoursText;

  /// [sourceGoogle] or [sourceOsm].
  final String source;

  /// A direct photo URL (a Wikimedia Commons thumbnail for OSM places): no
  /// key and no Google cost, so it is shown instead of [photoReference]
  /// whenever it is set. See [photoUrl].
  final String? imageUrl;

  /// Licence credit for [imageUrl], shown where the photo is large enough.
  final PhotoCredit? imageCredit;

  /// Short description (Wikidata, English) for OSM places.
  final String? description;

  /// Notability 0..1 computed at import (category, Wikipedia coverage,
  /// photo). OSM places only.
  final double? importance;

  /// Number of Wikipedia language editions covering the place (Wikidata
  /// sitelinks). OSM places only.
  final int? sitelinks;

  /// Wikipedia article as OSM tags it ("en:Mysore Palace") or a URL.
  final String? wikipedia;

  /// Finer OSM kind ("fort", "lake", "palace", ...) for display.
  final String? kind;

  /// The place's local-language name when it differs from [name] (an OSM
  /// row with an English name shows the English one as its title).
  final String? localName;

  bool get isOsm => source == sourceOsm;

  /// The one photo URL to show (and store on a stop) for this place:
  /// [imageUrl] when set, else the canonical key-less Place Photo URL for
  /// [photoReference] (one URL per photo, so it is billed once per device).
  /// Null when the place has no photo.
  String? get photoUrl {
    final direct = imageUrl?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final ref = photoReference;
    if (ref == null || ref.isEmpty) return null;
    return PlacePhotoUrls.build(ref, maxWidth: PlacePhotoUrls.large);
  }

  /// Credit to show with [photoUrl]: only for a Commons photo.
  PhotoCredit? get photoCredit {
    final direct = imageUrl?.trim();
    if (direct == null || direct.isEmpty) return null;
    return imageCredit ?? PhotoCredit.forCommonsImage(direct);
  }

  // ── Ranking ─────────────────────────────────────────────────
  //
  // Google places rank by rating and review volume. OSM places have
  // neither, so their notability (the import's importance, which is mostly
  // Wikipedia coverage, or that coverage alone when higher) stands in for
  // both, on scales that line up with Google's: an unknown sight (importance
  // ~0.1) ranks like ~30 reviews, a small article with a photo (~0.45) like
  // ~1k, the must-visit line (0.6, or 10 Wikipedias) like ~6k, Mysore
  // Palace (~0.86, 29 Wikipedias) like ~100k. Ratings span 4.0 .. 4.6.

  /// OSM: must-visit from this many Wikipedia editions...
  static const osmMustVisitSitelinks = 10;

  /// ...or this import-time importance.
  static const osmMustVisitImportance = 0.6;

  /// OSM: "local" (a hidden gem) while covered by at most this many
  /// Wikipedia editions.
  static const osmLocalMaxSitelinks = 2;

  /// Wikipedia editions that count as full notability (1.0).
  static const _sitelinksForFullNotability = 50;

  /// Notability 0..1 of an OSM place: the higher of its import-time
  /// [importance] and its log-scaled Wikipedia coverage.
  static double osmNotability({double? importance, int? sitelinks}) {
    final s = math.max(0, sitelinks ?? 0);
    final fromSitelinks =
        (math.log(1 + s) / math.log(1 + _sitelinksForFullNotability))
            .clamp(0.0, 1.0);
    final imp = (importance ?? 0).clamp(0.0, 1.0);
    return math.max(imp, fromSitelinks);
  }

  /// Rating an unrated OSM place ranks with: 4.0 .. 4.6 by notability.
  static double osmEquivalentRating(double notability) =>
      4.0 + 0.6 * notability.clamp(0.0, 1.0);

  /// Review count an OSM place ranks with: 10 .. ~400k by notability.
  static double osmEquivalentReviews(double notability) =>
      math.pow(10, 1 + 4.6 * notability.clamp(0.0, 1.0)).toDouble();

  /// See [osmNotability]. Null for Google places.
  double? get notability => isOsm
      ? osmNotability(importance: importance, sitelinks: sitelinks)
      : null;

  bool get _googleMustVisit =>
      (rating != null && rating! >= 4.0) &&
      (userRatingsTotal != null && userRatingsTotal! >= 500);

  /// Well-known: Google 4.0+ with 500+ reviews, or an OSM place on
  /// [osmMustVisitSitelinks]+ Wikipedias or with importance
  /// [osmMustVisitImportance]+ (an OSM place matched to a Google result
  /// qualifies either way).
  bool get isMustVisit =>
      _googleMustVisit ||
      (isOsm &&
          ((sitelinks ?? 0) >= osmMustVisitSitelinks ||
              (importance ?? 0) >= osmMustVisitImportance));

  /// "Local" = hidden gems: few reviews, or unrated.
  /// Threshold is tuned to keep Local mode useful even when Places results
  /// are popularity-biased toward mainstream venues.
  /// An OSM place is local when it is not must-visit, is on at most
  /// [osmLocalMaxSitelinks] Wikipedias, and has fewer than 250 Google
  /// reviews if it was matched to a Google result.
  bool get isLocal {
    if (!isOsm) {
      return (rating == null) ||
          (userRatingsTotal == null) ||
          (userRatingsTotal! < 250);
    }
    if (isMustVisit) return false;
    if ((sitelinks ?? 0) > osmLocalMaxSitelinks) return false;
    final reviews = userRatingsTotal;
    return reviews == null || reviews < 250;
  }

  /// Rating to rank with: Google's when known, else (OSM) the notability
  /// equivalent. 0 for an unrated Google place.
  double get rankingRating {
    final r = rating;
    if (r != null) return r;
    final n = notability;
    return n == null ? 0 : osmEquivalentRating(n);
  }

  /// Review volume to rank with: Google's count, or for an OSM place the
  /// notability equivalent when that is higher.
  double get rankingReviewCount {
    final reviews = (userRatingsTotal ?? 0).toDouble();
    final n = notability;
    return n == null ? reviews : math.max(reviews, osmEquivalentReviews(n));
  }

  /// Popularity score for sorting within categories (rating x reviews; OSM
  /// places use their notability equivalents).
  double get popularityScore => rankingRating * rankingReviewCount;

  String get displayCategory {
    switch (category) {
      case 'museum':
        return 'Museums';
      case 'park':
        return 'Parks & Gardens';
      case 'temple':
        return 'Temples & Worship';
      case 'landmark':
        return 'Heritage & Landmarks';
      case 'nature':
        return 'Nature & Scenic';
      case 'attraction':
        return 'Attractions';
      case 'poi':
        return 'Points of Interest';
      default:
        return 'Other Places';
    }
  }

  /// Everything not passed is kept, including the OSM fields. [rating],
  /// [userRatingsTotal] and [photoReference] are how a Google match is
  /// merged into an OSM place.
  DiscoveredPlace copyWith({
    bool? isSelected,
    List<int>? onRouteIndices,
    double? distanceFromRouteKm,
    bool? openNow,
    int? priceLevel,
    List<String>? openingHoursText,
    double? rating,
    int? userRatingsTotal,
    String? photoReference,
  }) {
    return DiscoveredPlace(
      placeId: placeId,
      name: name,
      lat: lat,
      lng: lng,
      category: category,
      rating: rating ?? this.rating,
      userRatingsTotal: userRatingsTotal ?? this.userRatingsTotal,
      photoReference: photoReference ?? this.photoReference,
      onRouteIndices: onRouteIndices ?? this.onRouteIndices,
      distanceFromRouteKm: distanceFromRouteKm ?? this.distanceFromRouteKm,
      isSelected: isSelected ?? this.isSelected,
      openNow: openNow ?? this.openNow,
      priceLevel: priceLevel ?? this.priceLevel,
      openingHoursText: openingHoursText ?? this.openingHoursText,
      source: source,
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

  /// Reads [toJson] output, including JSON written before the OSM fields
  /// existed (those places are Google places).
  factory DiscoveredPlace.fromJson(Map<String, dynamic> json) {
    return DiscoveredPlace(
      placeId: (json['placeId'] ?? json['place_id'] ?? '') as String,
      name: (json['name'] ?? '') as String,
      lat: ((json['lat'] ?? 0.0) as num).toDouble(),
      lng: ((json['lng'] ?? 0.0) as num).toDouble(),
      category: json['category'] as String?,
      rating: (json['rating'] as num?)?.toDouble(),
      userRatingsTotal:
          ((json['userRatingsTotal'] ?? json['review_count']) as num?)?.toInt(),
      photoReference: (json['photoReference'] ?? json['photo_reference']) as String?,
      onRouteIndices: (json['onRouteIndices'] as List<dynamic>?)
              ?.map((e) => (e as num).toInt())
              .toList() ??
          [],
      distanceFromRouteKm: (json['distanceFromRouteKm'] as num?)?.toDouble() ?? 0.0,
      isSelected: (json['isSelected'] as bool?) ?? false,
      openNow: json['openNow'] as bool?,
      priceLevel: (json['priceLevel'] as num?)?.toInt(),
      openingHoursText: (json['openingHoursText'] as List?)?.cast<String>(),
      source: json['source'] == sourceOsm ? sourceOsm : sourceGoogle,
      imageUrl: _optString(json['imageUrl'] ?? json['image_url']),
      imageCredit: PhotoCredit.fromJson(json['imageCredit'] ?? json['image_credit']),
      description: _optString(json['description']),
      importance: (json['importance'] as num?)?.toDouble(),
      sitelinks: (json['sitelinks'] as num?)?.toInt(),
      wikipedia: _optString(json['wikipedia']),
      kind: _optString(json['kind']),
      localName: _optString(json['localName'] ?? json['local_name']),
    );
  }

  /// The OSM fields are written only when set, so a Google place serializes
  /// exactly as before.
  Map<String, dynamic> toJson() => {
        'placeId': placeId,
        'name': name,
        'lat': lat,
        'lng': lng,
        'category': category,
        'rating': rating,
        'userRatingsTotal': userRatingsTotal,
        'photoReference': photoReference,
        'onRouteIndices': onRouteIndices,
        'distanceFromRouteKm': distanceFromRouteKm,
        'isSelected': isSelected,
        'openNow': openNow,
        'priceLevel': priceLevel,
        'openingHoursText': openingHoursText,
        if (isOsm) 'source': source,
        'imageUrl': ?imageUrl,
        if (imageCredit != null) 'imageCredit': imageCredit!.toJson(),
        'description': ?description,
        'importance': ?importance,
        'sitelinks': ?sitelinks,
        'wikipedia': ?wikipedia,
        'kind': ?kind,
        'localName': ?localName,
      };

  static String? _optString(Object? value) {
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }

  /// `place_id` lets the model echo the id on the timeline events that visit
  /// this place, so plan application can resolve them back to it even when
  /// the event title differs from [name]. OSM places pass their `osm:` id and
  /// have no rating or review count unless a Google result was merged in.
  Map<String, dynamic> toPromptJson() => {
        'place_id': placeId,
        'name': name,
        'lat': lat,
        'lng': lng,
        'category': category,
        'rating': rating,
        'review_count': userRatingsTotal,
        // Places from our OSM table have no Google rating; tell the model
        // how well known they are so it doesn't treat them as low priority.
        if (isOsm)
          'fame': isMustVisit
              ? 'must_visit'
              : (isLocal ? 'local' : 'notable'),
        if (openingHoursText != null) 'operating_hours': openingHoursText,
      };
}

class RouteOption {
  const RouteOption({
    required this.index,
    required this.polylinePoints,
    required this.distance,
    required this.duration,
    required this.summary,
    required this.distanceKm,
    required this.durationMinutes,
  });

  final int index;
  final List<LatLng> polylinePoints;
  final String distance;
  final String duration;
  final String summary;
  final double distanceKm;
  final int durationMinutes;

  factory RouteOption.fromJson(Map<String, dynamic> json) {
    return RouteOption(
      index: ((json['index'] ?? json['route_index'] ?? 0) as num).toInt(),
      polylinePoints: (json['polylinePoints'] as List<dynamic>?)
              ?.map((e) => LatLng(
                    ((e['lat'] ?? 0.0) as num).toDouble(),
                    ((e['lng'] ?? 0.0) as num).toDouble(),
                  ))
              .toList() ??
          [],
      distance: (json['distance'] ?? '') as String,
      duration: (json['duration'] ?? '') as String,
      summary: (json['summary'] ?? '') as String,
      distanceKm:
          ((json['distanceKm'] ?? json['distance_km'] ?? 0) as num).toDouble(),
      durationMinutes:
          ((json['durationMinutes'] ?? json['duration_minutes'] ?? 0) as num)
              .toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
        'index': index,
        'distance': distance,
        'duration': duration,
        'summary': summary,
        'distanceKm': distanceKm,
        'durationMinutes': durationMinutes,
      };

  Map<String, dynamic> toPromptJson() => {
        'route_index': index,
        'summary': summary,
        'distance': distance,
        'distance_km': distanceKm,
        'duration': duration,
        'duration_minutes': durationMinutes,
      };
}

class RouteDiscoveryResult {
  const RouteDiscoveryResult({
    required this.routes,
    required this.places,
    this.notice,
  });

  final List<RouteOption> routes;
  final List<DiscoveredPlace> places;

  /// User-facing note when the search was cut short, e.g. the daily
  /// place-search limit was reached part-way (the API proxy's message), so
  /// fewer places than usual came back. Null for a complete search. Only
  /// describes the run that produced it, so it is not serialized.
  final String? notice;

  factory RouteDiscoveryResult.fromJson(Map<String, dynamic> json) {
    return RouteDiscoveryResult(
      routes: (json['routes'] as List<dynamic>?)
              ?.map((e) => RouteOption.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      places: (json['places'] as List<dynamic>?)
              ?.map((e) => DiscoveredPlace.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
    );
  }

  Map<String, dynamic> toJson() => {
        'routes': routes.map((e) => e.toJson()).toList(),
        'places': places.map((e) => e.toJson()).toList(),
      };
}
