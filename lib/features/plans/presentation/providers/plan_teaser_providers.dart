import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/geocoding_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/unsplash_service.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/plans/data/plan_adoption_service.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';
import 'package:travelino/features/plans/data/teaser_cache.dart';
import 'package:travelino/features/plans/presentation/providers/plan_template_providers.dart';

/// The user's current city, resolved from already-granted GPS. Null when there
/// is no location/permission or the reverse-geocode fails — the teaser section
/// hides in that case.
///
/// [lat]/[lng] are rounded to ~1 km: consumers only need the city, and the
/// exact fix must not leak onward (Explore's autopilot turns this point into
/// a promoted, publicly readable plan).
typedef CurrentCity = ({String name, double lat, double lng, String? country});

final currentCityProvider = FutureProvider<CurrentCity?>((ref) async {
  final geocoding = ref.watch(geocodingServiceProvider);
  final location = await ref.watch(userLocationProvider.future);
  if (location == null) {
    debugPrint('[currentCityProvider] User location is null (no GPS permission or GPS not fired yet).');
    return null;
  }

  final lat = (location.lat * 100).round() / 100;
  final lng = (location.lng * 100).round() / 100;

  // Reverse geocoding is billed; reuse the last answer while the user is
  // still in the same ~5 km cell, across cold starts.
  final remembered = await _LastCity.read(lat, lng);
  if (remembered != null) return remembered;

  // One reverse geocode gives both the city and the country.
  final (city: name, countryCode: country) =
      await geocoding.cityAndCountryForCoordinates(lat, lng);
  if (name == null || name.isEmpty) {
    debugPrint('[currentCityProvider] Geocoding city name lookup failed for $lat, $lng.');
    return null;
  }

  debugPrint('[currentCityProvider] Resolved current city: $name, $country');
  final city = (name: name, lat: lat, lng: lng, country: country);
  await _LastCity.write(city);
  return city;
});

/// The last resolved [CurrentCity], persisted on device and keyed by a
/// ~0.05° (~5 km) grid cell.
class _LastCity {
  static const _key = 'current_city_v1';
  static const _ttl = Duration(days: 30);

  static String _cell(double lat, double lng) =>
      '${(lat / 0.05).round()}_${(lng / 0.05).round()}';

  static Future<CurrentCity?> read(double lat, double lng) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return null;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final savedAt = DateTime.tryParse(json['savedAt'] as String? ?? '');
      if (json['cell'] != _cell(lat, lng) ||
          savedAt == null ||
          DateTime.now().difference(savedAt) > _ttl) {
        return null;
      }
      final name = json['name'] as String?;
      if (name == null || name.isEmpty) return null;
      return (
        name: name,
        lat: lat,
        lng: lng,
        country: json['country'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(CurrentCity city) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode({
          'cell': _cell(city.lat, city.lng),
          'name': city.name,
          'country': city.country,
          'savedAt': DateTime.now().toIso8601String(),
        }),
      );
    } catch (_) {
      // Best-effort cache.
    }
  }
}

class DynamicTeasersNotifier extends AsyncNotifier<List<PlanTeaser>> {
  /// How many ideas are revealed at a time. The carousel shows this many up
  /// front and grows by this much on every "More ideas" tap.
  static const int _pageSize = 3;

  /// Target size for the initial pool. The daily teaser cache is shared by all
  /// users in a city, so we seed a pool larger than [_pageSize] up front — that
  /// gives the per-user shuffle enough material to show different people
  /// different ideas rather than the same first three.
  static const int _seedPoolSize = 6;

  /// Fresh Gemini batches one device may request per day via "More ideas"
  /// once the shared pool is exhausted (each batch also costs Places and
  /// Unsplash lookups).
  static const int _maxExtraBatchesPerDay = 4;

  static const _hiddenKey = 'hidden_teasers_v1';
  static const _extraBatchesKey = 'teaser_extra_batches_v1';

  /// The full ordered (already per-user shuffled) pool of ideas we know about.
  List<PlanTeaser> _pool = const [];

  /// How many of [_pool] are currently revealed.
  int _visible = _pageSize;

  /// Ideas this user reported; never shown to them again.
  Set<String> _hidden = const {};

  @override
  Future<List<PlanTeaser>> build() async {
    final city = await ref.watch(currentCityProvider.future);
    if (city == null) {
      debugPrint('[DynamicTeasersNotifier] Resolved city is null, skipping teaser load.');
      return const [];
    }

    final cache = ref.watch(teaserCacheProvider);
    _hidden = await _loadHidden();
    final cached = await cache.read(city.name);
    if (cached != null && cached.isNotEmpty) {
      debugPrint('[DynamicTeasersNotifier] Hit cache for ${city.name} with ${cached.length} items.');
      _setPool(cached, city.name);
      _fillMissingPhotos();
      return _window();
    }

    final generation = _generate(city, const [], count: _seedPoolSize);
    // Share the batch whenever it lands — even if this build stops waiting —
    // so a paid generation is never thrown away. The server keeps the first
    // fresh pool, so concurrent first users can't clobber each other.
    unawaited(generation.then<void>((teasers) => cache.write(city.name, teasers)));
    try {
      final generated =
          await generation.timeout(const Duration(seconds: 30));
      _setPool(generated, city.name);
      return _window();
    } on TimeoutException {
      debugPrint('[DynamicTeasersNotifier] Timed out fetching teasers for ${city.name}.');
      return const [];
    }
  }

  /// The currently-revealed slice of the pool.
  List<PlanTeaser> _window() => _pool.take(_visible).toList();

  void _setPool(List<PlanTeaser> items, String city) {
    _pool = _shuffledForUser(
      items.where((t) => !_hidden.contains(_hideKey(t))).toList(),
      city,
    );
    _visible = _pageSize;
  }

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
  /// been shown, and at most [_maxExtraBatchesPerDay] times a day. Returns
  /// `true` when fresh ideas were revealed so the UI can give feedback, and
  /// never clears the already-shown ideas.
  Future<bool> fetchMore() async {
    // 1. Still have un-revealed ideas in the pool — just show more of them.
    if (_visible < _pool.length) {
      _visible = math.min(_visible + _pageSize, _pool.length);
      state = AsyncData(_window());
      return true;
    }

    // 2. Pool exhausted — generate a fresh batch from Gemini (excluding what
    // we've already shown), append it to the pool, and reveal it. The batch
    // stays on this device: the shared pool for today is already written.
    final city = await ref.read(currentCityProvider.future);
    if (city == null) return false;
    if (!await _hasExtraBatchLeft()) {
      debugPrint('[DynamicTeasersNotifier] Daily "More ideas" budget used up.');
      return false;
    }

    // _generate swallows its own errors (returns []), so the existing pool
    // always stays intact. Only a batch that produced ideas counts against
    // the day's budget, so a flaky network doesn't use it up.
    final generated = await _generate(city, _pool, count: _pageSize);
    if (generated.isEmpty) return false;
    await _countExtraBatch();
    final newTeasers =
        generated.where((t) => !_hidden.contains(_hideKey(t))).toList();
    if (newTeasers.isEmpty) return false;

    _pool = [..._pool, ...newTeasers];
    _visible = math.min(_visible + _pageSize, _pool.length);
    state = AsyncData(_window());
    return true;
  }

  /// Hides [teaser] for this user (persisted) and reports it for moderation
  /// (Play AI-generated content policy). The idea disappears immediately;
  /// throws when the report couldn't be sent so the UI can say so.
  Future<void> report(PlanTeaser teaser, {required String reason}) async {
    final key = _hideKey(teaser);
    _hidden = {..._hidden, key};
    _pool = _pool.where((t) => _hideKey(t) != key).toList();
    _visible = math.min(_visible, _pool.length);
    state = AsyncData(_window());
    await _saveHidden(_hidden);

    final city = ref.read(currentCityProvider).valueOrNull;
    await ref.read(planTemplateRepositoryProvider).reportAiContent(
          kind: 'teaser',
          subject: TeaserCache.cityKey(city?.name ?? teaser.cityName),
          content: teaser.toJson(),
          reason: reason,
        );
  }

  static String _hideKey(PlanTeaser t) =>
      '${t.cityName.trim().toLowerCase()}|${t.title.trim().toLowerCase()}';

  static Future<Set<String>> _loadHidden() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(_hiddenKey) ?? const <String>[]).toSet();
    } catch (_) {
      return const {};
    }
  }

  static Future<void> _saveHidden(Set<String> hidden) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Keep the most recent reports only; the list is per device.
      final list = hidden.toList();
      await prefs.setStringList(
        _hiddenKey,
        list.length > 200 ? list.sublist(list.length - 200) : list,
      );
    } catch (_) {
      // Best-effort: the report itself is what matters.
    }
  }

  static String _todayUtc() {
    final now = DateTime.now().toUtc();
    return '${now.year}-${now.month}-${now.day}';
  }

  /// "More ideas" Gemini batches this device has used today.
  static int _extraBatchesUsed(SharedPreferences prefs) {
    final parts = (prefs.getString(_extraBatchesKey) ?? '').split('|');
    return parts.length == 2 && parts[0] == _todayUtc()
        ? int.tryParse(parts[1]) ?? 0
        : 0;
  }

  /// Whether today's per-device "More ideas" budget allows another batch.
  static Future<bool> _hasExtraBatchLeft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return _extraBatchesUsed(prefs) < _maxExtraBatchesPerDay;
    } catch (_) {
      return true;
    }
  }

  /// Counts one generated "More ideas" batch against today's budget.
  static Future<void> _countExtraBatch() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _extraBatchesKey,
        '${_todayUtc()}|${_extraBatchesUsed(prefs) + 1}',
      );
    } catch (_) {
      // Best-effort budget.
    }
  }

  static String _photoQuery(PlanTeaser t) => '${t.cityName} ${t.vibeCategory}';

  static PlanTeaser _withPhoto(PlanTeaser t, UnsplashPhoto photo) =>
      t.copyWith(
        imageUrl: photo.url,
        imageCreditName: photo.photographerName,
        imageCreditUrl: photo.photographerUrl,
        imageUnsplashUrl: photo.unsplashUrl,
      );

  /// Whether [t] has a photo it may show (an Unsplash photo needs its
  /// photographer's credit).
  static bool _hasCreditedPhoto(PlanTeaser t) =>
      t.imageUrl != null && t.imageCreditName != null;

  /// A shared pool keeps a failed photo lookup (or a photo stored without
  /// its credit) for the whole day. Retries those on this device in the
  /// background — the photo service caches per device and backs off on rate
  /// limits — and reveals each photo as it arrives.
  void _fillMissingPhotos() {
    final missing = _pool.where((t) => !_hasCreditedPhoto(t)).toList();
    if (missing.isEmpty) return;
    final unsplash = ref.read(unsplashServiceProvider);
    unawaited(() async {
      final found = <PlanTeaser, PlanTeaser>{};
      await Future.wait(missing.map((t) async {
        try {
          final photo = await unsplash.getRandomPhoto(query: _photoQuery(t));
          if (photo != null) found[t] = _withPhoto(t, photo);
        } catch (e) {
          debugPrint('[DynamicTeasersNotifier] photo retry failed: $e');
        }
      }));
      // Skip if a rebuild is in flight; it sets its own pool.
      if (found.isEmpty || state is! AsyncData) return;
      _pool = [for (final t in _pool) found[t] ?? t];
      state = AsyncData(_window());
    }());
  }

  Future<List<PlanTeaser>> _generate(
    CurrentCity city,
    List<PlanTeaser> existing, {
    int count = 3,
  }) async {
    debugPrint('[DynamicTeasersNotifier] Generating teasers via Gemini for ${city.name}...');
    final gemini = ref.read(geminiServiceProvider);
    final unsplash = ref.read(unsplashServiceProvider);
    final places = ref.read(placesServiceProvider);

    try {
      final excludeList = existing.map((t) => t.cityName).toList();
      final raw = await gemini.generateTeasers(
        city: city.name,
        country: city.country,
        excludeDestinations: excludeList,
        count: count,
      );
      debugPrint('[DynamicTeasersNotifier] Gemini returned ${raw.length} raw teaser models.');

      final rawModels = raw
          .map(PlanTeaser.fromGemini)
          .where((t) => t.title.isNotEmpty && t.cityName.isNotEmpty)
          .toList();
      debugPrint('[DynamicTeasersNotifier] Resolving ${rawModels.length} destinations...');

      return (await Future.wait(
        rawModels.map((t) async {
          final loc = await _resolveDestination(places, t.cityName, near: city);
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
          final photo = await unsplash.getRandomPhoto(query: _photoQuery(withCtx));
          debugPrint(
              '  - "${withCtx.cityName}" -> (${loc.lat}, ${loc.lng}) image: ${photo?.url}');
          return photo == null ? withCtx : _withPhoto(withCtx, photo);
        }),
      ))
          .whereType<PlanTeaser>()
          .toList();
    } catch (e, stack) {
      debugPrint('[DynamicTeasersNotifier] Error generating teasers: $e\n$stack');
      return const [];
    }
  }
}

final dynamicTeasersProvider = AsyncNotifierProvider<DynamicTeasersNotifier, List<PlanTeaser>>(DynamicTeasersNotifier.new);

/// Place Details fields needed to pin a teaser destination: coordinates plus
/// the country (for currency). All Basic-tier — no Contact/Atmosphere
/// surcharge, and no separate reverse-geocode for the country.
const _destinationFields = 'place_id,geometry,address_components';

/// Resolves a free-text destination (e.g. "Hampi, Karnataka") to coordinates
/// and a country code with one autocomplete session: the prediction request
/// and the Details call that ends it share a session token, so Google bills
/// them as a single session. Biased towards [near] so ambiguous names resolve
/// to the nearby place. Returns null when the destination can't be resolved —
/// the caller then skips that idea rather than mislabelling it with the user's
/// current-city coordinates (which would build, and promote, a "Goa" plan
/// full of Bengaluru stops).
Future<({double lat, double lng, String? country})?> _resolveDestination(
  PlacesService places,
  String destination, {
  required CurrentCity near,
}) async {
  try {
    final session = const Uuid().v4();
    final predictions = await places.autocomplete(
      query: destination,
      sessionToken: session,
      locationLat: near.lat,
      locationLng: near.lng,
    );
    final placeId =
        predictions.isNotEmpty ? predictions.first['place_id'] as String? : null;
    if (placeId == null) return null;
    final details = await places.getPlaceDetails(
      placeId: placeId,
      fields: _destinationFields,
      sessionToken: session,
    );
    final loc = (details['geometry'] as Map?)?['location'] as Map?;
    final lat = (loc?['lat'] as num?)?.toDouble();
    final lng = (loc?['lng'] as num?)?.toDouble();
    if (lat == null || lng == null) return null;
    return (
      lat: lat,
      lng: lng,
      country: _countryCode(details['address_components']) ?? near.country,
    );
  } catch (e) {
    debugPrint(
        '[dynamicTeasersProvider] destination resolve failed for "$destination": $e');
  }
  return null;
}

String? _countryCode(Object? components) {
  if (components is! List) return null;
  for (final c in components) {
    if (c is! Map) continue;
    final types = c['types'];
    if (types is List && types.contains('country')) {
      return c['short_name']?.toString();
    }
  }
  return null;
}
