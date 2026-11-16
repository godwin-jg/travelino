import 'dart:math';

import 'package:equatable/equatable.dart';

import 'package:travelino/core/services/app_image_cache.dart';

/// A curated, pre-built tourist plan surfaced on the home screen. Carries a
/// cached AI itinerary (same shape as `Trip.aiItinerary`) that users can adopt
/// into their own trip. Mirrors the `plan_templates` table.
class PlanTemplate extends Equatable {
  const PlanTemplate({
    required this.id,
    required this.title,
    this.summary,
    required this.hubName,
    required this.hubLat,
    required this.hubLng,
    this.region,
    required this.startLocationName,
    required this.startLat,
    required this.startLng,
    required this.endLocationName,
    required this.endLat,
    required this.endLng,
    this.durationDays,
    this.distanceKm,
    this.currency,
    required this.tags,
    this.coverImageUrl,
    this.aiItinerary,
    required this.stops,
    required this.source,
    required this.status,
    required this.adoptionCount,
    required this.completionCount,
    this.authorId,
    this.authorName,
    this.authorAvatarUrl,
    this.ratingAvg,
    this.ratingCount = 0,
    this.saveCount = 0,
    this.reviewCount = 0,
  });

  final String id;
  final String title;
  final String? summary;
  final String hubName;
  final double hubLat;
  final double hubLng;
  final String? region;
  final String startLocationName;
  final double startLat;
  final double startLng;
  final String endLocationName;
  final double endLat;
  final double endLng;
  final int? durationDays;
  final double? distanceKm;
  final String? currency;
  final List<String> tags;
  final String? coverImageUrl;

  /// Cached AI itinerary — identical shape to `Trip.aiItinerary`.
  final Map<String, dynamic>? aiItinerary;

  /// Enriched anchor stops `[{name,lat,lng,place_id,photo_url,category}]`.
  final List<Map<String, dynamic>> stops;

  final String source; // editorial | ai_generated | community
  final String status; // draft | published | flagged | rejected
  final int adoptionCount;
  final int completionCount;

  /// Author of a `community` plan (profiles.id); null for editorial/AI plans.
  final String? authorId;

  /// Author identity, joined from `profiles` by the discovery RPC. Null on
  /// surfaces that don't join it (e.g. the nearby carousel).
  final String? authorName;
  final String? authorAvatarUrl;

  /// Social signals (maintained by triggers). [ratingAvg] is null until rated.
  final double? ratingAvg;
  final int ratingCount;
  final int saveCount;
  final int reviewCount;

  /// Great-circle distance in km from [lat]/[lng] to this plan's hub, for
  /// display on cards. Null when no user location is available.
  int? distanceKmFrom(double? lat, double? lng) {
    if (lat == null || lng == null) return null;
    const r = 6371.0;
    final dLat = (hubLat - lat) * pi / 180;
    final dLng = (hubLng - lng) * pi / 180;
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat * pi / 180) *
            cos(hubLat * pi / 180) *
            sin(dLng / 2) *
            sin(dLng / 2);
    return (r * 2 * atan2(sqrt(a), sqrt(1 - a))).round();
  }

  factory PlanTemplate.fromJson(Map<String, dynamic> json) {
    return PlanTemplate(
      id: json['id'] as String,
      title: json['title'] as String,
      summary: json['summary'] as String?,
      hubName: json['hub_name'] as String,
      hubLat: (json['hub_lat'] as num).toDouble(),
      hubLng: (json['hub_lng'] as num).toDouble(),
      region: json['region'] as String?,
      startLocationName: json['start_location_name'] as String,
      startLat: (json['start_lat'] as num).toDouble(),
      startLng: (json['start_lng'] as num).toDouble(),
      endLocationName: json['end_location_name'] as String,
      endLat: (json['end_lat'] as num).toDouble(),
      endLng: (json['end_lng'] as num).toDouble(),
      durationDays: json['duration_days'] as int?,
      distanceKm: (json['distance_km'] as num?)?.toDouble(),
      currency: json['currency'] as String?,
      tags: (json['tags'] as List<dynamic>?)?.map((e) => e as String).toList() ??
          const [],
      coverImageUrl: _photoUrl(json['cover_image_url']),
      aiItinerary: json['ai_itinerary'] as Map<String, dynamic>?,
      stops: (json['stops'] as List<dynamic>?)
              ?.map((e) => _stop(
                  (e as Map).map((k, v) => MapEntry(k.toString(), v))))
              .toList() ??
          const [],
      source: json['source'] as String? ?? 'editorial',
      status: json['status'] as String? ?? 'published',
      adoptionCount: json['adoption_count'] as int? ?? 0,
      completionCount: json['completion_count'] as int? ?? 0,
      authorId: json['author_id'] as String?,
      authorName: json['author_name'] as String?,
      authorAvatarUrl: json['author_avatar'] as String?,
      ratingAvg: (json['rating_avg'] as num?)?.toDouble(),
      ratingCount: json['rating_count'] as int? ?? 0,
      saveCount: json['save_count'] as int? ?? 0,
      reviewCount: json['review_count'] as int? ?? 0,
    );
  }

  /// A stored Place Photo URL in canonical form (key-less, one width), so
  /// community/seed plans share cache entries with stop photos. Older rows
  /// may carry `&key=` or `maxwidth=400/1024`.
  static String? _photoUrl(Object? raw) {
    final url = raw?.toString().trim();
    if (url == null || url.isEmpty) return null;
    return PlacePhotoUrls.canonicalize(url);
  }

  static Map<String, dynamic> _stop(Map<String, dynamic> stop) {
    if (stop.containsKey('photo_url')) {
      stop['photo_url'] = _photoUrl(stop['photo_url']);
    }
    return stop;
  }

  @override
  List<Object?> get props => [
        id,
        title,
        summary,
        hubName,
        hubLat,
        hubLng,
        region,
        startLocationName,
        startLat,
        startLng,
        endLocationName,
        endLat,
        endLng,
        durationDays,
        distanceKm,
        currency,
        tags,
        coverImageUrl,
        aiItinerary,
        stops,
        source,
        status,
        adoptionCount,
        completionCount,
        authorId,
        authorName,
        authorAvatarUrl,
        ratingAvg,
        ratingCount,
        saveCount,
        reviewCount,
      ];
}
