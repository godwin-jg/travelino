import 'package:flutter/material.dart';

/// Compact rating display: a star + average + optional count, e.g. "★ 4.5 (12)".
class RatingStars extends StatelessWidget {
  const RatingStars({
    super.key,
    required this.value,
    this.count,
    this.size = 14,
    this.color,
  });

  final double value;
  final int? count;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.star_rounded, size: size + 2, color: const Color(0xFFF5A623)),
        const SizedBox(width: 2),
        Text(
          value.toStringAsFixed(1),
          style: TextStyle(
            fontSize: size,
            fontWeight: FontWeight.w700,
            color: c,
          ),
        ),
        if (count != null && count! > 0) ...[
          const SizedBox(width: 3),
          Text(
            '($count)',
            style: TextStyle(fontSize: size - 1, color: c),
          ),
        ],
      ],
    );
  }
}

/// Five tappable stars for capturing a 1-5 rating.
class InteractiveStars extends StatelessWidget {
  const InteractiveStars({
    super.key,
    required this.rating,
    required this.onRate,
    this.size = 34,
  });

  final int rating; // 0 = unrated
  final ValueChanged<int> onRate;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 1; i <= 5; i++)
          IconButton(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 2),
            constraints: const BoxConstraints(),
            onPressed: () => onRate(i),
            icon: Icon(
              i <= rating ? Icons.star_rounded : Icons.star_outline_rounded,
              size: size,
              color: const Color(0xFFF5A623),
            ),
          ),
      ],
    );
  }
}
