import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/geocoding_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/unsplash_service.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/plans/data/plan_adoption_service.dart';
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

class DynamicTeasersNotifier extends AsyncNotifier<List<PlanTeaser>> {
  /// How many ideas are revealed at a time. The carousel shows this many up
  /// front and grows by this much on every "More ideas" tap.
  static const int _pageSize = 3;

  /// Target size for the initial pool. The daily teaser cache is shared by all
  /// users in a city, so we seed a pool larger than [_pageSize] up front — that
  /// gives the per-user shuffle enough material to show different people
  /// different ideas rather than the same first three.
  static const int _seedPoolSize = 6;

  /// The full ordered (already per-user shuffled) pool of ideas we know about.
  List<PlanTeaser> _pool = const [];

  /// How many of [_pool] are currently revealed.
  int _visible = _pageSize;

  @override
  Future<List<PlanTeaser>> build() async {
    final city = await ref.watch(currentCityProvider.future);
    if (city == null) {
      debugPrint('[DynamicTeasersNotifier] Resolved city is null, skipping teaser load.');
      return const [];
    }

    final cache = ref.watch(teaserCacheProvider);
    final cached = await cache.read(city.name);
    if (cached != null && cached.isNotEmpty) {
      debugPrint('[DynamicTeasersNotifier] Hit cache for ${city.name} with ${cached.length} items.');
      _pool = _shuffledForUser(cached, city.name);
      _visible = _pageSize;
      return _window();
    }

    try {
      final generated = await _fetchFromGemini(city, [], count: _seedPoolSize)
          .timeout(const Duration(seconds: 30));
      _pool = _shuffledForUser(generated, city.name);
      _visible = _pageSize;
      return _window();
    } on TimeoutException {
      debugPrint('[DynamicTeasersNotifier] Timed out fetching teasers for ${city.name}.');
      return const [];
    }
  }

  /// The currently-revealed slice of the pool.
  List<PlanTeaser> _window() => _pool.take(_visible).toList();

  /// Deterministically orders the shared pool per user (seeded by user id +
  /// city) so two people in the same city see a different first page, yet each
  /// person sees a stable order across rebuilds and app launches.
  List<PlanTeaser> _shuffledForUser(List<PlanTeaser> items, String city) {
    final userId = ref.read(supabaseUserIdProvider) ?? 'anon';
    final list = [...items]..shuffle(math.Random(Object.hash(userId, city)));
    return list;
  }

  /// Reveals the next page of ideas. Pulls from the already-generated pool
  /// first (instant, no network); only calls Gemini once every known idea has
  /// been shown. Returns `true` when fresh ideas were revealed so the UI can
  /// give feedback, and never clears the already-shown ideas.
  Future<bool> fetchMore() async {
    // 1. Still have un-revealed ideas in the pool — just show more of them.
    if (_visible < _pool.length) {
      _visible = math.min(_visible + _pageSize, _pool.length);
      state = AsyncData(_window());
      return true;
    }

    // 2. Pool exhausted — generate a fresh batch from Gemini (excluding what
    // we've already shown), append it to the pool, and reveal it.
    final city = await ref.read(currentCityProvider.future);
    if (city == null) return false;

    // _fetchFromGemini swallows its own errors (returns []), so the existing
    // pool always stays intact.
    final newTeasers = await _fetchFromGemini(city, _pool, count: _pageSize);
    if (newTeasers.isEmpty) return false;

    _pool = [..._pool, ...newTeasers];
    _visible = math.min(_visible + _pageSize, _pool.length);
    state = AsyncData(_window());
    return true;
  }

  Future<List<PlanTeaser>> _fetchFromGemini(
    CurrentCity city,
    List<PlanTeaser> existing, {
    int count = 3,
  }) async {
    debugPrint('[DynamicTeasersNotifier] Generating teasers via Gemini for ${city.name}...');
    final gemini = ref.read(geminiServiceProvider);
    final unsplash = ref.read(unsplashServiceProvider);

    try {
      final excludeList = existing.map((t) => t.cityName).toList();
      final raw = await gemini.generateTeasers(
        city: city.name,
        country: city.country,
        excludeDestinations: excludeList,
        count: count,
      );
      debugPrint('[DynamicTeasersNotifier] Gemini returned ${raw.length} raw teaser models.');
      
      final places = ref.read(placesServiceProvider);
      final geocoding = ref.read(geocodingServiceProvider);

      final rawModels = raw
          .map(PlanTeaser.fromGemini)
          .where((t) => t.title.isNotEmpty && t.cityName.isNotEmpty)
          .toList();
      debugPrint('[DynamicTeasersNotifier] Resolving ${rawModels.length} destinations...');

      final populatedTeasers = (await Future.wait(
        rawModels.map((t) async {
          final loc = await _resolveDestination(
            places,
            geocoding,
            t.cityName,
            fallback: city,
          );
          if (loc == null) {
            // Couldn't pin the real destination — skip rather than mislabel it.
            debugPrint('  - skipped "${t.cityName}" (unresolved destination)');
            return null;
          }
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
      ))
          .whereType<PlanTeaser>()
          .toList();

      if (populatedTeasers.isNotEmpty) {
        final cache = ref.read(teaserCacheProvider);
        // Merge against the *latest* shared cache rather than overwriting with
        // just our view of it — other users may have appended ideas to the
        // global daily pool since we loaded, and a blind overwrite would drop
        // them. Dedup by destination so the pool grows monotonically.
        final latest = await cache.read(city.name) ?? existing;
        final merged = <String, PlanTeaser>{
          for (final t in latest) t.cityName.toLowerCase(): t,
          for (final t in populatedTeasers) t.cityName.toLowerCase(): t,
        }.values.toList();
        await cache.write(city.name, merged);
        debugPrint('[DynamicTeasersNotifier] Cached ${merged.length} total teasers.');
      }
      // Return just the new ones for build() or fetchMore() to use
      return populatedTeasers;
    } catch (e, stack) {
      debugPrint('[DynamicTeasersNotifier] Error generating teasers: $e\n$stack');
      return const [];
    }
  }
}

final dynamicTeasersProvider = AsyncNotifierProvider<DynamicTeasersNotifier, List<PlanTeaser>>(DynamicTeasersNotifier.new);

/// Resolves a free-text destination (e.g. "Hampi, Karnataka") to coordinates
/// and a country code via Places autocomplete → details, then a reverse
/// geocode for the country. Returns null when the destination can't be
/// resolved — the caller then skips that idea rather than mislabelling it with
/// the user's current-city coordinates (which would build, and promote, a
/// "Goa" plan full of Bengaluru stops). [fallback] only supplies the country
/// code when the coordinate lookup succeeded but the reverse-geocode didn't.
Future<({double lat, double lng, String? country})?> _resolveDestination(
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
  return null;
}
