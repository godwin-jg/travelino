import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:palette_generator/palette_generator.dart';

/// A bounded in-memory LRU cache for extracted image palettes, avoiding
/// redundant (CPU-heavy) palette generation while preventing unbounded memory
/// growth over a long session.
///
/// The previous implementation kept every palette it ever computed for the
/// life of the process, so memory crept up the more trips/images the user
/// scrolled past. This caps the cache and evicts the least-recently-used
/// entry once the limit is reached.
class PaletteCacheService {
  static final PaletteCacheService _instance = PaletteCacheService._internal();
  factory PaletteCacheService() => _instance;
  PaletteCacheService._internal();

  /// Max number of palettes to retain. ~60 covers any visible list plus a
  /// generous scroll-back window; each palette is small, so this is a few
  /// hundred KB at most.
  static const int _maxEntries = 60;

  // LinkedHashMap preserves insertion/access order so we can evict the oldest.
  final LinkedHashMap<String, PaletteGenerator> _cache = LinkedHashMap();

  /// Retrieves a cached palette or generates a new one.
  Future<PaletteGenerator> getPalette(
    ImageProvider imageProvider,
    String key,
  ) async {
    final cached = _cache.remove(key);
    if (cached != null) {
      // Re-insert so it becomes most-recently-used.
      _cache[key] = cached;
      return cached;
    }

    final palette = await PaletteGenerator.fromImageProvider(
      imageProvider,
      maximumColorCount: 20,
    );

    _cache[key] = palette;
    if (_cache.length > _maxEntries) {
      // Evict least-recently-used (first key in iteration order).
      _cache.remove(_cache.keys.first);
    }
    return palette;
  }

  void clearCache() => _cache.clear();
}
