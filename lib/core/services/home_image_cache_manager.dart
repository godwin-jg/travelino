import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// Shared cache manager for Home-screen network images.
///
/// Keeps a bounded on-disk cache so images remain available offline without
/// growing storage indefinitely.
class HomeImageCacheManager {
  HomeImageCacheManager._();

  static const _cacheKey = 'travelino_home_images_v1';
  static final CacheManager instance = CacheManager(
    Config(
      _cacheKey,
      stalePeriod: const Duration(days: 14),
      maxNrOfCacheObjects: 140,
    ),
  );
}

