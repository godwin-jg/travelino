import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';

/// Promotes an auto-pilot-generated plan into the shared `plan_templates` table
/// (Tier 0), so the next person in that city sees it under "Trending near you".
///
/// Deduped by `{citySlug}:{themeBucket}` via the `promote_plan_template` RPC:
/// repeated generations for the same city+theme converge on one row and bump its
/// popularity instead of piling up. Best-effort — failures return null and must
/// never block the user from reaching their trip.
class PlanPromotionService {
  PlanPromotionService(this._ref);

  final Ref _ref;

  /// Fixed theme buckets keyed by substrings found in free-form vibe tags.
  /// First match wins; order matters (more specific first).
  static const _themeKeywords = <String, List<String>>{
    'food': ['food', 'foodie', 'culinary', 'cuisine', 'street-food', 'wine', 'coffee'],
    'nightlife': ['nightlife', 'night', 'party', 'bar', 'club'],
    'nature': ['nature', 'scenic', 'outdoor', 'hike', 'hiking', 'mountain', 'beach', 'wildlife', 'park'],
    'adventure': ['adventure', 'thrill', 'sport', 'water-sports', 'trek'],
    'history': ['history', 'historic', 'heritage', 'ancient', 'unesco', 'fort', 'palace'],
    'spiritual': ['spiritual', 'temple', 'pilgrimage', 'sacred', 'wellness', 'yoga'],
    'family': ['family', 'kids', 'family-friendly', 'theme-park'],
    'shopping': ['shopping', 'market', 'bazaar', 'mall'],
    'relaxation': ['relax', 'relaxation', 'leisure', 'spa', 'slow'],
    'culture': ['culture', 'art', 'museum', 'architecture', 'music'],
  };

  Future<String?> promoteFromGeneration({
    required PlanTeaser teaser,
    required Map<String, dynamic> itinerary,
    required List<DiscoveredPlace> places,
  }) async {
    try {
      final client = _ref.read(supabaseClientProvider);
      final placesService = _ref.read(placesServiceProvider);

      final bucket = _themeBucket(teaser.vibeTags);
      final dedupKey = '${_slug(teaser.cityName)}:$bucket';

      // Enriched anchor stops, same shape Phase 1 expects on adopt.
      final stops = places
          .map((p) => {
                'name': p.name,
                'lat': p.lat,
                'lng': p.lng,
                'place_id': p.placeId,
                'category': p.category,
                if (p.photoReference != null)
                  'photo_url': placesService.getPlacePhotoUrl(
                    photoReference: p.photoReference!,
                    maxWidth: 800,
                  ),
              })
          .toList();

      // Cover = first place that has a photo.
      String? cover;
      for (final p in places) {
        if (p.photoReference != null) {
          cover = placesService.getPlacePhotoUrl(
            photoReference: p.photoReference!,
            maxWidth: 800,
          );
          break;
        }
      }

      final distanceKm =
          (itinerary['total_distance_km'] as num?)?.toDouble() ?? 0;

      final id = await client.rpc('promote_plan_template', params: {
        'p_title': teaser.title,
        'p_summary': teaser.summary,
        'p_hub_name': teaser.cityName,
        'p_hub_lat': teaser.cityLat,
        'p_hub_lng': teaser.cityLng,
        'p_region': null,
        'p_start_location_name': teaser.cityName,
        'p_start_lat': teaser.cityLat,
        'p_start_lng': teaser.cityLng,
        'p_end_location_name': teaser.cityName,
        'p_end_lat': teaser.cityLat,
        'p_end_lng': teaser.cityLng,
        'p_duration_days': teaser.durationDays,
        'p_distance_km': distanceKm,
        'p_currency': teaser.currency,
        'p_tags': teaser.vibeTags,
        'p_cover_image_url': cover,
        'p_ai_itinerary': itinerary,
        'p_stops': stops,
        'p_dedup_key': dedupKey,
      });

      return id as String?;
    } catch (e) {
      debugPrint('[PlanPromotion] promote failed (non-fatal): $e');
      return null;
    }
  }

  String _themeBucket(List<String> vibeTags) {
    final lower = vibeTags.map((t) => t.toLowerCase()).toList();
    for (final entry in _themeKeywords.entries) {
      for (final tag in lower) {
        if (entry.value.any((kw) => tag.contains(kw))) {
          return entry.key;
        }
      }
    }
    return 'explore';
  }

  String _slug(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
}

final planPromotionServiceProvider = Provider<PlanPromotionService>((ref) {
  return PlanPromotionService(ref);
});
