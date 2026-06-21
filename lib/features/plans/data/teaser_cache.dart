import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';

/// Persists generated teasers per city per day globally in Supabase so we make
/// at most one cheap Gemini call per city per day across all users.
class TeaserCache {
  TeaserCache(this._client);
  
  final SupabaseClient _client;

  String _slug(String city) =>
      city.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');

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
          .eq('city_name', _slug(city))
          .eq('generation_date', _today())
          .maybeSingle();

      if (response == null) return null;
      
      final list = response['teasers'] as List<dynamic>;
      return list
          .whereType<Map>()
          .map((e) => PlanTeaser.fromJson(e.map((k, v) => MapEntry(k.toString(), v))))
          .toList();
    } catch (e) {
      debugPrint('[TeaserCache] read from Supabase failed: $e');
      return null;
    }
  }

  Future<void> write(String city, List<PlanTeaser> teasers) async {
    try {
      await _client.from('city_teasers').upsert({
        'city_name': _slug(city),
        'generation_date': _today(),
        'teasers': teasers.map((t) => t.toJson()).toList(),
      }, onConflict: 'city_name, generation_date');
    } catch (e) {
      debugPrint('[TeaserCache] write to Supabase failed: $e');
    }
  }

  Future<void> clear(String city) async {
    try {
      await _client
          .from('city_teasers')
          .delete()
          .eq('city_name', _slug(city))
          .eq('generation_date', _today());
    } catch (e) {
      debugPrint('[TeaserCache] clear in Supabase failed: $e');
    }
  }
}

final teaserCacheProvider = Provider<TeaserCache>((ref) {
  return TeaserCache(ref.watch(supabaseClientProvider));
});
