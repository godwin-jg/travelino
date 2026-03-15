import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/theme/category_colors.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/widgets/squishy_button.dart';

class StopInfoCard extends ConsumerWidget {
  const StopInfoCard({
    super.key,
    required this.stop,
    required this.isInRoute,
    required this.onToggleRoute,
    required this.onGetDetails,
    required this.onDismiss,
    this.onToggleFavorite,
  });

  final Stop stop;
  final bool isInRoute;
  final VoidCallback onToggleRoute;
  final VoidCallback onGetDetails;
  final VoidCallback onDismiss;
  final VoidCallback? onToggleFavorite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Dismissible(
      key: ValueKey('stop-info-${stop.id}'),
      direction: DismissDirection.down,
      onDismissed: (_) => onDismiss(),
      child: Card(
        margin: const EdgeInsets.all(12),
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (stop.photoUrls.isNotEmpty)
              SizedBox(
                height: 160,
                width: double.infinity,
                child: stop.photoUrls.length == 1
                    ? CachedNetworkImage(
                        imageUrl: stop.photoUrls.first,
                        fit: BoxFit.cover,
                        placeholder: (context, url) => Container(
                          color: colorScheme.surfaceContainerHighest,
                          child: const Center(child: CircularProgressIndicator()),
                        ),
                        errorWidget: (context, url, error) => Container(
                          color: colorScheme.surfaceContainerHighest,
                          child: Icon(Icons.image_not_supported,
                              color: colorScheme.onSurfaceVariant),
                        ),
                      )
                    : ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: EdgeInsets.zero,
                        itemCount: stop.photoUrls.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 4),
                        itemBuilder: (context, index) {
                          return SizedBox(
                            width: 220,
                            child: CachedNetworkImage(
                              imageUrl: stop.photoUrls[index],
                              fit: BoxFit.cover,
                              placeholder: (_, __) => Container(
                                color: colorScheme.surfaceContainerHighest,
                                child: const Center(child: CircularProgressIndicator()),
                              ),
                              errorWidget: (_, __, ___) => Container(
                                color: colorScheme.surfaceContainerHighest,
                                child: Icon(Icons.image_not_supported,
                                    color: colorScheme.onSurfaceVariant),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          stop.name,
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.bold),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (stop.entryFee > 0)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          margin: const EdgeInsets.only(right: 8),
                          decoration: BoxDecoration(
                            color: colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            '₹${stop.entryFee.toStringAsFixed(0)}',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colorScheme.onPrimaryContainer,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      GestureDetector(
                        onTap: onToggleFavorite,
                        child: Icon(
                          stop.isFavorite
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          color: stop.isFavorite
                              ? const Color(0xFFE27D60)
                              : colorScheme.onSurfaceVariant,
                          size: 24,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (stop.category != null) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: categoryColor(stop.category)
                                .withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            stop.category!.replaceAll('_', ' '),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: categoryColor(stop.category),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      if (stop.averageRating != null) ...[
                        Icon(Icons.star_rounded,
                            size: 16, color: Colors.amber.shade700),
                        const SizedBox(width: 2),
                        Text(
                          stop.averageRating!.toStringAsFixed(1),
                          style: theme.textTheme.bodySmall
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        if (stop.reviewCount != null) ...[
                          const SizedBox(width: 4),
                          Text(
                            '(${stop.reviewCount})',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ],
                  ),
                  if (stop.openingHours != null) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Icon(Icons.schedule,
                            size: 14, color: colorScheme.onSurfaceVariant),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            _formatOpeningHours(stop.openingHours!),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: SquishyButton(
                          onPressed: onToggleRoute,
                          child: Container(
                            height: 48,
                            decoration: BoxDecoration(
                              color: isInRoute
                                  ? colorScheme.error
                                  : colorScheme.primary,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  isInRoute ? Icons.remove : Icons.add,
                                  color: Colors.white,
                                  size: 20,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  isInRoute ? 'Remove' : 'Add to Route',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: onGetDetails,
                        child: const Text('Details'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatOpeningHours(Map<String, dynamic> hours) {
    if (hours.containsKey('open_now')) {
      return hours['open_now'] == true ? 'Open now' : 'Closed';
    }
    if (hours.containsKey('weekday_text') && hours['weekday_text'] is List) {
      final texts = hours['weekday_text'] as List;
      if (texts.isNotEmpty) return texts.first.toString();
    }
    return 'Hours unavailable';
  }

}
