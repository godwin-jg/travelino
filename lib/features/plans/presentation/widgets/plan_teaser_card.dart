import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';

/// Emoji-forward card for the home "Ideas for {City}" row. Displays a high-quality
/// Unsplash photo matching the trip's theme, and falls back to a beautiful local
/// category image if the network image is missing or loading.
class PlanTeaserCard extends StatelessWidget {
  const PlanTeaserCard({super.key, required this.teaser});

  final PlanTeaser teaser;

  String _getFallbackAsset(String category) {
    switch (category.toLowerCase()) {
      case 'food':
        return 'assets/explore/vibe_foodie.jpg';
      case 'nature':
        return 'assets/explore/vibe_nature.jpg';
      case 'culture':
      case 'heritage':
        return 'assets/explore/vibe_heritage.jpg';
      case 'adventure':
        return 'assets/explore/vibe_adventure.jpg';
      case 'relaxation':
      case 'spiritual':
        return 'assets/explore/vibe_spiritual.jpg';
      default:
        return 'assets/explore/vibe_scenic.jpg';
    }
  }

  @override
  Widget build(BuildContext context) {
    final fallbackAsset = _getFallbackAsset(teaser.vibeCategory);

    return SizedBox(
      width: 220,
      child: Material(
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        elevation: 0,
        child: InkWell(
          onTap: () => context.push('/plans/teaser', extra: teaser),
          child: Ink(
            color: Colors.black,
            child: Stack(
              children: [
                // Photo layer (Unsplash network image with local fallback asset, or local fallback directly)
                Positioned.fill(
                  child: teaser.imageUrl != null
                      ? CachedNetworkImage(
                          imageUrl: teaser.imageUrl!,
                          fit: BoxFit.cover,
                          placeholder: (context, url) => Image.asset(
                            fallbackAsset,
                            fit: BoxFit.cover,
                          ),
                          errorWidget: (context, url, error) => Image.asset(
                            fallbackAsset,
                            fit: BoxFit.cover,
                          ),
                        )
                      : Image.asset(
                          fallbackAsset,
                          fit: BoxFit.cover,
                        ),
                ),
                // Gradient scrim overlay for text readability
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
