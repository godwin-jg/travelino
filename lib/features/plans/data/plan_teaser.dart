import 'package:equatable/equatable.dart';

/// A lightweight, on-demand "trip idea" for the user's current city, generated
/// cheaply by Gemini (title + emoji + vibe tags + 1-line summary). It carries
/// no itinerary — the full plan is generated only when the user taps "Let's
/// Go!" (see the auto-pilot orchestrator). Cached per city/day.
class PlanTeaser extends Equatable {
  const PlanTeaser({
    required this.title,
    required this.emoji,
    required this.summary,
    required this.vibeTags,
    required this.durationDays,
    required this.cityName,
    required this.cityLat,
    required this.cityLng,
    required this.vibeCategory,
    this.highlights = const [],
    this.imageUrl,
    this.currency,
  });

  /// Catchy headline, e.g. "Classic Paris: 3 Days of Romance".
  final String title;

  /// A single leading emoji for the card, e.g. "🥐".
  final String emoji;

  /// One-line description.
  final String summary;

  /// 2-3 specific, iconic draws of the destination (landmarks, dishes,
  /// experiences) shown on the card so the idea names real places.
  final List<String> highlights;

  /// 4-6 vibe tags, e.g. ['romance', 'art', 'food'].
  final List<String> vibeTags;

  /// Suggested trip length (1-4).
  final int durationDays;

  /// The generalized vibe category (e.g. food, nature, culture).
  final String vibeCategory;

  /// Dynamic image URL from Unsplash.
  final String? imageUrl;

  // --- Context, filled in by the provider (not the model from Gemini) ---

  /// The city this idea is for.
  final String cityName;
  final double cityLat;
  final double cityLng;

  /// Inferred from the city's country; may be null.
  final String? currency;

  /// Parses one item from the Gemini teaser JSON array. The model's
  /// `destination` seeds [cityName]; its coordinates/currency are resolved and
  /// layered on afterwards via [withContext].
  factory PlanTeaser.fromGemini(Map<String, dynamic> json) {
    return PlanTeaser(
      title: (json['title'] ?? '').toString(),
      emoji: (json['emoji'] ?? '✨').toString(),
      summary: (json['summary'] ?? '').toString(),
      vibeTags: (json['vibe_tags'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      highlights: (json['highlights'] as List<dynamic>? ?? const [])
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      durationDays: _asInt(json['duration_days']) ?? 2,
      cityName: (json['destination'] ?? '').toString().trim(),
      cityLat: 0,
      cityLng: 0,
      vibeCategory: (json['vibe_category'] ?? 'general').toString().toLowerCase(),
      imageUrl: null,
    );
  }

  PlanTeaser withContext({
    required String cityName,
    required double cityLat,
    required double cityLng,
    String? currency,
    String? imageUrl,
  }) {
    return PlanTeaser(
      title: title,
      emoji: emoji,
      summary: summary,
      vibeTags: vibeTags,
      highlights: highlights,
      durationDays: durationDays,
      cityName: cityName,
      cityLat: cityLat,
      cityLng: cityLng,
      vibeCategory: vibeCategory,
      imageUrl: imageUrl ?? this.imageUrl,
      currency: currency ?? this.currency,
    );
  }

  PlanTeaser copyWith({
    String? imageUrl,
  }) {
    return PlanTeaser(
      title: title,
      emoji: emoji,
      summary: summary,
      vibeTags: vibeTags,
      highlights: highlights,
      durationDays: durationDays,
      cityName: cityName,
      cityLat: cityLat,
      cityLng: cityLng,
      vibeCategory: vibeCategory,
      imageUrl: imageUrl ?? this.imageUrl,
      currency: currency,
    );
  }

  factory PlanTeaser.fromJson(Map<String, dynamic> json) {
    return PlanTeaser(
      title: (json['title'] ?? '').toString(),
      emoji: (json['emoji'] ?? '✨').toString(),
      summary: (json['summary'] ?? '').toString(),
      vibeTags: (json['vibe_tags'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      highlights: (json['highlights'] as List<dynamic>? ?? const [])
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      durationDays: _asInt(json['duration_days']) ?? 2,
      cityName: (json['city_name'] ?? '').toString(),
      cityLat: (json['city_lat'] as num?)?.toDouble() ?? 0,
      cityLng: (json['city_lng'] as num?)?.toDouble() ?? 0,
      vibeCategory: (json['vibe_category'] ?? 'general').toString(),
      imageUrl: json['image_url'] as String?,
      currency: json['currency'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'title': title,
        'emoji': emoji,
        'summary': summary,
        'vibe_tags': vibeTags,
        'highlights': highlights,
        'duration_days': durationDays,
        'city_name': cityName,
        'city_lat': cityLat,
        'city_lng': cityLng,
        'vibe_category': vibeCategory,
        'image_url': imageUrl,
        'currency': currency,
      };

  static int? _asInt(Object? value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  @override
  List<Object?> get props => [
        title,
        emoji,
        summary,
        vibeTags,
        highlights,
        durationDays,
        vibeCategory,
        imageUrl,
        cityName,
        cityLat,
        cityLng,
        currency,
      ];
}
