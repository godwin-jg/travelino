import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

class QuickAccessRow extends StatelessWidget {
  const QuickAccessRow({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _QuickActionItem(
            icon: Icons.explore_rounded,
            label: 'Explore',
            color: const Color(0xFF4CAF50), // Greenish
            onTap: () => context.push('/explore'),
          ),
          _QuickActionItem(
            icon: Icons.auto_stories_rounded,
            label: 'Memories',
            color: const Color(0xFFFF9800), // Orange
            onTap: () => context.push('/memories'),
          ),
          _QuickActionItem(
            icon: Icons.directions_car_rounded,
            label: 'Vehicles',
            color: const Color(0xFF2196F3), // Blue
            onTap: () => context.push('/vehicles'),
          ),
          _QuickActionItem(
            icon: Icons.person_rounded,
            label: 'Profile',
            color: const Color(0xFF9C27B0), // Purple
            onTap: () => context.push('/profile'),
          ),
        ],
      ),
    );
  }
}

class _QuickActionItem extends StatelessWidget {
  const _QuickActionItem({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: color, size: 28),
          ),
          const SizedBox(height: 8),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}
