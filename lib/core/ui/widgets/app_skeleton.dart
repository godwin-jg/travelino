import 'package:flutter/material.dart';
import 'package:travelino/core/ui/durations.dart';
import 'package:travelino/core/ui/radii.dart';

/// Simple shimmer-free skeleton placeholder. A subtle pulsing opacity keeps
/// the UI feeling alive without the heavier shimmer dependency.
class AppSkeleton extends StatefulWidget {
  const AppSkeleton({
    super.key,
    this.width,
    this.height = 16,
    this.borderRadius,
    this.circle = false,
  });

  /// Short convenience for circular avatars / thumbnails.
  const AppSkeleton.circle({super.key, required double size})
      : width = size,
        height = size,
        borderRadius = null,
        circle = true;

  final double? width;
  final double height;
  final BorderRadius? borderRadius;
  final bool circle;

  @override
  State<AppSkeleton> createState() => _AppSkeletonState();
}

class _AppSkeletonState extends State<AppSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: AppDurations.xSlow * 2,
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final base = cs.surfaceContainerHighest;
    final highlight = cs.surfaceContainerLow;

    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) {
        final color = Color.lerp(base, highlight, _c.value)!;
        return Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            color: color,
            shape: widget.circle ? BoxShape.circle : BoxShape.rectangle,
            borderRadius: widget.circle
                ? null
                : (widget.borderRadius ?? AppRadii.brSm),
          ),
        );
      },
    );
  }
}
