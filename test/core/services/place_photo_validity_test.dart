import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/app_image_cache.dart';

import '../../support/api_proxy_fakes.dart';

/// What the HTTP client hands back after following a Place Photo's 302 to
/// lh3.googleusercontent.com: FIFE's `max-age=86400`, i.e. valid for 24 h.
class _FakeResponse implements FileServiceResponse {
  _FakeResponse({this.statusCode = 200})
      : validTill = DateTime.now().add(const Duration(seconds: 86400));

  @override
  final int statusCode;
  @override
  final DateTime validTill;
  @override
  Stream<List<int>> get content => Stream.value(const [1, 2, 3]);
  @override
  int? get contentLength => 3;
  @override
  String? get eTag => '"v1"';
  @override
  String get fileExtension => '.jpg';
}

class _RecordingFileService extends FileService {
  _RecordingFileService({this.statusCode = 200});

  final int statusCode;
  final requested = <String>[];
  final sentHeaders = <Map<String, String>?>[];
  late _FakeResponse last;

  @override
  Future<FileServiceResponse> get(String url,
      {Map<String, String>? headers}) async {
    requested.add(url);
    sentHeaders.add(headers);
    return last = _FakeResponse(statusCode: statusCode);
  }
}

void main() {
  setUpAll(() {
    // Direct mode (debug builds only): the key from .env.direct is injected. Proxy
    // mode is covered in place_photo_proxy_test.dart.
    useDirectMode(mapsKey: 'TESTKEY');
  });

  group('KeyInjectingFileService', () {
    test('a Place Photo with max-age=86400 stays valid for placePhotoMaxAge',
        () async {
      final inner = _RecordingFileService();
      final service = KeyInjectingFileService(delegate: inner);
      final url = PlacePhotoUrls.build('ref123');

      final before = DateTime.now();
      final response = await service.get(url);
      final after = DateTime.now();

      final horizon = AppImageCacheManager.placePhotoMaxAge;
      expect(horizon, greaterThanOrEqualTo(const Duration(days: 7)));
      expect(response.validTill.isBefore(before.add(horizon)), isFalse);
      expect(response.validTill.isAfter(after.add(horizon)), isFalse);
      expect(response.validTill.isAfter(inner.last.validTill), isTrue);
    });

    test('keeps status, content, length, eTag and extension', () async {
      final service = KeyInjectingFileService(
          delegate: _RecordingFileService(statusCode: 304));
      final response = await service.get(PlacePhotoUrls.build('ref123'));

      expect(response.statusCode, 304);
      expect(response.contentLength, 3);
      expect(response.eTag, '"v1"');
      expect(response.fileExtension, '.jpg');
      expect(await response.content.toList(), [
        [1, 2, 3]
      ]);
    });

    test('injects the key and forwards headers', () async {
      final inner = _RecordingFileService();
      final service = KeyInjectingFileService(delegate: inner);
      await service.get(PlacePhotoUrls.build('ref123'),
          headers: {'If-None-Match': '"v1"'});

      final uri = Uri.parse(inner.requested.single);
      expect(uri.queryParameters['key'], 'TESTKEY');
      expect(uri.queryParameters['photo_reference'], 'ref123');
      expect(inner.sentHeaders.single, {'If-None-Match': '"v1"'});
    });

    test('leaves other URLs and their Cache-Control expiry alone', () async {
      final inner = _RecordingFileService();
      final service = KeyInjectingFileService(delegate: inner);
      const url = 'https://images.unsplash.com/photo-1?w=1080';

      final response = await service.get(url);

      expect(inner.requested.single, url);
      expect(identical(response, inner.last), isTrue);
    });
  });
}
