import 'package:flutter/material.dart';
import 'package:palette_generator/palette_generator.dart';

/// A simple in-memory cache for extracted image palettes to avoid redundant processing.
class PaletteCacheService {
  static final PaletteCacheService _instance = PaletteCacheService._internal();
  factory PaletteCacheService() => _instance;
  PaletteCacheService._internal();

  final Map<String, PaletteGenerator> _cache = {};

  /// Retrieves a cached palette or generates a new one.
  Future<PaletteGenerator> getPalette(ImageProvider imageProvider, String key) async {
    if (_cache.containsKey(key)) {
      return _cache[key]!;
    }

    final palette = await PaletteGenerator.fromImageProvider(
      imageProvider,
      maximumColorCount: 20,
    );
    
    _cache[key] = palette;
    return palette;
  }

  void clearCache() => _cache.clear();
}
