import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:travelino/features/plans/data/plan_template.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';

/// Large, full-width featured card for the top trending plan.
class PlanTemplateCard extends StatelessWidget {
  const PlanTemplateCard({
    super.key,
    required this.template,
    this.distanceKm,
  });

  final PlanTemplate template;
  final int? distanceKm;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final metaParts = <String>[
      if (template.durationDays != null)
        '${template.durationDays} ${template.durationDays == 1 ? 'day' : 'days'}',
      if (distanceKm != null) '$distanceKm km away',
      if (template.ratingAvg != null && template.ratingCount > 0)
        '★ ${template.ratingAvg!.toStringAsFixed(1)}',
    ];

    return Material(
      color: colorScheme.surface,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colorScheme.outlineVariant.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(24),
      ),
      child: InkWell(
        onTap: () => context.push('/plans/${template.id}', extra: template),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Hero Cover
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (template.coverImageUrl != null)
                    CachedNetworkImage(
                      imageUrl: template.coverImageUrl!,
                      fit: BoxFit.cover,
                      placeholder: (_, __) =>
                          Container(color: colorScheme.surfaceContainerHighest),
                      errorWidget: (_, __, ___) =>
                          _fallbackCover(colorScheme),
                    )
                  else
                    _fallbackCover(colorScheme),
                  // Licence credit for a Wikimedia Commons cover photo.
                  if (PhotoCreditLabel.forImageUrl(template.coverImageUrl,
                          onPhoto: true)
                      case final credit?)
                    Positioned(right: 8, bottom: 8, child: credit),
                  // Adoption social proof
                  if (template.adoptionCount > 0)
                    Positioned(
                      top: 12,
                      left: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          '🧭 ${template.adoptionCount} travelers used this',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // Content
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    template.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                    ),
                  ),
                  if (metaParts.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      metaParts.join('  •  '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (template.summary != null && template.summary!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      template.summary!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fallbackCover(ColorScheme colorScheme) {
    return Container(
      color: colorScheme.surfaceContainerHighest,
      child: Icon(
        Icons.map_outlined,
        size: 40,
        color: colorScheme.onSurfaceVariant,
      ),
    );
  }
}

/// Compact list tile for the remaining trending plans.
class CompactPlanTemplateTile extends StatelessWidget {
  const CompactPlanTemplateTile({
    super.key,
    required this.template,
    this.distanceKm,
    this.showHub = false,
  });

  final PlanTemplate template;
  final int? distanceKm;

  /// Show the plan's hub/city in the meta line — on by default for the
  /// discovery catalog, off for the home carousel (which is already local).
  final bool showHub;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final metaParts = <String>[
      if (showHub && template.hubName.isNotEmpty) template.hubName,
      if (template.durationDays != null)
        '${template.durationDays} ${template.durationDays == 1 ? 'day' : 'days'}',
      if (distanceKm != null) '$distanceKm km away',
      if (template.ratingAvg != null && template.ratingCount > 0)
        '★ ${template.ratingAvg!.toStringAsFixed(1)}',
    ];
    final hasAuthor =
        template.authorName != null && template.authorName!.isNotEmpty;

    return InkWell(
      onTap: () => context.push('/plans/${template.id}', extra: template),
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            // Square thumbnail
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 72,
                height: 72,
                child: template.coverImageUrl != null
                    ? CachedNetworkImage(
                        imageUrl: template.coverImageUrl!,
                        fit: BoxFit.cover,
                        // The URL is the canonical (800 px) photo; decode
                        // at thumbnail size.
                        memCacheWidth:
                            (72 * MediaQuery.devicePixelRatioOf(context))
                                .round(),
                        placeholder: (_, __) =>
                            Container(color: colorScheme.surfaceContainerHighest),
                        errorWidget: (_, __, ___) => Container(
                          color: colorScheme.surfaceContainerHighest,
                          child: Icon(Icons.map_outlined, size: 24, color: colorScheme.onSurfaceVariant),
                        ),
                      )
                    : Container(
                        color: colorScheme.surfaceContainerHighest,
                        child: Icon(Icons.map_outlined, size: 24, color: colorScheme.onSurfaceVariant),
                      ),
              ),
            ),
            const SizedBox(width: 16),
            // Text Details
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    template.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (metaParts.isNotEmpty)
                    Text(
                      metaParts.join(' • '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  if (hasAuthor) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        CircleAvatar(
                          radius: 9,
                          backgroundColor: colorScheme.surfaceContainerHighest,
                          backgroundImage: template.authorAvatarUrl != null
                              ? CachedNetworkImageProvider(
                                  template.authorAvatarUrl!)
                              : null,
                          child: template.authorAvatarUrl == null
                              ? Icon(Icons.person_rounded,
                                  size: 11, color: colorScheme.onSurfaceVariant)
                              : null,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            'by ${template.authorName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (template.adoptionCount > 0) ...[
                          const SizedBox(width: 8),
                          Text(
                            '🧭 ${template.adoptionCount}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5)),
          ],
        ),
      ),
    );
  }
}
