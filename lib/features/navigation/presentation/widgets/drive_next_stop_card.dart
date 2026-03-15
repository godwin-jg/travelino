import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/features/navigation/presentation/providers/navigation_providers.dart';
import 'package:travelino/shared/models/stop.dart';

class DriveNextStopCard extends ConsumerWidget {
  const DriveNextStopCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nextStop = ref.watch(nextStopProvider);
    final eta = ref.watch(etaProvider);
    final distanceKm = ref.watch(distanceToNextStopProvider);

    return nextStop.when(
      data: (stop) {
        if (stop == null) {
          return _buildNoStopCard();
        }
        return _buildCard(
          stop: stop,
          distance: distanceKm,
          duration: eta.valueOrNull?.duration,
        );
      },
      loading: () => _buildLoadingCard(),
      error: (e, st) => _buildNoStopCard(),
    );
  }

  Widget _buildCard({
    required Stop stop,
    double? distance,
    String? duration,
  }) {
    final distanceText = distance != null
        ? distance >= 1
            ? '${distance.toStringAsFixed(1)} km'
            : '${(distance * 1000).round()} m'
        : '--';

    final etaText = duration ?? '--';

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1A2E),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.1),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.4),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: _categoryColor(stop.category).withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  _categoryIcon(stop.category),
                  color: _categoryColor(stop.category),
                  size: 24,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'NEXT STOP',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.5),
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      stop.name,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.navigation_rounded,
                color: Color(0xFF4FC3F7),
                size: 32,
              ),
            ],
          ),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: _MetricTile(
                  label: 'DISTANCE',
                  value: distanceText,
                  icon: Icons.straighten_rounded,
                ),
              ),
              Container(
                width: 1,
                height: 48,
                color: Colors.white.withValues(alpha: 0.1),
              ),
              Expanded(
                child: _MetricTile(
                  label: 'ETA',
                  value: etaText,
                  icon: Icons.schedule_rounded,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildNoStopCard() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1A2E),
        borderRadius: BorderRadius.circular(20),
      ),
      child: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.check_circle_outline, color: Color(0xFF66BB6A), size: 48),
          SizedBox(height: 12),
          Text(
            'All stops visited!',
            style: TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: 4),
          Text(
            'You\'ve completed your trip',
            style: TextStyle(color: Colors.white70, fontSize: 16),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingCard() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1A2E),
        borderRadius: BorderRadius.circular(20),
      ),
      child: const Center(
        child: CircularProgressIndicator(
          color: Color(0xFF4FC3F7),
          strokeWidth: 3,
        ),
      ),
    );
  }

  IconData _categoryIcon(String? category) {
    return switch (category) {
      'restaurant' || 'food' || 'cafe' => Icons.restaurant_rounded,
      'gas_station' || 'petrol_station' => Icons.local_gas_station_rounded,
      'hotel' || 'lodging' => Icons.hotel_rounded,
      'temple' || 'place_of_worship' => Icons.temple_hindu_rounded,
      'museum' => Icons.museum_rounded,
      'park' => Icons.park_rounded,
      'beach' => Icons.beach_access_rounded,
      'shopping' || 'store' => Icons.shopping_bag_rounded,
      _ => Icons.place_rounded,
    };
  }

  Color _categoryColor(String? category) {
    return switch (category) {
      'restaurant' || 'food' || 'cafe' => const Color(0xFFFF7043),
      'gas_station' || 'petrol_station' => const Color(0xFFFFCA28),
      'hotel' || 'lodging' => const Color(0xFF7E57C2),
      'temple' || 'place_of_worship' => const Color(0xFFFF8A65),
      'museum' => const Color(0xFF42A5F5),
      'park' => const Color(0xFF66BB6A),
      'beach' => const Color(0xFF26C6DA),
      _ => const Color(0xFF4FC3F7),
    };
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Icon(icon, color: Colors.white38, size: 18),
        const SizedBox(height: 6),
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 26,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.5),
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.2,
          ),
        ),
      ],
    );
  }
}
