import 'package:google_maps_flutter/google_maps_flutter.dart';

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
  });

  final String placeId;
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

  bool get isMustVisit =>
      (rating != null && rating! >= 4.0) &&
      (userRatingsTotal != null && userRatingsTotal! >= 500);

  /// "Local" = hidden gems: few reviews, or unrated.
  /// Threshold is tuned to keep Local mode useful even when Places results
  /// are popularity-biased toward mainstream venues.
  bool get isLocal =>
      (rating == null) ||
      (userRatingsTotal == null) ||
      (userRatingsTotal! < 250);

  /// Popularity score for sorting within categories
  double get popularityScore =>
      (rating ?? 0) * (userRatingsTotal ?? 0).toDouble();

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

  DiscoveredPlace copyWith({
    bool? isSelected,
    List<int>? onRouteIndices,
    double? distanceFromRouteKm,
    bool? openNow,
    int? priceLevel,
    List<String>? openingHoursText,
  }) {
    return DiscoveredPlace(
      placeId: placeId,
      name: name,
      lat: lat,
      lng: lng,
      category: category,
      rating: rating,
      userRatingsTotal: userRatingsTotal,
      photoReference: photoReference,
      onRouteIndices: onRouteIndices ?? this.onRouteIndices,
      distanceFromRouteKm: distanceFromRouteKm ?? this.distanceFromRouteKm,
      isSelected: isSelected ?? this.isSelected,
      openNow: openNow ?? this.openNow,
      priceLevel: priceLevel ?? this.priceLevel,
      openingHoursText: openingHoursText ?? this.openingHoursText,
    );
  }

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
    );
  }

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
      };

  /// `place_id` lets the model echo the id on the timeline events that visit
  /// this place, so plan application can resolve them back to it even when
  /// the event title differs from [name].
  Map<String, dynamic> toPromptJson() => {
        'place_id': placeId,
        'name': name,
        'lat': lat,
        'lng': lng,
        'category': category,
        'rating': rating,
        'review_count': userRatingsTotal,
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
