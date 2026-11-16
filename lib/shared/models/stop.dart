import 'package:equatable/equatable.dart';
import 'package:travelino/core/services/app_image_cache.dart';

class Stop extends Equatable {
  const Stop({
    required this.id,
    required this.tripId,
    this.placeId,
    required this.name,
    required this.lat,
    required this.lng,
    this.category,
    required this.entryFee,
    this.estimatedDurationMinutes,
    required this.vibeTags,
    required this.isHiddenGem,
    required this.isSelected,
    required this.orderIndex,
    this.reviewCount,
    this.averageRating,
    this.openingHours,
    required this.photoUrls,
    this.estimatedArrival,
    required this.createdAt,
    required this.updatedAt,
    this.isFavorite = false,
  });

  final String id;
  final String tripId;
  final String? placeId;
  final String name;
  final double lat;
  final double lng;
  final String? category;
  final double entryFee;
  final int? estimatedDurationMinutes;
  final List<String> vibeTags;
  final bool isHiddenGem;
  final bool isSelected;
  final int orderIndex;
  final int? reviewCount;
  final double? averageRating;
  final Map<String, dynamic>? openingHours;
  final List<String> photoUrls;
  final DateTime? estimatedArrival;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isFavorite;

  factory Stop.fromJson(Map<String, dynamic> json) {
    return Stop(
      id: json['id'] as String,
      tripId: json['trip_id'] as String,
      placeId: json['place_id'] as String?,
      name: json['name'] as String,
      lat: (json['lat'] as num).toDouble(),
      lng: (json['lng'] as num).toDouble(),
      category: json['category'] as String?,
      entryFee: (json['entry_fee'] as num?)?.toDouble() ?? 0.0,
      estimatedDurationMinutes: json['estimated_duration_minutes'] as int?,
      vibeTags:
          (json['vibe_tags'] as List<dynamic>?)?.map((e) => e as String).toList() ?? [],
      isHiddenGem: json['is_hidden_gem'] as bool? ?? false,
      isSelected: json['is_selected'] as bool? ?? false,
      orderIndex: json['order_index'] as int? ?? 0,
      reviewCount: json['review_count'] as int?,
      averageRating: (json['average_rating'] as num?)?.toDouble(),
      openingHours: json['opening_hours'] as Map<String, dynamic>?,
      // Canonical (key-less, one width) so legacy rows share the cache entry
      // of freshly built URLs for the same photo.
      photoUrls: (json['photo_urls'] as List<dynamic>?)
              ?.map((e) => PlacePhotoUrls.canonicalize(e as String))
              .toList() ??
          [],
      estimatedArrival: json['estimated_arrival'] != null
          ? DateTime.parse(json['estimated_arrival'] as String).toLocal()
          : null,
      createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
      updatedAt: DateTime.parse(json['updated_at'] as String).toLocal(),
      isFavorite: json['is_favorite'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'trip_id': tripId,
      'place_id': placeId,
      'name': name,
      'lat': lat,
      'lng': lng,
      'category': category,
      'entry_fee': entryFee,
      'estimated_duration_minutes': estimatedDurationMinutes,
      'vibe_tags': vibeTags,
      'is_hidden_gem': isHiddenGem,
      'is_selected': isSelected,
      'order_index': orderIndex,
      'review_count': reviewCount,
      'average_rating': averageRating,
      'opening_hours': openingHours,
      'photo_urls': photoUrls,
      'estimated_arrival': estimatedArrival?.toUtc().toIso8601String(),
      'created_at': createdAt.toUtc().toIso8601String(),
      'updated_at': updatedAt.toUtc().toIso8601String(),
      'is_favorite': isFavorite,
    };
  }

  Stop copyWith({
    String? id,
    String? tripId,
    String? placeId,
    String? name,
    double? lat,
    double? lng,
    String? category,
    double? entryFee,
    int? estimatedDurationMinutes,
    List<String>? vibeTags,
    bool? isHiddenGem,
    bool? isSelected,
    int? orderIndex,
    int? reviewCount,
    double? averageRating,
    Map<String, dynamic>? openingHours,
    List<String>? photoUrls,
    DateTime? estimatedArrival,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? isFavorite,
  }) {
    return Stop(
      id: id ?? this.id,
      tripId: tripId ?? this.tripId,
      placeId: placeId ?? this.placeId,
      name: name ?? this.name,
      lat: lat ?? this.lat,
      lng: lng ?? this.lng,
      category: category ?? this.category,
      entryFee: entryFee ?? this.entryFee,
      estimatedDurationMinutes: estimatedDurationMinutes ?? this.estimatedDurationMinutes,
      vibeTags: vibeTags ?? this.vibeTags,
      isHiddenGem: isHiddenGem ?? this.isHiddenGem,
      isSelected: isSelected ?? this.isSelected,
      orderIndex: orderIndex ?? this.orderIndex,
      reviewCount: reviewCount ?? this.reviewCount,
      averageRating: averageRating ?? this.averageRating,
      openingHours: openingHours ?? this.openingHours,
      photoUrls: photoUrls ?? this.photoUrls,
      estimatedArrival: estimatedArrival ?? this.estimatedArrival,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isFavorite: isFavorite ?? this.isFavorite,
    );
  }

  @override
  List<Object?> get props => [
        id,
        tripId,
        placeId,
        name,
        lat,
        lng,
        category,
        entryFee,
        estimatedDurationMinutes,
        vibeTags,
        isHiddenGem,
        isSelected,
        orderIndex,
        reviewCount,
        averageRating,
        openingHours,
        photoUrls,
        estimatedArrival,
        createdAt,
        updatedAt,
        isFavorite,
      ];
}
