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

  bool get isMustVisit =>
      (rating != null && rating! >= 4.0) &&
      (userRatingsTotal != null && userRatingsTotal! >= 500);

  /// "Local" = hidden gems: high-rated but few reviews, or unrated
  bool get isLocal =>
      (rating == null) ||
      (userRatingsTotal == null) ||
      (userRatingsTotal! < 500);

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
      case 'nature':
        return 'Nature & Waterfalls';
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
    );
  }

  Map<String, dynamic> toPromptJson() => {
        'name': name,
        'lat': lat,
        'lng': lng,
        'category': category,
        'rating': rating,
        'review_count': userRatingsTotal,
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
  });

  final List<RouteOption> routes;
  final List<DiscoveredPlace> places;
}
