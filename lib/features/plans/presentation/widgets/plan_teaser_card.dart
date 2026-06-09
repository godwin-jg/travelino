import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';

import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';

/// Emoji-forward card for the home "Ideas for {City}" row. Displays a high-quality
/// Unsplash photo matching the trip's theme, and falls back to a large stylized
/// vector icon watermark over a gradient if the image is missing.
class PlanTeaserCard extends StatelessWidget {
  const PlanTeaserCard({super.key, required this.teaser});

  final PlanTeaser teaser;

  // A small set of warm, on-brand gradients; chosen by title hash so each card
  // in the row looks a little different but cohesive.
  static const _gradients = <List<Color>>[
    [AppTheme.terracotta, Color(0xFFB85C00)],
    [AppTheme.forestGreen, Color(0xFF005B4F)],
    [Color(0xFF3A6EA5), Color(0xFF1A3D63)],
  ];

  IconData _getCategoryIcon(String category) {
    switch (category.toLowerCase()) {
      case 'culture':
        return Icons.museum_rounded;
      case 'food':
        return Icons.restaurant_rounded;
      case 'nature':
        return Icons.landscape_rounded;
      case 'nightlife':
        return Icons.nightlife_rounded;
      case 'family':
        return Icons.family_restroom_rounded;
      case 'relaxation':
        return Icons.spa_rounded;
      case 'shopping':
        return Icons.shopping_bag_rounded;
      case 'adventure':
        return Icons.hiking_rounded;
      case 'romance':
        return Icons.favorite_rounded;
      default:
        return Icons.explore_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = _gradients[teaser.title.hashCode.abs() % _gradients.length];

    return SizedBox(
      width: 220,
      child: Material(
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        elevation: 0,
        child: InkWell(
          onTap: () => context.push('/plans/teaser', extra: teaser),
          child: Ink(
            decoration: BoxDecoration(
              gradient: teaser.imageUrl == null
                  ? LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: colors,
                    )
                  : null,
              color: teaser.imageUrl != null ? Colors.black : null,
            ),
            child: Stack(
              children: [
                if (teaser.imageUrl != null) ...[
                  Positioned.fill(
                    child: CachedNetworkImage(
                      imageUrl: teaser.imageUrl!,
                      fit: BoxFit.cover,
                      placeholder: (context, url) => Container(
                        color: Colors.black12,
                        child: const Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white30,
                            ),
                          ),
                        ),
                      ),
                      errorWidget: (context, url, error) => const SizedBox(),
                    ),
                  ),
                  Positioned.fill(
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.05),
                            Colors.black.withValues(alpha: 0.35),
                            Colors.black.withValues(alpha: 0.85),
                          ],
                          stops: const [0.0, 0.4, 1.0],
                        ),
                      ),
                    ),
                  ),
                ] else ...[
                  // Vibe Vector fallback watermark
                  Positioned(
                    right: -25,
                    bottom: -25,
                    child: Transform.rotate(
                      angle: -0.2,
                      child: Icon(
                        _getCategoryIcon(teaser.vibeCategory),
                        size: 140,
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                  ),
                ],
                // Card Content
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(teaser.emoji, style: const TextStyle(fontSize: 30)),
                      const SizedBox(height: 10),
                      Text(
                        teaser.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                          height: 1.15,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Expanded(
                        child: Text(
                          teaser.summary,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.85),
                            fontSize: 12,
                            height: 1.3,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Text(
                            '${teaser.durationDays} ${teaser.durationDays == 1 ? 'day' : 'days'}',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.9),
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.22),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  "Let's go",
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                SizedBox(width: 3),
                                Icon(Icons.arrow_forward_rounded,
                                    size: 13, color: Colors.white),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
