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
    this.imageCreditName,
    this.imageCreditUrl,
    this.imageUnsplashUrl,
    this.currency,
    this.hubIsUserLocation = false,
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

  /// Unsplash photographer credited wherever [imageUrl] is shown, and the
  /// link to their profile (already carrying the referral UTM params).
  final String? imageCreditName;
  final String? imageCreditUrl;

  /// The Unsplash link for the credit (with referral UTM params).
  final String? imageUnsplashUrl;

  // --- Context, filled in by the provider (not the model from Gemini) ---

  /// The city this idea is for.
  final String cityName;
  final double cityLat;
  final double cityLng;

  /// Inferred from the city's country; may be null.
  final String? currency;

  /// Whether [cityLat]/[cityLng] are the user's own (rounded) position rather
  /// than a geocoded destination — e.g. Explore's "Plan a day" around the
  /// current city. Such a point must never reach a shared, public row.
  /// Device-local: never serialized into the shared teaser pool.
  final bool hubIsUserLocation;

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
      imageCreditName: imageCreditName,
      imageCreditUrl: imageCreditUrl,
      imageUnsplashUrl: imageUnsplashUrl,
      currency: currency ?? this.currency,
      hubIsUserLocation: hubIsUserLocation,
    );
  }

  PlanTeaser copyWith({
    String? imageUrl,
    String? imageCreditName,
    String? imageCreditUrl,
    String? imageUnsplashUrl,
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
      imageCreditName: imageCreditName ?? this.imageCreditName,
      imageCreditUrl: imageCreditUrl ?? this.imageCreditUrl,
      imageUnsplashUrl: imageUnsplashUrl ?? this.imageUnsplashUrl,
      currency: currency,
      hubIsUserLocation: hubIsUserLocation,
    );
  }

  /// Parses one item of the shared `city_teasers` pool. Other clients write
  /// that pool, so nothing here hard-casts: a wrong type falls back to a
  /// default instead of throwing.
  factory PlanTeaser.fromJson(Map<String, dynamic> json) {
    return PlanTeaser(
      title: (json['title'] ?? '').toString(),
      emoji: (json['emoji'] ?? '✨').toString(),
      summary: (json['summary'] ?? '').toString(),
      vibeTags: _asList(json['vibe_tags']).map((e) => e.toString()).toList(),
      highlights: _asList(json['highlights'])
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      durationDays: _asInt(json['duration_days']) ?? 2,
      cityName: (json['city_name'] ?? '').toString(),
      cityLat: _asDouble(json['city_lat']) ?? 0,
      cityLng: _asDouble(json['city_lng']) ?? 0,
      vibeCategory: (json['vibe_category'] ?? 'general').toString(),
      imageUrl: _asText(json['image_url']),
      imageCreditName: _asText(json['image_credit_name']),
      // The shared pool is written by other clients: only Unsplash links
      // are ever opened from the credit.
      imageCreditUrl: _unsplashLink(json['image_credit_url']),
      imageUnsplashUrl: _unsplashLink(json['image_unsplash_url']),
      currency: _asText(json['currency']),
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
        if (imageCreditName != null) 'image_credit_name': imageCreditName,
        if (imageCreditUrl != null) 'image_credit_url': imageCreditUrl,
        if (imageUnsplashUrl != null) 'image_unsplash_url': imageUnsplashUrl,
        'currency': currency,
      };

  static String? _asText(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  /// [value] when it is an https link on unsplash.com, else null.
  static String? _unsplashLink(Object? value) {
    final url = _asText(value);
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https') return null;
    final host = uri.host.toLowerCase();
    return host == 'unsplash.com' || host.endsWith('.unsplash.com')
        ? url
        : null;
  }

  static List<Object?> _asList(Object? value) =>
      value is List ? value : const [];

  static double? _asDouble(Object? value) {
    final n = value is num ? value : num.tryParse(value?.toString() ?? '');
    if (n == null || n.isNaN || n.isInfinite) return null;
    return n.toDouble();
  }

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
        imageCreditName,
        imageCreditUrl,
        imageUnsplashUrl,
        cityName,
        cityLat,
        cityLng,
        currency,
        hubIsUserLocation,
      ];
}
