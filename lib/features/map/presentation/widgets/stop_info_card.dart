import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/theme/category_colors.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';

class StopInfoCard extends ConsumerWidget {
  const StopInfoCard({
    super.key,
    required this.stop,
    required this.isInRoute,
    required this.onToggleRoute,
    required this.onGetDetails,
    required this.onDismiss,
    this.onToggleFavorite,
    this.currencyCode = 'USD',
    this.profileCurrencyCode = 'USD',
  });

  final Stop stop;
  final bool isInRoute;
  final VoidCallback onToggleRoute;
  final VoidCallback onGetDetails;
  final VoidCallback onDismiss;
  final VoidCallback? onToggleFavorite;
  final String currencyCode;
  final String profileCurrencyCode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final hasPhoto = stop.photoUrls.isNotEmpty;
    final openNow = (stop.openingHours)?['open_now'] as bool?;
    final hoursText = _weekdayHours(stop.openingHours);
    final priceLabel = stop.entryFee > 0
        ? formatPrice(stop.entryFee,
            currencyCode: currencyCode,
            profileCurrencyCode: profileCurrencyCode)
        : null;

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
            // ── Photo with overlaid price + open/closed badges ──
            if (hasPhoto)
              Stack(
                children: [
                  _buildPhoto(colorScheme),
                  if (priceLabel != null)
                    Positioned(
                      top: 10,
                      right: 10,
                      child: _OverlayBadge(
                        icon: Icons.local_activity_rounded,
                        label: priceLabel,
                        bg: Colors.black.withValues(alpha: 0.6),
                      ),
                    ),
                  if (openNow != null)
                    Positioned(
                      bottom: 10,
                      left: 10,
                      child: _OverlayBadge(
                        icon: openNow
                            ? Icons.check_circle_rounded
                            : Icons.do_not_disturb_on_rounded,
                        label: openNow ? 'Open now' : 'Closed',
                        bg: openNow
                            ? const Color(0xFF2E7D32)
                            : const Color(0xFFC62828),
                      ),
                    ),
                ],
              ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Title + favorite — pinned to the top so a 2-line name
                  // doesn't leave the heart floating in the middle.
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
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
                      const SizedBox(width: 8),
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
                  const SizedBox(height: 10),
                  // Meta row — category · rating. Price / open-now fall back
                  // here only when there's no photo to overlay them on.
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (stop.category != null)
                        _MetaChip(
                          label: stop.category!.replaceAll('_', ' '),
                          color: categoryColor(stop.category),
                        ),
                      if (stop.averageRating != null)
                        _RatingMeta(
                          rating: stop.averageRating!,
                          reviewCount: stop.reviewCount,
                        ),
                      if (!hasPhoto && priceLabel != null)
                        _MetaChip(
                          label: priceLabel,
                          color: colorScheme.primary,
                          icon: Icons.local_activity_rounded,
                        ),
                      if (!hasPhoto && openNow != null)
                        _MetaChip(
                          label: openNow ? 'Open now' : 'Closed',
                          color: openNow
                              ? const Color(0xFF2E7D32)
                              : const Color(0xFFC62828),
                          icon: openNow
                              ? Icons.check_circle_rounded
                              : Icons.do_not_disturb_on_rounded,
                        ),
                    ],
                  ),
                  // Detailed weekday hours, when available.
                  if (hoursText != null) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Icon(Icons.schedule,
                            size: 14, color: colorScheme.onSurfaceVariant),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            hoursText,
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
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: onToggleRoute,
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 12),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14)),
                          foregroundColor: isInRoute ? colorScheme.error : null,
                          side: isInRoute
                              ? BorderSide(color: colorScheme.error)
                              : null,
                        ),
                        icon:
                            Icon(isInRoute ? Icons.remove : Icons.add, size: 18),
                        label: Text(isInRoute ? 'Remove' : 'Add to Route'),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: onGetDetails,
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 12),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14)),
                          ),
                          icon: const Icon(Icons.info_outline_rounded),
                          label: const Text('Details'),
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
    );
  }

  Widget _buildPhoto(ColorScheme colorScheme) {
    Widget placeholder() => Container(
          color: colorScheme.surfaceContainerHighest,
          child: const Center(child: CircularProgressIndicator()),
        );
    Widget errorTile() => Container(
          color: colorScheme.surfaceContainerHighest,
          child: Icon(Icons.image_not_supported,
              color: colorScheme.onSurfaceVariant),
        );

    return SizedBox(
      height: 160,
      width: double.infinity,
      child: stop.photoUrls.length == 1
          ? _withCommonsCredit(
              stop.photoUrls.first,
              CachedNetworkImage(
                imageUrl: stop.photoUrls.first,
                fit: BoxFit.cover,
                placeholder: (_, __) => placeholder(),
                errorWidget: (_, __, ___) => errorTile(),
              ),
            )
          : ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.zero,
              itemCount: stop.photoUrls.length,
              separatorBuilder: (_, __) => const SizedBox(width: 4),
              itemBuilder: (context, index) => SizedBox(
                width: 220,
                child: _withCommonsCredit(
                  stop.photoUrls[index],
                  CachedNetworkImage(
                    imageUrl: stop.photoUrls[index],
                    fit: BoxFit.cover,
                    // Photos are fetched at one canonical width; decode at
                    // tile size.
                    memCacheWidth:
                        (220 * MediaQuery.devicePixelRatioOf(context)).round(),
                    placeholder: (_, __) => placeholder(),
                    errorWidget: (_, __, ___) => errorTile(),
                  ),
                ),
              ),
            ),
    );
  }

  /// A Wikimedia Commons photo (a stop made from an OSM place) carries its
  /// licence credit, linking to the file page.
  Widget _withCommonsCredit(String url, Widget image) {
    final credit = PhotoCreditLabel.forImageUrl(url, onPhoto: true);
    if (credit == null) return image;
    return Stack(
      fit: StackFit.expand,
      children: [
        image,
        Positioned(right: 8, bottom: 8, child: credit),
      ],
    );
  }

  /// Detailed hours line (today's weekday text), or null when only an
  /// open/closed boolean is available — that's shown as a badge instead.
  String? _weekdayHours(Map<String, dynamic>? hours) {
    if (hours == null) return null;
    final texts = hours['weekday_text'];
    if (texts is List && texts.isNotEmpty) return texts.first.toString();
    return null;
  }
}

/// White pill badge overlaid on the photo (price / open-now).
class _OverlayBadge extends StatelessWidget {
  const _OverlayBadge({
    required this.icon,
    required this.label,
    required this.bg,
  });

  final IconData icon;
  final String label;
  final Color bg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg.withValues(alpha: bg.a >= 1 ? 0.92 : bg.a),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: Colors.white),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// Small tinted meta chip (category, or price/open-now fallback).
class _MetaChip extends StatelessWidget {
  const _MetaChip({required this.label, required this.color, this.icon});

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: theme.textTheme.labelSmall
                ?.copyWith(color: color, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

/// Star rating + optional review count, sized to sit in the meta [Wrap].
class _RatingMeta extends StatelessWidget {
  const _RatingMeta({required this.rating, this.reviewCount});

  final double rating;
  final int? reviewCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.star_rounded, size: 16, color: Colors.amber.shade700),
        const SizedBox(width: 2),
        Text(
          rating.toStringAsFixed(1),
          style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        if (reviewCount != null) ...[
          const SizedBox(width: 4),
          Text(
            '($reviewCount)',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ],
    );
  }
}
