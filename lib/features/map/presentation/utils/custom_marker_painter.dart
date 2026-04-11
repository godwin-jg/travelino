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
    double scale = 1.0,
  }) async {
    final bgColor = isSelected ? AppTheme.limeGreen : Colors.white;
    final textColor = isSelected ? AppTheme.darkGreen : AppTheme.darkGreen;
    final borderColor = isSelected ? AppTheme.limeGreen : _borderDefault;

    final fontSize = 13 * devicePixelRatio * scale;

    final textPainter = TextPainter(
      text: TextSpan(
        text: price,
        style: TextStyle(
          color: textColor,
          fontSize: fontSize,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3 * devicePixelRatio * scale,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    textPainter.layout();

    final paddingH = 12.0 * devicePixelRatio * scale;
    final paddingV = 6.0 * devicePixelRatio * scale;
    final arrowHeight = 6.0 * devicePixelRatio * scale;
    final arrowWidth = 10.0 * devicePixelRatio * scale;
    final radius = 16.0 * devicePixelRatio * scale;

    final pillWidth = textPainter.width + paddingH * 2;
    final pillHeight = textPainter.height + paddingV * 2;
    final totalHeight = pillHeight + arrowHeight;
    final totalWidth = pillWidth;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, totalWidth, totalHeight),
    );

    final shadowPaint = Paint()
      ..color = Colors.black.withAlpha(40)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, 3.0 * devicePixelRatio * scale);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 2 * devicePixelRatio * scale, pillWidth, pillHeight),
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
      ..strokeWidth = 1.0 * devicePixelRatio * scale;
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
      Paint()
        ..color = bgColor
        ..strokeWidth = 1.5 * devicePixelRatio * scale,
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
    String? subtitle,
    bool isSelected = false,
    double devicePixelRatio = 2.0,
    double scale = 1.0,
  }) async {
    final label = name.length > 20 ? '${name.substring(0, 17)}...' : name;
    final subtitleTrimmed = subtitle?.trim();
    final subtitleLabel = subtitleTrimmed == null || subtitleTrimmed.isEmpty
        ? null
        : (subtitleTrimmed.length > 34
              ? '${subtitleTrimmed.substring(0, 31)}...'
              : subtitleTrimmed);
    final bgColor = isSelected ? AppTheme.limeGreen : Colors.white;
    final textColor = isSelected ? AppTheme.darkGreen : AppTheme.darkGreen;
    final accentColor = isSelected ? AppTheme.limeGreen : categoryColor(category);

    final dotSize = 8.0 * devicePixelRatio * scale;
    final dotGap = 6.0 * devicePixelRatio * scale;

    final textPainter = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: textColor,
          fontSize: 10 * devicePixelRatio * scale,
          fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
          shadows: [
            Shadow(
              color: Colors.white.withAlpha(200),
              offset: Offset.zero,
              blurRadius: 3.5 * devicePixelRatio * scale,
            ),
            Shadow(
              color: Colors.white,
              offset: Offset.zero,
              blurRadius: 1.5 * devicePixelRatio * scale,
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    textPainter.layout();

    final subtitlePainter = TextPainter(
      text: TextSpan(
        text: subtitleLabel ?? '',
        style: TextStyle(
          color: isSelected ? AppTheme.darkGreen : AppTheme.darkGreen.withAlpha(220),
          fontSize: 8.5 * devicePixelRatio * scale,
          fontWeight: FontWeight.w600,
          shadows: [
            Shadow(
              color: Colors.white.withAlpha(180),
              offset: Offset.zero,
              blurRadius: 3.0 * devicePixelRatio * scale,
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    if (subtitleLabel != null) {
      subtitlePainter.layout();
    }

    final paddingH = 6.0 * devicePixelRatio * scale;
    final paddingV = 4.0 * devicePixelRatio * scale;
    final textGap = subtitleLabel != null ? 1.5 * devicePixelRatio * scale : 0.0;
    
    // No box background, so we just calculate bounds for the text + dot
    final textWidth = subtitleLabel != null
        ? (textPainter.width > subtitlePainter.width
              ? textPainter.width
              : subtitlePainter.width)
        : textPainter.width;
    final textHeight =
        textPainter.height +
        (subtitleLabel != null ? (textGap + subtitlePainter.height) : 0.0);

    final totalWidth = dotSize + dotGap + textWidth + paddingH * 2;
    final totalHeight = textHeight + paddingV * 2;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, totalWidth, totalHeight),
    );

    // Skip drawing Pill Background, Border and Arrow as per user request
    // Just draw the Dot and the Text labels
    
    final dotPaint = Paint()..color = accentColor;
    final dotCenter = Offset(
      paddingH + dotSize / 2,
      paddingV + (textPainter.height / 2),
    );
    
    // Subtle glow for the dot if selected
    if (isSelected) {
      canvas.drawCircle(
        dotCenter, 
        dotSize / 2 + 2 * devicePixelRatio * scale, 
        Paint()..color = accentColor.withAlpha(100)..maskFilter = MaskFilter.blur(BlurStyle.normal, 2.0 * devicePixelRatio * scale)
      );
    }
    
    canvas.drawCircle(dotCenter, dotSize / 2, dotPaint);

    final textX = paddingH + dotSize + dotGap;
    final textY = paddingV;
    textPainter.paint(canvas, Offset(textX, textY));
    if (subtitleLabel != null) {
      subtitlePainter.paint(
        canvas,
        Offset(textX, textY + textPainter.height + textGap),
      );
    }

    final picture = recorder.endRecording();
    final image = await picture.toImage(totalWidth.ceil(), totalHeight.ceil());
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) return BitmapDescriptor.defaultMarker;

    return BitmapDescriptor.bytes(bytes.buffer.asUint8List());
  }
}
