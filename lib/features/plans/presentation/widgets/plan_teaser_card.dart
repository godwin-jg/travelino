import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';

/// Shared dimensions for the home "Ideas from {City}" carousel so the card, the
/// loading skeleton, the "More ideas" tile and the row height stay in sync.
const double kPlanTeaserCardWidth = 158;
const double kPlanTeaserCardHeight = 248;

/// Portrait "story-style" card for the home "Ideas for {City}" row.
/// Distinctly different aspect ratio to break carousel fatigue.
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
      width: kPlanTeaserCardWidth,
      child: Material(
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        elevation: 0,
        child: InkWell(
          onTap: () => context.push('/plans/teaser', extra: teaser),
          child: Ink(
            color: Colors.black,
            child: Stack(
              children: [
                // Photo layer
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
                // Gradient scrim overlay
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0.1),
                          Colors.black.withValues(alpha: 0.2),
                          Colors.black.withValues(alpha: 0.85),
                        ],
                        stops: const [0.0, 0.4, 1.0],
                      ),
                    ),
                  ),
                ),
                // Content
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Emoji at the top
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.2),
                          shape: BoxShape.circle,
                        ),
                        child: Text(teaser.emoji, style: const TextStyle(fontSize: 22)),
                      ),
                      const Spacer(),
                      // Destination — so the idea always names where it goes.
                      if (teaser.cityName.isNotEmpty)
                        Row(
                          children: [
                            const Icon(Icons.place_rounded,
                                size: 12, color: Colors.white),
                            const SizedBox(width: 2),
                            Expanded(
                              child: Text(
                                teaser.cityName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.92),
                                  fontWeight: FontWeight.w700,
                                  fontSize: 11,
                                  letterSpacing: 0.1,
                                ),
                              ),
                            ),
                          ],
                        ),
                      const SizedBox(height: 3),
                      // Title — the hook
                      Text(
                        teaser.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                          height: 1.15,
                          letterSpacing: -0.2,
                        ),
                      ),
                      // Highlights — the specific places/experiences to see.
                      if (teaser.highlights.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          teaser.highlights.take(3).join('  ·  '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.78),
                            fontSize: 10.5,
                            height: 1.2,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      // Duration pill
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '${teaser.durationDays} ${teaser.durationDays == 1 ? 'day' : 'days'}',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.95),
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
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
