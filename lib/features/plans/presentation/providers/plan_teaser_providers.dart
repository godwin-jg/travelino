import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/geocoding_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/unsplash_service.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';
import 'package:travelino/features/plans/data/teaser_cache.dart';
import 'package:travelino/features/plans/presentation/providers/plan_template_providers.dart';

/// The user's current city, resolved from already-granted GPS. Null when there
/// is no location/permission or the reverse-geocode fails — the teaser section
/// hides in that case.
typedef CurrentCity = ({String name, double lat, double lng, String? country});

final currentCityProvider = FutureProvider<CurrentCity?>((ref) async {
  final location = await ref.watch(userLocationProvider.future);
  if (location == null) {
    debugPrint('[currentCityProvider] User location is null (no GPS permission or GPS not fired yet).');
    return null;
  }

  final geocoding = ref.watch(geocodingServiceProvider);
  final name = await geocoding.cityForCoordinates(location.lat, location.lng);
  if (name == null || name.isEmpty) {
    debugPrint('[currentCityProvider] Geocoding city name lookup failed for ${location.lat}, ${location.lng}.');
    return null;
  }

  final country =
      await geocoding.countryCodeForCoordinates(location.lat, location.lng);
  debugPrint('[currentCityProvider] Resolved current city: $name, $country');
  return (name: name, lat: location.lat, lng: location.lng, country: country);
});

/// On-demand "Ideas for {City}" teasers. Served from a per-city/day cache; on a
/// miss, makes one cheap Gemini call and caches the result. Returns [] on any
/// failure or when there's no location (section hides).
final dynamicTeasersProvider = FutureProvider<List<PlanTeaser>>((ref) async {
  final city = await ref.watch(currentCityProvider.future);
  if (city == null) {
    debugPrint('[dynamicTeasersProvider] Resolved city is null, skipping teaser load.');
    return const [];
  }

  final cache = ref.watch(teaserCacheProvider);
  final cached = await cache.read(city.name);
  if (cached != null && cached.isNotEmpty) {
    debugPrint('[dynamicTeasersProvider] Hit cache for ${city.name} with ${cached.length} items.');
    for (final t in cached) {
      debugPrint('  - Cached: "${t.title}" image: ${t.imageUrl}');
    }
    return cached;
  }

  debugPrint('[dynamicTeasersProvider] Cache miss for ${city.name}. Generating teasers via Gemini...');
  final gemini = ref.watch(geminiServiceProvider);
  final unsplash = ref.watch(unsplashServiceProvider);

  try {
    final raw = await gemini.generateTeasers(
      city: city.name,
      country: city.country,
    );
    debugPrint('[dynamicTeasersProvider] Gemini returned ${raw.length} raw teaser models.');
    final places = ref.watch(placesServiceProvider);
    final geocoding = ref.watch(geocodingServiceProvider);

    // Each idea names its own destination — resolve that to real coordinates
    // (so tapping "Hampi" plans Hampi, not the user's city) and fetch an image,
    // all concurrently. Resolution falls back to the current city on failure.
    final rawModels = raw
        .map(PlanTeaser.fromGemini)
        .where((t) => t.title.isNotEmpty && t.cityName.isNotEmpty)
        .toList();
    debugPrint('[dynamicTeasersProvider] Resolving ${rawModels.length} destinations...');

    final populatedTeasers = await Future.wait(
      rawModels.map((t) async {
        final loc = await _resolveDestination(
          places,
          geocoding,
          t.cityName,
          fallback: city,
        );
        final withCtx = t.withContext(
          cityName: t.cityName,
          cityLat: loc.lat,
          cityLng: loc.lng,
          currency: currencyForCountry(loc.country),
        );
        final query = '${withCtx.cityName} ${withCtx.vibeCategory}';
        final imageUrl = await unsplash.getRandomPhotoUrl(query: query);
        debugPrint(
            '  - "${withCtx.cityName}" -> (${loc.lat}, ${loc.lng}) image: $imageUrl');
        return withCtx.copyWith(imageUrl: imageUrl);
      }),
    );

    if (populatedTeasers.isNotEmpty) {
      await cache.write(city.name, populatedTeasers);
      debugPrint('[dynamicTeasersProvider] Cached ${populatedTeasers.length} new teasers with images.');
    }
    return populatedTeasers;
  } catch (e, stack) {
    debugPrint('[dynamicTeasersProvider] Error generating/populating teasers: $e\n$stack');
    return const [];
  }
});

/// Resolves a free-text destination (e.g. "Hampi, Karnataka") to coordinates
/// and a country code via Places autocomplete → details, then a reverse
/// geocode for the country. Falls back to the user's current city when any
/// step fails, so a teaser always builds *something* rather than erroring.
Future<({double lat, double lng, String? country})> _resolveDestination(
  PlacesService places,
  GeocodingService geocoding,
  String destination, {
  required CurrentCity fallback,
}) async {
  try {
    final predictions = await places.autocomplete(query: destination);
    final placeId =
        predictions.isNotEmpty ? predictions.first['place_id'] as String? : null;
    if (placeId != null) {
      final details = await places.getPlaceDetails(placeId: placeId);
      final loc = (details['geometry'] as Map<String, dynamic>?)?['location']
          as Map<String, dynamic>?;
      final lat = (loc?['lat'] as num?)?.toDouble();
      final lng = (loc?['lng'] as num?)?.toDouble();
      if (lat != null && lng != null) {
        final country = await geocoding.countryCodeForCoordinates(lat, lng);
        return (lat: lat, lng: lng, country: country ?? fallback.country);
      }
    }
  } catch (e) {
    debugPrint(
        '[dynamicTeasersProvider] destination resolve failed for "$destination": $e');
  }
  return (lat: fallback.lat, lng: fallback.lng, country: fallback.country);
}
