import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A photo from Unsplash plus the attribution the Unsplash API guidelines
/// require wherever it is shown: "Photo by `photographer` on Unsplash", both
/// linked, with `utm_source=<app>&utm_medium=referral` on the links (see
/// `UnsplashAttribution` in features/home/presentation/widgets).
class UnsplashPhoto {
  const UnsplashPhoto({
    required this.url,
    required this.photographerName,
    required this.photographerUrl,
    required this.unsplashUrl,
  });

  final String url;
  final String photographerName;

  /// Photographer profile URL, already carrying the referral UTM params.
  final String photographerUrl;

  /// Unsplash home URL with referral UTM params.
  final String unsplashUrl;

  String get attributionText => 'Photo by $photographerName on Unsplash';

  Map<String, dynamic> toJson() => {
        'url': url,
        'photographerName': photographerName,
        'photographerUrl': photographerUrl,
        'unsplashUrl': unsplashUrl,
      };

  static UnsplashPhoto? fromJson(Map<String, dynamic> json) {
    final url = json['url'] as String?;
    if (url == null) return null;
    return UnsplashPhoto(
      url: url,
      photographerName: json['photographerName'] as String? ?? 'Unsplash',
      photographerUrl: json['photographerUrl'] as String? ??
          UnsplashService.unsplashHomeUrl,
      unsplashUrl:
          json['unsplashUrl'] as String? ?? UnsplashService.unsplashHomeUrl,
    );
  }
}

/// Unsplash client.
///
/// Demo-tier keys allow 50 requests/hour for the WHOLE app (all users share
/// one key), so results are cached on device per query for [_cacheTtl] and
/// the API is hit at most once per query per device per day.
class UnsplashService {
  UnsplashService({Dio? dio}) : _dio = dio ?? Dio() {
    _accessKey = dotenv.env['UNSPLASH_ACCESS_KEY'] ?? '';
  }

  final Dio _dio;
  late final String _accessKey;

  static const _baseUrl = 'https://api.unsplash.com/photos/random';
  static const _utm = 'utm_source=travelino&utm_medium=referral';
  static const unsplashHomeUrl = 'https://unsplash.com/?$_utm';
  static const _cachePrefix = 'unsplash_photo_v1:';
  static const _cacheTtl = Duration(hours: 24);

  /// In-flight de-duplication so concurrent widgets asking for the same query
  /// share one request.
  static final _inflight = <String, Future<UnsplashPhoto?>>{};

  /// After a rate-limit / auth rejection, stop calling the API for a while
  /// (per process) instead of letting every fallback and teaser make another
  /// failing request against the shared quota.
  static DateTime? _blockedUntil;
  static const _rateLimitBackoff = Duration(minutes: 15);

  /// Returns a landscape photo for [query] with attribution data, or null.
  Future<UnsplashPhoto?> getRandomPhoto({required String query}) {
    final key = query.trim().toLowerCase();
    final existing = _inflight[key];
    if (existing != null) return existing;
    // Block body on purpose: `=> _inflight.remove(key)` would return this
    // very future to whenComplete, which then waits on itself forever.
    final future = _getRandomPhoto(key).whenComplete(() {
      _inflight.remove(key);
    });
    _inflight[key] = future;
    return future;
  }

  /// Backwards-compatible URL-only accessor. Prefer [getRandomPhoto] so the
  /// required attribution can be shown.
  Future<String?> getRandomPhotoUrl({required String query}) async {
    return (await getRandomPhoto(query: query))?.url;
  }

  Future<UnsplashPhoto?> _getRandomPhoto(String query) async {
    final cached = await _readCache(query);
    if (cached != null) return cached;

    if (_accessKey.isEmpty) {
      debugPrint(
        '[UnsplashService] Missing UNSPLASH_ACCESS_KEY, skipping photo fetch.',
      );
      return null;
    }
    final blockedUntil = _blockedUntil;
    if (blockedUntil != null && DateTime.now().isBefore(blockedUntil)) {
      return null;
    }

    try {
      final response = await _dio.get<Map<String, dynamic>>(
        _baseUrl,
        queryParameters: {
          'query': query,
          'orientation': 'landscape',
          'client_id': _accessKey,
        },
      );
      final data = response.data;
      final urls = data?['urls'] as Map<String, dynamic>?;
      // 'regular' is good quality for our home teaser cards.
      final url = urls?['regular'] as String?;
      if (url == null) return null;

      final user = data?['user'] as Map<String, dynamic>?;
      final userLinks = user?['links'] as Map<String, dynamic>?;
      final profile = userLinks?['html'] as String?;
      final photo = UnsplashPhoto(
        url: url,
        photographerName: user?['name'] as String? ?? 'Unsplash',
        photographerUrl:
            profile != null ? '$profile?$_utm' : unsplashHomeUrl,
        unsplashUrl: unsplashHomeUrl,
      );

      // API guideline: trigger the download endpoint when a photo is used.
      final links = data?['links'] as Map<String, dynamic>?;
      final downloadLocation = links?['download_location'] as String?;
      if (downloadLocation != null) {
        _dio
            .get<void>(
              downloadLocation,
              queryParameters: {'client_id': _accessKey},
            )
            .ignore();
      }

      await _writeCache(query, photo);
      return photo;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403 || status == 429) {
        _blockedUntil = DateTime.now().add(_rateLimitBackoff);
      }
      debugPrint('[UnsplashService] Failed to fetch photo: ${e.message}');
      return null;
    } catch (e) {
      debugPrint('[UnsplashService] Unknown error: $e');
      return null;
    }
  }

  Future<UnsplashPhoto?> _readCache(String query) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_cachePrefix$query');
      if (raw == null) return null;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final savedAt = DateTime.tryParse(json['savedAt'] as String? ?? '');
      if (savedAt == null || DateTime.now().difference(savedAt) > _cacheTtl) {
        return null;
      }
      return UnsplashPhoto.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCache(String query, UnsplashPhoto photo) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_cachePrefix$query',
        jsonEncode({
          ...photo.toJson(),
          'savedAt': DateTime.now().toIso8601String(),
        }),
      );
    } catch (_) {
      // Cache is best-effort.
    }
  }
}

final unsplashServiceProvider = Provider<UnsplashService>((ref) {
  return UnsplashService();
});
