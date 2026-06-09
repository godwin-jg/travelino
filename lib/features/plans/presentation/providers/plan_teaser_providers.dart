import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/geocoding_service.dart';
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
    final currency = currencyForCountry(city.country);
    final teasers = raw
        .map((m) => PlanTeaser.fromGemini(m).withContext(
              cityName: city.name,
              cityLat: city.lat,
              cityLng: city.lng,
              currency: currency,
            ))
        .where((t) => t.title.isNotEmpty)
        .toList();

    debugPrint('[dynamicTeasersProvider] Fetching Unsplash images for ${teasers.length} teasers...');
    // Fetch Unsplash photos concurrently
    final populatedTeasers = await Future.wait(
      teasers.map((t) async {
        final query = '${t.cityName} ${t.vibeCategory}';
        final imageUrl = await unsplash.getRandomPhotoUrl(query: query);
        debugPrint('  - Query: "$query" -> Image: $imageUrl');
        return t.copyWith(imageUrl: imageUrl);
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
