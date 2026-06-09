import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';

/// Emoji-forward card for the home "Ideas for {City}" row. These are cheap,
/// AI-generated trip ideas with no itinerary yet — tapping runs the auto-pilot
/// generator. Visually distinct from the photo-based curated cards.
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
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: colors,
              ),
            ),
            child: Padding(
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
          ),
        ),
      ),
    );
  }
}
