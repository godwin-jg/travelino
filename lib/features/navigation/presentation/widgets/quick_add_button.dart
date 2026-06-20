import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/analytics.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/navigation/presentation/providers/navigation_providers.dart';

class QuickAddButton extends ConsumerWidget {
  const QuickAddButton({
    super.key,
    required this.category,
    required this.icon,
    required this.label,
  });

  final String category;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isProcessing = ref.watch(
      navigationNotifierProvider.select((s) => s.isProcessing),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: isProcessing ? null : () => _onTap(context, ref),
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: const Color(0xFF2A2A40),
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.15),
                width: 1.5,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.3),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Icon(icon, color: Colors.white, size: 30),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.7),
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }

  Future<void> _onTap(BuildContext context, WidgetRef ref) async {
    HapticFeedback.mediumImpact();

    final position = ref.read(currentPositionProvider).valueOrNull;
    if (position == null) {
      _showSnackBar(context, 'Waiting for location...');
      return;
    }

    final placesService = ref.read(placesServiceProvider);

    _showSnackBar(context, 'Searching for nearby $label...');

    try {
      final results = await placesService.searchNearby(
        lat: position.latitude,
        lng: position.longitude,
        radius: 5000,
        category: category,
      );

      if (results.isEmpty) {
        if (context.mounted) {
          _showSnackBar(context, 'No $label found within 5 km');
        }
        return;
      }

      final place = results.first;
      if (context.mounted) {
        _showConfirmationSheet(context, ref, place);
      }
    } catch (e) {
      if (context.mounted) {
        _showSnackBar(context, 'Failed to search: ${e.toString()}');
      }
    }
  }

  void _showConfirmationSheet(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> place,
  ) {
    final name = place['name'] as String? ?? category;
    final vicinity = place['vicinity'] as String? ?? '';
    final rating = (place['rating'] as num?)?.toDouble();

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.all(24),
        decoration: const BoxDecoration(
          color: Color(0xFF1A1A2E),
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: const Color(0xFF4FC3F7).withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(icon, color: const Color(0xFF4FC3F7), size: 24),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (vicinity.isNotEmpty)
                          Text(
                            vicinity,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 14,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (rating != null) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Icon(Icons.star_rounded, color: Color(0xFFFFCA28), size: 20),
                    const SizedBox(width: 4),
                    Text(
                      rating.toStringAsFixed(1),
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                      ),
                      child: const Text(
                        'Cancel',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 18,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: FilledButton(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        HapticFeedback.heavyImpact();
                        final notifier = ref.read(navigationNotifierProvider.notifier);
                        final stop = await notifier.addQuickStopFromPlace(place);
                        if (stop != null) {
                          Analytics.placeAdded(
                            tripId: stop.tripId,
                            source: 'quick_add',
                            placeName: stop.name,
                            category: stop.category,
                          );
                        }
                        if (context.mounted && stop != null) {
                          _showSnackBar(context, '${stop.name} added to trip!');
                        }
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF4FC3F7),
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: const Text(
                        'Add Stop',
                        style: TextStyle(
                          color: Color(0xFF0D0D1A),
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSnackBar(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, style: const TextStyle(fontSize: 16)),
        backgroundColor: const Color(0xFF2A2A40),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        duration: const Duration(seconds: 2),
      ),
    );
  }
}
