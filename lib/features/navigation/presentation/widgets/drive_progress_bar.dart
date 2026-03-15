import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/features/navigation/presentation/providers/navigation_providers.dart';

class DriveProgressBar extends ConsumerWidget {
  const DriveProgressBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remaining = ref.watch(remainingStopsProvider);
    final navState = ref.watch(navigationNotifierProvider);
    final nextStop = ref.watch(nextStopProvider).valueOrNull;

    return remaining.when(
      data: (stops) {
        if (stops.isEmpty) return const SizedBox.shrink();

        final totalStops = stops.length + navState.visitedStopIds.length;
        final visitedCount = navState.visitedStopIds.length;
        final progress = totalStops > 0 ? visitedCount / totalStops : 0.0;

        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 20),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          decoration: BoxDecoration(
            color: const Color(0xFF1A1A2E),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.08),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Stop ${visitedCount + 1} of $totalStops',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '${(progress * 100).round()}%',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.5),
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 20,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return _StopDots(
                      totalStops: totalStops,
                      visitedCount: visitedCount,
                      currentStopId: nextStop?.id,
                      visitedIds: navState.visitedStopIds,
                      maxWidth: constraints.maxWidth,
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  backgroundColor: Colors.white.withValues(alpha: 0.1),
                  valueColor: const AlwaysStoppedAnimation<Color>(
                    Color(0xFF66BB6A),
                  ),
                ),
              ),
            ],
          ),
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (e, st) => const SizedBox.shrink(),
    );
  }
}

class _StopDots extends StatelessWidget {
  const _StopDots({
    required this.totalStops,
    required this.visitedCount,
    required this.currentStopId,
    required this.visitedIds,
    required this.maxWidth,
  });

  final int totalStops;
  final int visitedCount;
  final String? currentStopId;
  final Set<String> visitedIds;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    if (totalStops == 0) return const SizedBox.shrink();

    final dotSize = 10.0;
    final currentDotSize = 14.0;
    final maxDots = (maxWidth / (dotSize + 8)).floor().clamp(0, totalStops);

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List.generate(maxDots, (index) {
        final isVisited = index < visitedCount;
        final isCurrent = index == visitedCount;

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            width: isCurrent ? currentDotSize : dotSize,
            height: isCurrent ? currentDotSize : dotSize,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isVisited
                  ? const Color(0xFF66BB6A)
                  : isCurrent
                      ? const Color(0xFF4FC3F7)
                      : Colors.white.withValues(alpha: 0.2),
              boxShadow: isCurrent
                  ? [
                      BoxShadow(
                        color: const Color(0xFF4FC3F7).withValues(alpha: 0.4),
                        blurRadius: 8,
                      ),
                    ]
                  : null,
            ),
          ),
        );
      }),
    );
  }
}
