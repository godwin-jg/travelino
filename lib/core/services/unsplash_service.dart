import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class UnsplashService {
  UnsplashService({Dio? dio})
      : _dio = dio ?? Dio() {
    _accessKey = dotenv.env['UNSPLASH_ACCESS_KEY'] ?? '';
  }

  final Dio _dio;
  late final String _accessKey;

  static const _baseUrl = 'https://api.unsplash.com/photos/random';

  Future<String?> getRandomPhotoUrl({required String query}) async {
    if (_accessKey.isEmpty) {
      debugPrint('[UnsplashService] Missing UNSPLASH_ACCESS_KEY, skipping photo fetch.');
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

      final urls = response.data?['urls'] as Map<String, dynamic>?;
      // 'regular' is good quality for our home teaser cards.
      return urls?['regular'] as String?;
    } on DioException catch (e) {
      debugPrint('[UnsplashService] Failed to fetch photo: ${e.message}');
      return null;
    } catch (e) {
      debugPrint('[UnsplashService] Unknown error: $e');
      return null;
    }
  }
}

final unsplashServiceProvider = Provider<UnsplashService>((ref) {
  return UnsplashService();
});
