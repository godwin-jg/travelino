import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/theme/category_colors.dart';

class CustomMarkerPainter {
  static const _borderDefault = Color(0xFFECECE8);

  static Future<BitmapDescriptor> createPricePill({
    required String price,
    bool isSelected = false,
    double devicePixelRatio = 2.0,
  }) async {
    final bgColor = isSelected ? AppTheme.teal : Colors.white;
    final textColor = isSelected ? Colors.white : AppTheme.ink;
    final borderColor = isSelected ? AppTheme.mustard : _borderDefault;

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

    final bgPaint = Paint()..color = bgColor;
    final pillRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, pillWidth, pillHeight),
      Radius.circular(radius),
    );
    canvas.drawRRect(pillRect, bgPaint);

    final borderPaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0 * devicePixelRatio;
    canvas.drawRRect(pillRect, borderPaint);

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
    final bgColor = isSelected ? AppTheme.teal : Colors.white;
    final textColor = isSelected ? Colors.white : AppTheme.ink;
    final accentColor = isSelected ? AppTheme.mustard : categoryColor(category);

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
      ..color = isSelected ? AppTheme.mustard : _borderDefault
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0 * devicePixelRatio;
    canvas.drawRRect(pillRect, borderPaint);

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

    final dotPaint = Paint()..color = accentColor;
    final dotCenter = Offset(paddingH + dotSize / 2, pillHeight / 2);
    canvas.drawCircle(dotCenter, dotSize / 2, dotPaint);

    textPainter.paint(canvas, Offset(paddingH + dotSize + dotGap, paddingV));

    final picture = recorder.endRecording();
    final image = await picture.toImage(pillWidth.ceil(), totalHeight.ceil());
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) return BitmapDescriptor.defaultMarker;

    return BitmapDescriptor.bytes(bytes.buffer.asUint8List());
  }
}
