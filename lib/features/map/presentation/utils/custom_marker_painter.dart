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

    // Divide physical pixel width by dps so Google Maps renders the bitmap
    // at the correct logical size. Without this, a 300px image on a 3× screen
    // is placed at 300 logical pixels → GPU upscales to 900 physical → blurry.
    return BitmapDescriptor.bytes(
      bytes.buffer.asUint8List(),
      width: totalWidth / (devicePixelRatio * scale),
    );
  }

  /// Creates a clean map marker with:
  ///   - A colored dot + place name (always shown)
  ///   - An optional compact info chip below (ETA / price) rendered as a
  ///     rounded pill with a frosted background so it doesn't clash with
  ///     Google Maps labels.
  static Future<BitmapDescriptor> createCategoryPill({
    required String name,
    required String? category,
    String? subtitle,
    bool isSelected = false,
    double devicePixelRatio = 2.0,
    double scale = 1.0,
  }) async {
    final label = name.length > 20 ? '${name.substring(0, 17)}...' : name;
    final accentColor = isSelected ? AppTheme.limeGreen : categoryColor(category);
    final textColor = Colors.white;

    final dps = devicePixelRatio * scale;
    final dotSize = 8.0 * dps;
    final dotGap = 6.0 * dps;
    final paddingH = 6.0 * dps;
    final paddingV = 4.0 * dps;

    // ── Name text ──────────────────────────────────────────────────────────
    final namePainter = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: textColor,
          fontSize: 9.2 * dps,
          fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    namePainter.layout();

    // ── Subtitle chip (compact pill) ───────────────────────────────────────
    final subtitleTrimmed = subtitle?.trim();
    final hasSubtitle = subtitleTrimmed != null && subtitleTrimmed.isNotEmpty;

    TextPainter? chipTextPainter;
    double chipWidth = 0;
    double chipHeight = 0;
    final chipPaddingH = 5.0 * dps;
    final chipPaddingV = 2.0 * dps;
    final chipGap = 3.0 * dps; // vertical gap between name and chip
    final chipRadius = 6.0 * dps;

    if (hasSubtitle) {
      final chipLabel = subtitleTrimmed.length > 24
          ? '${subtitleTrimmed.substring(0, 21)}...'
          : subtitleTrimmed;

      chipTextPainter = TextPainter(
        text: TextSpan(
          text: chipLabel,
          style: TextStyle(
            color: Colors.white,
            fontSize: 7.5 * dps,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.1 * dps,
          ),
        ),
        textDirection: TextDirection.ltr,
      );
      chipTextPainter.layout();

      chipWidth = chipTextPainter.width + chipPaddingH * 2;
      chipHeight = chipTextPainter.height + chipPaddingV * 2;
    }

    // ── Canvas sizing ─────────────────────────────────────────────────────
    final nameRowWidth = dotSize + dotGap + namePainter.width;
    final totalWidth = [nameRowWidth, chipWidth].reduce((a, b) => a > b ? a : b) + paddingH * 2;
    final totalHeight = paddingV
        + namePainter.height
        + (hasSubtitle ? chipGap + chipHeight : 0)
        + paddingV;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, totalWidth, totalHeight),
    );

    // ── Category dot ──────────────────────────────────────────────────────
    final dotCenter = Offset(
      paddingH + dotSize / 2,
      paddingV + (namePainter.height / 2),
    );

    // ── Name row background chip (improves readability over map labels) ──
    final nameChipRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        paddingH * 0.35,
        paddingV * 0.35,
        nameRowWidth + paddingH * 1.3,
        namePainter.height + paddingV * 1.25,
      ),
      Radius.circular(8.0 * dps),
    );
    canvas.drawRRect(
      nameChipRect,
      Paint()..color = const Color(0xD9161A2E),
    );
    canvas.drawRRect(
      nameChipRect,
      Paint()
        ..color = isSelected
            ? accentColor.withAlpha(180)
            : Colors.white.withAlpha(70)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7 * dps,
    );

    if (isSelected) {
      canvas.drawCircle(
        dotCenter,
        dotSize / 2 + 2 * dps,
        Paint()
          ..color = accentColor.withAlpha(100)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2.0 * dps),
      );
    }
    canvas.drawCircle(dotCenter, dotSize / 2, Paint()..color = accentColor);

    // ── Name text ─────────────────────────────────────────────────────────
    final textX = paddingH + dotSize + dotGap;
    namePainter.paint(canvas, Offset(textX, paddingV));

    // ── Subtitle chip ─────────────────────────────────────────────────────
    if (hasSubtitle && chipTextPainter != null) {
      final chipY = paddingV + namePainter.height + chipGap;
      // Left-align chip with name text to avoid visual jitter.
      final chipX = textX;

      // Frosted dark background pill
      final chipBgRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(chipX, chipY, chipWidth, chipHeight),
        Radius.circular(chipRadius),
      );

      // Dark semi-transparent background
      canvas.drawRRect(
        chipBgRect,
        Paint()..color = const Color(0xCC1A1A2E), // ~80% opacity dark
      );

      // Subtle accent border
      canvas.drawRRect(
        chipBgRect,
        Paint()
          ..color = accentColor.withAlpha(isSelected ? 160 : 80)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8 * dps,
      );

      chipTextPainter.paint(
        canvas,
        Offset(chipX + chipPaddingH, chipY + chipPaddingV),
      );
    }

    final picture = recorder.endRecording();
    final image = await picture.toImage(totalWidth.ceil(), totalHeight.ceil());
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) return BitmapDescriptor.defaultMarker;

    return BitmapDescriptor.bytes(
      bytes.buffer.asUint8List(),
      width: totalWidth / dps,
    );
  }
}
