import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import 'app_image_cache.dart';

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
      // Home cards show stop Place Photos that plan and map views show too.
      // Those come from the app-wide cache (which fetches them through the
      // API proxy), so a photo is downloaded and billed once per device, not
      // once per cache.
      fileService: _AppCacheFirstFileService(),
    ),
  );
}

/// Serves Place Photos through [AppImageCacheManager]: its cached copy, or a
/// single download that both caches then share. Other URLs (Unsplash) are
/// fetched over HTTP as usual.
///
/// The home entry expires with the app-cache entry it was copied from
/// (valid for [AppImageCacheManager.placePhotoMaxAge] after download), so the
/// two caches refresh a photo together, with one billed request.
class _AppCacheFirstFileService extends KeyInjectingFileService {
  @override
  Future<FileServiceResponse> get(String url,
      {Map<String, String>? headers}) async {
    if (!PlacePhotoUrls.isPlacePhoto(url)) {
      return super.get(url, headers: headers);
    }
    // [headers] is not forwarded: it can carry this cache's If-None-Match,
    // which would make the app cache's own download come back as a 304.
    final app = AppImageCacheManager.instance;
    var info = await app.getFileFromCache(url);
    if (info == null || info.validTill.isBefore(DateTime.now())) {
      try {
        info = await app.downloadFile(url);
      } on Object catch (e) {
        // Offline (or a transient error): show the expired copy. Its
        // validTill has passed, so the next display tries again. A 404
        // means the photo reference is gone; let the cache drop the entry.
        final gone = e is HttpExceptionWithStatus && e.statusCode == 404;
        if (info == null || gone) rethrow;
      }
    }
    return _CachedFileResponse(
      content: info.file.openRead(),
      contentLength: await info.file.length(),
      validTill: info.validTill,
      fileExtension: _extensionOf(info.file.path),
    );
  }

  static String _extensionOf(String path) {
    final name = path.split('/').last;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(dot) : '';
  }
}

class _CachedFileResponse implements FileServiceResponse {
  _CachedFileResponse({
    required this.content,
    required this.contentLength,
    required this.validTill,
    required this.fileExtension,
  });

  @override
  final Stream<List<int>> content;
  @override
  final int? contentLength;
  @override
  final DateTime validTill;
  @override
  final String fileExtension;
  @override
  int get statusCode => 200;
  @override
  String? get eTag => null;
}
