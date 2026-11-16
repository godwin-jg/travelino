import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/plans/data/plan_privacy.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';
import 'package:travelino/features/plans/data/teaser_cache.dart';
import 'package:travelino/features/plans/presentation/providers/plan_teaser_providers.dart';
import 'package:travelino/features/plans/presentation/providers/plan_template_providers.dart';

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

      final cityKey = _dedupCityKey(teaser.cityName);
      if (cityKey == null) {
        debugPrint('[PlanPromotion] no usable city key for "${teaser.cityName}"');
        return null;
      }
      final bucket = _themeBucket(teaser.vibeTags);
      final dedupKey = '$cityKey:$bucket';

      // A hub taken from the user's own position (Explore's "Plan a day"
      // uses currentCityProvider, ~1 km) must not reach this public row:
      // publish a ~5 km grid point, and keep the trip's start (which is that
      // position) out of the itinerary.
      final hubFromGps = _hubFromUserLocation(teaser);
      final hub = PlanPrivacy.publicEnd(
        endName: teaser.cityName,
        endLat: teaser.cityLat,
        endLng: teaser.cityLng,
        fromUserPosition: hubFromGps,
      );
      final hubLat = hub.lat;
      final hubLng = hub.lng;

      // Key-less photo URLs only: these rows are world-readable, and the key
      // is injected at download time by the app image cache.
      String? photoUrl(DiscoveredPlace p) => p.photoReference == null
          ? null
          : PlacePhotoUrls.stripKey(placesService.getPlacePhotoUrl(
              photoReference: p.photoReference!,
              maxWidth: PlacePhotoUrls.large,
            ));

      // Enriched anchor stops, same shape Phase 1 expects on adopt.
      final stops = places.map((p) {
        final photo = photoUrl(p);
        return {
          'name': p.name,
          'lat': p.lat,
          'lng': p.lng,
          'place_id': p.placeId,
          'category': p.category,
          'photo_url': ?photo,
        };
      }).toList();

      // Cover = first place that has a photo.
      final cover = places.map(photoUrl).whereType<String>().firstOrNull;

      final distanceKm =
          (itinerary['total_distance_km'] as num?)?.toDouble() ?? 0;

      final id = await client.rpc('promote_plan_template', params: {
        'p_title': teaser.title,
        'p_summary': teaser.summary,
        'p_hub_name': teaser.cityName,
        'p_hub_lat': hubLat,
        'p_hub_lng': hubLng,
        'p_region': null,
        'p_start_location_name': teaser.cityName,
        'p_start_lat': hubLat,
        'p_start_lng': hubLng,
        'p_end_location_name': teaser.cityName,
        'p_end_lat': hubLat,
        'p_end_lng': hubLng,
        'p_duration_days': teaser.durationDays,
        'p_distance_km': distanceKm,
        'p_currency': teaser.currency,
        'p_tags': teaser.vibeTags,
        'p_cover_image_url': cover,
        'p_ai_itinerary': PlanPrivacy.itinerary(
          itinerary,
          privateOrigin: hubFromGps
              ? (lat: teaser.cityLat, lng: teaser.cityLng)
              : null,
          publicStartName: hubFromGps ? teaser.cityName : null,
        ),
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

  /// City part of the dedup key: the same Unicode-aware key the teaser cache
  /// uses, so non-Latin cities don't all share one row. The server accepts
  /// 1-80 characters without ':' or whitespace and reserves 'community' and
  /// 'seed'. Null when no valid key can be made.
  static String? _dedupCityKey(String cityName) {
    final runes = TeaserCache.cityKey(cityName).runes;
    final key = String.fromCharCodes(runes.take(80));
    if (key.isEmpty || key == 'community' || key == 'seed') return null;
    return key;
  }

  /// Whether the teaser's hub is (or may be) the user's own position rather
  /// than a geocoded destination. The teaser's own provenance flag decides
  /// when set; otherwise [PlanPrivacy.mayBeUserPosition] (the same rule Share
  /// to Trending applies to a trip's destination) errs on the private side —
  /// gridding a city hub costs nothing.
  bool _hubFromUserLocation(PlanTeaser teaser) =>
      teaser.hubIsUserLocation ||
      PlanPrivacy.mayBeUserPosition(
        teaser.cityLat,
        teaser.cityLng,
        userPositions: _knownUserPositions(),
      );

  /// Positions the app already knows the user is at (this session's GPS fix
  /// and current-city point). Every teaser screen watches the current city;
  /// don't start a GPS or (billed) geocoding lookup just for this check.
  List<({double lat, double lng})> _knownUserPositions() {
    final gps = _ref.exists(userLocationProvider)
        ? _ref.read(userLocationProvider).valueOrNull
        : null;
    final city = _ref.exists(currentCityProvider)
        ? _ref.read(currentCityProvider).valueOrNull
        : null;
    return [?gps, if (city != null) (lat: city.lat, lng: city.lng)];
  }
}

final planPromotionServiceProvider = Provider<PlanPromotionService>((ref) {
  return PlanPromotionService(ref);
});
