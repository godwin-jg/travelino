import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';

/// Persists generated teasers per city per day globally in Supabase so we make
/// at most one cheap Gemini call per city per day across all users.
///
/// Clients only read `city_teasers` directly. Writes go through the
/// `upsert_city_teaser` RPC (SECURITY DEFINER), which validates the payload,
/// records the writer and only replaces a row older than 24 h — so no client
/// can overwrite or delete another user's fresh pool.
class TeaserCache {
  TeaserCache(this._client);

  final SupabaseClient _client;

  /// The RPC rejects payloads with more teasers than this.
  static const int maxTeasers = 12;

  /// Stable key for a city name. Unicode-aware so non-Latin names
  /// ("東京", "Москва") don't all collapse onto the same key, and keeps
  /// combining marks so Indic/Thai vowel signs ("मुंबई", "เชียงใหม่") aren't
  /// split into separators.
  static String cityKey(String city) => city
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');

  String _today() {
    final now = DateTime.now().toUtc();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  /// Returns cached teasers for [city] generated today, or null on miss.
  Future<List<PlanTeaser>?> read(String city) async {
    try {
      final response = await _client
          .from('city_teasers')
          .select('teasers')
          .eq('city_name', cityKey(city))
          .eq('generation_date', _today())
          .maybeSingle();

      if (response == null) return null;

      final list = response['teasers'];
      if (list is! List) return null;
      // One malformed item (the pool is written by other clients) must not
      // hide the rest of the pool: skip it and keep the others.
      final teasers = <PlanTeaser>[];
      for (final item in list.whereType<Map>()) {
        try {
          final teaser = PlanTeaser.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (teaser.title.trim().isNotEmpty) teasers.add(teaser);
        } catch (e) {
          debugPrint('[TeaserCache] skipped a malformed teaser: $e');
        }
      }
      return teasers.isEmpty ? null : teasers;
    } catch (e) {
      debugPrint('[TeaserCache] read from Supabase failed: $e');
      return null;
    }
  }

  /// Shares [teasers] as today's pool for [city]. Best-effort: the server
  /// ignores the write when a fresh pool already exists.
  Future<void> write(String city, List<PlanTeaser> teasers) async {
    if (teasers.isEmpty) return;
    try {
      await _client.rpc('upsert_city_teaser', params: {
        'p_city_key': cityKey(city),
        'p_teasers':
            teasers.take(maxTeasers).map((t) => t.toJson()).toList(),
      });
    } catch (e) {
      debugPrint('[TeaserCache] upsert_city_teaser failed: $e');
    }
  }
}

final teaserCacheProvider = Provider<TeaserCache>((ref) {
  return TeaserCache(ref.watch(supabaseClientProvider));
});
