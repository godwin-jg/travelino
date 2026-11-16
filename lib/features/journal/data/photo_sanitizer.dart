import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

/// Photo bytes that are safe to put in a public bucket, and the file
/// extension that matches them.
class SanitizedPhoto {
  const SanitizedPhoto(this.bytes, this.extension);

  final Uint8List bytes;

  /// `jpg` or `png`. Storage infers the content type from it.
  final String extension;
}

/// The photo couldn't be read, so it wasn't uploaded.
class UnsupportedPhotoException implements Exception {
  const UnsupportedPhotoException();

  @override
  String toString() => "This photo's format isn't supported. "
      'Try another photo.';
}

/// Removes location (EXIF GPS) and every other piece of embedded metadata
/// from a photo before it is uploaded to a public bucket.
///
/// The picker can't be trusted with this: image_picker_android ignores
/// `requestFullMetadata: false`, and when it resizes a photo it copies the
/// original's EXIF, GPS tags included, into the new file.
///
/// JPEG and PNG are cleaned without re-encoding (see [stripPhotoMetadata]).
/// Anything else (HEIC, WebP, GIF, a JPEG too damaged to parse) is decoded
/// and re-encoded as PNG, which carries no metadata at all.
Future<SanitizedPhoto> sanitizePhoto(Uint8List bytes) async {
  final stripped = stripPhotoMetadata(bytes);
  if (stripped != null) return stripped;
  return _reencodeAsPng(bytes);
}

Future<SanitizedPhoto> _reencodeAsPng(Uint8List bytes) async {
  final ui.Codec codec;
  try {
    codec = await ui.instantiateImageCodec(bytes);
  } catch (e) {
    debugPrint('Photo could not be decoded: $e');
    throw const UnsupportedPhotoException();
  }
  try {
    // The decoder applies any EXIF orientation, so the pixels come out
    // upright and nothing else needs to survive.
    final frame = await codec.getNextFrame();
    final image = frame.image;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw const UnsupportedPhotoException();
      return SanitizedPhoto(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        'png',
      );
    } finally {
      image.dispose();
    }
  } on UnsupportedPhotoException {
    rethrow;
  } catch (e) {
    debugPrint('Photo could not be re-encoded: $e');
    throw const UnsupportedPhotoException();
  } finally {
    codec.dispose();
  }
}

/// Copies a JPEG or PNG without its metadata, or returns null when [bytes]
/// is neither or can't be parsed (callers then re-encode the image).
///
/// Only what is needed to draw the image is kept: the image data itself,
/// the colour profile, and the EXIF orientation (as a fresh one-tag EXIF
/// block, because image_picker keeps the camera's pixels unrotated and
/// relies on that tag). Everything else goes: EXIF (GPS, camera serials,
/// timestamps, embedded thumbnails), XMP, IPTC, comments, PNG text chunks,
/// and data appended after the image (e.g. motion-photo videos).
@visibleForTesting
SanitizedPhoto? stripPhotoMetadata(Uint8List bytes) {
  if (_isJpeg(bytes)) {
    final out = _stripJpeg(bytes);
    return out == null ? null : SanitizedPhoto(out, 'jpg');
  }
  if (_isPng(bytes)) {
    final out = _stripPng(bytes);
    return out == null ? null : SanitizedPhoto(out, 'png');
  }
  return null;
}

// ── JPEG ─────────────────────────────────────────────────────────────────

bool _isJpeg(Uint8List b) =>
    b.length >= 4 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF;

const _app0 = 0xE0;
const _app1 = 0xE1;
const _app2 = 0xE2;
const _app14 = 0xEE;
const _com = 0xFE;
const _sos = 0xDA;
const _eoi = 0xD9;

bool _startsWith(Uint8List data, String prefix) {
  if (data.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (data[i] != prefix.codeUnitAt(i)) return false;
  }
  return true;
}

/// Walks the marker segments up to EOI. Returns null on a structure it
/// doesn't understand, so nothing unparsed is ever passed through.
Uint8List? _stripJpeg(Uint8List b) {
  final segments = <Uint8List>[];
  int? orientation;
  var firstIsJfif = false;
  var sawScan = false;
  var pos = 2; // after SOI

  while (pos < b.length) {
    if (b[pos] != 0xFF) return null;
    // Any marker may be preceded by 0xFF fill bytes.
    var m = pos + 1;
    while (m < b.length && b[m] == 0xFF) {
      m++;
    }
    if (m >= b.length) return null;
    final marker = b[m];
    pos = m + 1;

    if (marker == _eoi) break; // drops anything appended after the image
    if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
      segments.add(Uint8List.fromList([0xFF, marker]));
      continue;
    }
    if (marker == 0x00 || marker == 0xD8) return null;

    if (pos + 2 > b.length) return null;
    final length = (b[pos] << 8) | b[pos + 1];
    if (length < 2 || pos + length > b.length) return null;
    final segment = Uint8List.sublistView(b, pos - 2, pos + length);
    final payload = Uint8List.sublistView(b, pos + 2, pos + length);
    pos += length;

    if ((marker >= _app0 && marker <= 0xEF) || marker == _com) {
      switch (marker) {
        case _app0 when _startsWith(payload, 'JFIF\x00') && payload.length >= 14:
          // JFIF header without its optional thumbnail.
          final jfif = payload.sublist(0, 14);
          jfif[12] = 0;
          jfif[13] = 0;
          if (segments.isEmpty) firstIsJfif = true;
          segments.add(Uint8List.fromList([0xFF, _app0, 0, 16, ...jfif]));
        case _app1 when _startsWith(payload, 'Exif\x00\x00'):
          orientation ??=
              _exifOrientation(Uint8List.sublistView(payload, 6));
        case _app2 when _startsWith(payload, 'ICC_PROFILE\x00'):
          segments.add(segment);
        case _app14 when _startsWith(payload, 'Adobe'):
          // Colour transform flags, needed to decode some JPEGs correctly.
          segments.add(segment);
        default:
          // XMP, IPTC, MPF, maker blocks, comments, JFXX thumbnails...
          break;
      }
      continue;
    }

    segments.add(segment);
    if (marker != _sos) continue;

    // Entropy-coded scan data runs to the next marker. Inside it, 0xFF is
    // followed by a stuffed 0x00, a restart marker, or more 0xFF fill.
    sawScan = true;
    var i = pos;
    while (i < b.length) {
      if (b[i] == 0xFF && i + 1 < b.length) {
        final next = b[i + 1];
        if (next == 0x00 || (next >= 0xD0 && next <= 0xD7)) {
          i += 2;
          continue;
        }
        if (next != 0xFF) break;
      }
      i++;
    }
    segments.add(Uint8List.sublistView(b, pos, i));
    pos = i;
  }

  if (!sawScan) return null;

  final out = BytesBuilder(copy: false)..add(const [0xFF, 0xD8]);
  var rest = 0;
  if (firstIsJfif) out.add(segments[rest++]);
  if (orientation != null && orientation != 1) {
    out.add(_orientationOnlyExif(orientation));
  }
  for (; rest < segments.length; rest++) {
    out.add(segments[rest]);
  }
  out.add(const [0xFF, _eoi]);
  return out.takeBytes();
}

/// The Orientation tag (0x0112) of IFD0 in a TIFF-structured EXIF block, or
/// null if it's absent or unreadable.
int? _exifOrientation(Uint8List tiff) {
  if (tiff.length < 8) return null;
  final bool little;
  if (tiff[0] == 0x49 && tiff[1] == 0x49) {
    little = true;
  } else if (tiff[0] == 0x4D && tiff[1] == 0x4D) {
    little = false;
  } else {
    return null;
  }
  int u16(int o) =>
      little ? tiff[o] | (tiff[o + 1] << 8) : (tiff[o] << 8) | tiff[o + 1];
  int u32(int o) => little
      ? tiff[o] | (tiff[o + 1] << 8) | (tiff[o + 2] << 16) | (tiff[o + 3] << 24)
      : (tiff[o] << 24) | (tiff[o + 1] << 16) | (tiff[o + 2] << 8) | tiff[o + 3];

  if (u16(2) != 42) return null;
  final ifd = u32(4);
  if (ifd < 8 || ifd + 2 > tiff.length) return null;
  final count = u16(ifd);
  for (var k = 0; k < count; k++) {
    final entry = ifd + 2 + k * 12;
    if (entry + 12 > tiff.length) return null;
    if (u16(entry) != 0x0112) continue;
    if (u16(entry + 2) != 3) return null; // must be SHORT
    final value = u16(entry + 8);
    return value >= 1 && value <= 8 ? value : null;
  }
  return null;
}

/// An APP1 segment whose EXIF holds nothing but the Orientation tag.
Uint8List _orientationOnlyExif(int orientation) => Uint8List.fromList([
      0xFF, _app1, 0x00, 0x22, // marker, length 34
      0x45, 0x78, 0x69, 0x66, 0x00, 0x00, // "Exif\0\0"
      0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08, // big-endian TIFF
      0x00, 0x01, // one IFD0 entry
      0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, // Orientation, SHORT
      0x00, orientation, 0x00, 0x00, //
      0x00, 0x00, 0x00, 0x00, // no next IFD
    ]);

// ── PNG ──────────────────────────────────────────────────────────────────

const _pngSignature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

bool _isPng(Uint8List b) {
  if (b.length < _pngSignature.length) return false;
  for (var i = 0; i < _pngSignature.length; i++) {
    if (b[i] != _pngSignature[i]) return false;
  }
  return true;
}

/// Ancillary chunks that affect how the image is drawn. Every other
/// ancillary chunk (tEXt, zTXt, iTXt, eXIf, tIME, private ones) is dropped;
/// critical chunks are always kept.
const _keptPngChunks = {
  'tRNS', 'gAMA', 'cHRM', 'sRGB', 'iCCP', 'sBIT', 'bKGD', 'pHYs', //
  'cICP', 'mDCv', 'cLLI', // HDR colour
  'acTL', 'fcTL', 'fdAT', // animation
};

Uint8List? _stripPng(Uint8List b) {
  final out = BytesBuilder(copy: false)
    ..add(Uint8List.sublistView(b, 0, _pngSignature.length));
  var pos = _pngSignature.length;
  while (pos + 12 <= b.length) {
    final length =
        (b[pos] << 24) | (b[pos + 1] << 16) | (b[pos + 2] << 8) | b[pos + 3];
    final end = pos + 12 + length;
    if (end > b.length) return null;
    final type = String.fromCharCodes(b, pos + 4, pos + 8);
    // Bit 5 of the first type byte set = ancillary (lowercase letter).
    final critical = (b[pos + 4] & 0x20) == 0;
    if (critical || _keptPngChunks.contains(type)) {
      out.add(Uint8List.sublistView(b, pos, end));
    }
    pos = end;
    // Anything after IEND is dropped.
    if (type == 'IEND') return out.takeBytes();
  }
  return null;
}
