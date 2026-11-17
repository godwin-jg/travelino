/// Credit for a photo whose licence requires attribution: a Wikimedia Commons
/// file (CC BY / CC BY-SA) shown for a place from Travelino's OSM-derived
/// places table. Rendered as `Photo: <author>, <license> · Wikimedia Commons`
/// linking to the file page (see `PhotoCreditLabel`).
class PhotoCredit {
  const PhotoCredit({this.author, this.license, this.licenseUrl, this.pageUrl});

  /// A credit for a Commons image we only have the URL of (e.g. a stop's
  /// stored photo): it links to the file page, which lists the author and
  /// licence. Null when [imageUrl] is not a Commons image.
  static PhotoCredit? forCommonsImage(String? imageUrl) {
    final page = CommonsUrls.filePageFor(imageUrl);
    return page == null ? null : PhotoCredit(pageUrl: page);
  }

  /// Plain-text author (the import strips Commons' HTML).
  final String? author;

  /// Licence short name, e.g. "CC BY-SA 4.0" or "Public domain".
  final String? license;
  final String? licenseUrl;

  /// The Commons file page: author, licence and the full-size original.
  final String? pageUrl;

  bool get isEmpty =>
      _blank(author) && _blank(license) && _blank(licenseUrl) && _blank(pageUrl);

  /// `Photo: <author>, <license> · Wikimedia Commons` (parts that are
  /// unknown are left out).
  String get text {
    final parts = [
      if (!_blank(author)) author!.trim(),
      if (!_blank(license)) license!.trim(),
    ];
    return parts.isEmpty
        ? 'Photo: Wikimedia Commons'
        : 'Photo: ${parts.join(', ')} · Wikimedia Commons';
  }

  /// Where tapping the credit goes: the file page, else the licence.
  String? get linkUrl => _blank(pageUrl)
      ? (_blank(licenseUrl) ? null : licenseUrl!.trim())
      : pageUrl!.trim();

  /// Lenient: unknown or malformed values are dropped. Null for a missing or
  /// empty credit.
  static PhotoCredit? fromJson(Object? json) {
    if (json is! Map) return null;
    final credit = PhotoCredit(
      author: _str(json['author']),
      license: _str(json['license']),
      licenseUrl: _str(json['licenseUrl'] ?? json['license_url']),
      pageUrl: _str(json['pageUrl'] ?? json['page_url']),
    );
    return credit.isEmpty ? null : credit;
  }

  Map<String, dynamic> toJson() => {
        'author': ?author,
        'license': ?license,
        'licenseUrl': ?licenseUrl,
        'pageUrl': ?pageUrl,
      };

  @override
  bool operator ==(Object other) =>
      other is PhotoCredit &&
      other.author == author &&
      other.license == license &&
      other.licenseUrl == licenseUrl &&
      other.pageUrl == pageUrl;

  @override
  int get hashCode => Object.hash(author, license, licenseUrl, pageUrl);

  @override
  String toString() => 'PhotoCredit($text)';

  static bool _blank(String? s) => s == null || s.trim().isEmpty;

  static String? _str(Object? value) {
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }
}

/// Wikimedia Commons image URLs (thumbnails the import stores, or originals).
class CommonsUrls {
  CommonsUrls._();

  static const _imageHosts = {'upload.wikimedia.org', 'thumb.wikimedia.org'};

  /// Whether [url] is an image served by Wikimedia Commons.
  static bool isCommonsImage(String? url) => _commonsFileName(url) != null;

  /// The Commons file page for an image URL such as
  /// `https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/X.jpg/800px-X.jpg`
  /// or `https://upload.wikimedia.org/wikipedia/commons/a/ab/X.jpg`, i.e.
  /// `https://commons.wikimedia.org/wiki/File:X.jpg`. Null for other URLs.
  static String? filePageFor(String? imageUrl) {
    final file = _commonsFileName(imageUrl);
    return file == null ? null : 'https://commons.wikimedia.org/wiki/File:$file';
  }

  /// The (still percent-encoded) file name in a Commons image URL.
  static String? _commonsFileName(String? url) {
    if (url == null) return null;
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !_imageHosts.contains(uri.host)) return null;
    // /wikipedia/commons/[thumb/]<a>/<ab>/<File>[/<W>px-<File>]
    final segments = uri.pathSegments;
    if (segments.length < 5 ||
        segments[0] != 'wikipedia' ||
        segments[1] != 'commons') {
      return null;
    }
    final isThumb = segments[2] == 'thumb';
    final index = isThumb ? 5 : 4;
    if (segments.length <= index) return null;
    final name = segments[index];
    if (name.isEmpty) return null;
    // pathSegments are decoded; re-encode for the page URL.
    return Uri.encodeComponent(name).replaceAll('%20', '_');
  }
}
