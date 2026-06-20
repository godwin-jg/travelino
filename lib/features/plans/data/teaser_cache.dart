import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:travelino/features/plans/data/plan_teaser.dart';

/// Persists generated teasers per city per day so we make at most one cheap
/// Gemini call per city per day per device. The date is baked into the key, so
/// yesterday's entries are simply never read (and swept opportunistically).
class TeaserCache {
  // v3: teasers are now destination-based (own coords), not pinned to the
  // current city — bump invalidates any v2 entries cached today.
  static const _prefix = 'teasers_v3_';

  String _today() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
  }

  String _slug(String city) =>
      city.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');

  String _key(String city) => '$_prefix${_slug(city)}_${_today()}';

  /// Returns cached teasers for [city] generated today, or null on miss.
  Future<List<PlanTeaser>?> read(String city) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(city));
      if (raw == null) return null;
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((e) => PlanTeaser.fromJson(e.map((k, v) => MapEntry(k.toString(), v))))
          .toList();
    } catch (e) {
      debugPrint('[TeaserCache] read failed: $e');
      return null;
    }
  }

  Future<void> write(String city, List<PlanTeaser> teasers) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key(city),
        jsonEncode(teasers.map((t) => t.toJson()).toList()),
      );
      await _sweepStale(prefs);
    } catch (e) {
      debugPrint('[TeaserCache] write failed: $e');
    }
  }

  Future<void> clear(String city) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key(city));
    } catch (e) {
      debugPrint('[TeaserCache] clear failed: $e');
    }
  }

  /// Drops any teaser entries not from today to keep prefs tidy.
  Future<void> _sweepStale(SharedPreferences prefs) async {
    final suffix = '_${_today()}';
    for (final key in prefs.getKeys()) {
      if (key.startsWith(_prefix) && !key.endsWith(suffix)) {
        await prefs.remove(key);
      }
    }
  }
}

final teaserCacheProvider = Provider<TeaserCache>((ref) => TeaserCache());
