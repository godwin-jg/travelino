import 'dart:math';
import 'package:flutter/material.dart';

/// A compass-themed loading indicator — rotates a compass needle
/// with a pulsing outer ring for a travel-app feel.
class CompassLoadingIndicator extends StatefulWidget {
  const CompassLoadingIndicator({
    super.key,
    this.size = 56,
    this.color,
  });

  final double size;
  final Color? color;

  @override
  State<CompassLoadingIndicator> createState() =>
      _CompassLoadingIndicatorState();
}

class _CompassLoadingIndicatorState extends State<CompassLoadingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? Theme.of(context).colorScheme.primary;
    final size = widget.size;

    return SizedBox(
      width: size,
      height: size,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final angle = _controller.value * 2 * pi;
          final pulse = 1.0 + 0.06 * sin(_controller.value * 2 * pi);

          return Transform.scale(
            scale: pulse,
            child: CustomPaint(
              painter: _CompassPainter(
                color: color,
                angle: angle,
              ),
            ),
          );
        },
      ),
    );
  }
}

class _CompassPainter extends CustomPainter {
  _CompassPainter({required this.color, required this.angle});

  final Color color;
  final double angle;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    // Outer ring
    final ringPaint = Paint()
      ..color = color.withAlpha(40)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    canvas.drawCircle(center, radius - 2, ringPaint);

    // Tick marks (N, E, S, W)
    final tickPaint = Paint()
      ..color = color.withAlpha(80)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i < 4; i++) {
      final a = i * pi / 2;
      final outer = Offset(
        center.dx + (radius - 2) * cos(a),
        center.dy + (radius - 2) * sin(a),
      );
      final inner = Offset(
        center.dx + (radius - 8) * cos(a),
        center.dy + (radius - 8) * sin(a),
      );
      canvas.drawLine(inner, outer, tickPaint);
    }

    // Inner circle
    final innerCirclePaint = Paint()
      ..color = color.withAlpha(15)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, radius * 0.35, innerCirclePaint);

    // Needle
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(angle);

    final needleLength = radius * 0.6;

    // North half (primary color)
    final northPath = Path()
      ..moveTo(0, -needleLength)
      ..lineTo(-4, 0)
      ..lineTo(4, 0)
      ..close();
    canvas.drawPath(
      northPath,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill,
    );

    // South half (faded)
    final southPath = Path()
      ..moveTo(0, needleLength)
      ..lineTo(-4, 0)
      ..lineTo(4, 0)
      ..close();
    canvas.drawPath(
      southPath,
      Paint()
        ..color = color.withAlpha(60)
        ..style = PaintingStyle.fill,
    );

    // Center dot
    canvas.drawCircle(
      Offset.zero,
      3,
      Paint()..color = color,
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(_CompassPainter old) => old.angle != angle;
}
