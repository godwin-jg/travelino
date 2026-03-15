import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

class CustomMarkerPainter {
  static Future<BitmapDescriptor> createPricePill({
    required String price,
    bool isSelected = false,
    double devicePixelRatio = 2.0,
  }) async {
    final bgColor = isSelected ? const Color(0xFF138A7D) : Colors.white;
    final textColor = isSelected ? Colors.white : const Color(0xFF1D1B16);
    final borderColor = isSelected ? const Color(0xFFFFCF36) : const Color(0xFFE5E2D0);

    final textPainter = TextPainter(
      text: TextSpan(
        text: price,
        style: TextStyle(
          color: textColor,
          fontSize: 13 * devicePixelRatio,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3 * devicePixelRatio,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    textPainter.layout();

    final paddingH = 12.0 * devicePixelRatio;
    final paddingV = 6.0 * devicePixelRatio;
    final arrowHeight = 6.0 * devicePixelRatio;
    final arrowWidth = 10.0 * devicePixelRatio;
    final radius = 16.0 * devicePixelRatio;

    final pillWidth = textPainter.width + paddingH * 2;
    final pillHeight = textPainter.height + paddingV * 2;
    final totalHeight = pillHeight + arrowHeight;
    final totalWidth = pillWidth;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, totalWidth, totalHeight));

    // Shadow
    final shadowPaint = Paint()
      ..color = Colors.black.withAlpha(40)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, 3.0 * devicePixelRatio);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 2 * devicePixelRatio, pillWidth, pillHeight),
        Radius.circular(radius),
      ),
      shadowPaint,
    );

    // Pill background
    final bgPaint = Paint()..color = bgColor;
    final pillRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, pillWidth, pillHeight),
      Radius.circular(radius),
    );
    canvas.drawRRect(pillRect, bgPaint);

    // Border
    final borderPaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0 * devicePixelRatio;
    canvas.drawRRect(pillRect, borderPaint);

    // Bottom arrow
    final arrowPath = Path()
      ..moveTo(pillWidth / 2 - arrowWidth / 2, pillHeight)
      ..lineTo(pillWidth / 2, totalHeight)
      ..lineTo(pillWidth / 2 + arrowWidth / 2, pillHeight)
      ..close();
    canvas.drawPath(arrowPath, bgPaint);
    canvas.drawPath(arrowPath, borderPaint);

    // Cover the top border of the arrow with bg
    canvas.drawLine(
      Offset(pillWidth / 2 - arrowWidth / 2 + 1, pillHeight),
      Offset(pillWidth / 2 + arrowWidth / 2 - 1, pillHeight),
      Paint()..color = bgColor..strokeWidth = 1.5 * devicePixelRatio,
    );

    // Text
    textPainter.paint(canvas, Offset(paddingH, paddingV));

    final picture = recorder.endRecording();
    final image = await picture.toImage(totalWidth.ceil(), totalHeight.ceil());
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) return BitmapDescriptor.defaultMarker;

    return BitmapDescriptor.bytes(bytes.buffer.asUint8List());
  }

  static Future<BitmapDescriptor> createCategoryPill({
    required String name,
    required String? category,
    bool isSelected = false,
    double devicePixelRatio = 2.0,
  }) async {
    final label = name.length > 18 ? '${name.substring(0, 15)}...' : name;
    final bgColor = isSelected ? const Color(0xFF138A7D) : Colors.white;
    final textColor = isSelected ? Colors.white : const Color(0xFF1D1B16);
    final accentColor = isSelected ? const Color(0xFFFFCF36) : _categoryAccent(category);

    final dotSize = 8.0 * devicePixelRatio;
    final dotGap = 6.0 * devicePixelRatio;

    final textPainter = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: textColor,
          fontSize: 12 * devicePixelRatio,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    textPainter.layout();

    final paddingH = 10.0 * devicePixelRatio;
    final paddingV = 6.0 * devicePixelRatio;
    final arrowHeight = 6.0 * devicePixelRatio;
    final arrowWidth = 10.0 * devicePixelRatio;
    final radius = 14.0 * devicePixelRatio;

    final pillWidth = dotSize + dotGap + textPainter.width + paddingH * 2;
    final pillHeight = textPainter.height + paddingV * 2;
    final totalHeight = pillHeight + arrowHeight;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, pillWidth, totalHeight));

    // Shadow
    final shadowPaint = Paint()
      ..color = Colors.black.withAlpha(35)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2.5 * devicePixelRatio);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 1.5 * devicePixelRatio, pillWidth, pillHeight),
        Radius.circular(radius),
      ),
      shadowPaint,
    );

    final bgPaint = Paint()..color = bgColor;
    final pillRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, pillWidth, pillHeight),
      Radius.circular(radius),
    );
    canvas.drawRRect(pillRect, bgPaint);

    final borderPaint = Paint()
      ..color = isSelected ? const Color(0xFFFFCF36) : const Color(0xFFE5E2D0)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0 * devicePixelRatio;
    canvas.drawRRect(pillRect, borderPaint);

    // Arrow
    final arrowPath = Path()
      ..moveTo(pillWidth / 2 - arrowWidth / 2, pillHeight)
      ..lineTo(pillWidth / 2, totalHeight)
      ..lineTo(pillWidth / 2 + arrowWidth / 2, pillHeight)
      ..close();
    canvas.drawPath(arrowPath, bgPaint);
    canvas.drawPath(arrowPath, borderPaint);
    canvas.drawLine(
      Offset(pillWidth / 2 - arrowWidth / 2 + 1, pillHeight),
      Offset(pillWidth / 2 + arrowWidth / 2 - 1, pillHeight),
      Paint()..color = bgColor..strokeWidth = 1.5 * devicePixelRatio,
    );

    // Category dot
    final dotPaint = Paint()..color = accentColor;
    final dotCenter = Offset(paddingH + dotSize / 2, pillHeight / 2);
    canvas.drawCircle(dotCenter, dotSize / 2, dotPaint);

    // Name text
    textPainter.paint(canvas, Offset(paddingH + dotSize + dotGap, paddingV));

    final picture = recorder.endRecording();
    final image = await picture.toImage(pillWidth.ceil(), totalHeight.ceil());
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) return BitmapDescriptor.defaultMarker;

    return BitmapDescriptor.bytes(bytes.buffer.asUint8List());
  }

  static Color _categoryAccent(String? category) {
    return switch (category) {
      'temple' => const Color(0xFFE27D60),
      'mountain' => const Color(0xFF4CAF50),
      'beach' => const Color(0xFF138A7D),
      'waterfall' => const Color(0xFF5BA4CF),
      'museum' => const Color(0xFF9B7DB8),
      'restaurant' => const Color(0xFFE27D60),
      'hotel' => const Color(0xFF138A7D),
      'petrol_station' => const Color(0xFF7A7768),
      'viewpoint' => const Color(0xFFFFCF36),
      'park' => const Color(0xFF8BC34A),
      'cafe' => const Color(0xFF795548),
      'ev_station' => const Color(0xFF4CAF50),
      'parking' => const Color(0xFF5BA4CF),
      'market' => const Color(0xFFE27D60),
      _ => const Color(0xFF7A7768),
    };
  }
}
