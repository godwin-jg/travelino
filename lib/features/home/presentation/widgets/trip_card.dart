import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/theme/category_colors.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';
import 'package:travelino/shared/models/trip.dart';

/// Fallback when trip has no stop photos — consistent per trip.
String _placeholderImageUrl(Trip trip) {
  final seed = trip.id.hashCode.abs() % 100000;
  return 'https://picsum.photos/seed/$seed/800/320';
}

class TripCard extends ConsumerWidget {
  const TripCard({
    super.key,
    required this.trip,
    required this.onTap,
  });

  final Trip trip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final coverAsync = ref.watch(tripCoverImageUrlProvider(trip.id));
    final countsAsync = ref.watch(tripStopCountsProvider(trip.id));
    final title =
        trip.title ?? '${trip.startLocationName} → ${trip.endLocationName}';
    final date = DateFormat('MMM d, y').format(trip.createdAt);
    final statusColor = tripStatusColor(trip.status);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      child: Material(
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        elevation: 0,
        child: InkWell(
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              boxShadow: [
                BoxShadow(
                  color: colorScheme.shadow.withAlpha(30),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Stack(
              children: [
                // Full-height image
                SizedBox(
                  height: 170,
                  width: double.infinity,
                  child: _buildImage(coverAsync, colorScheme),
                ),

                // Gradient overlay (stronger at bottom)
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0.0, 0.35, 0.7, 1.0],
                        colors: [
                          Colors.black.withAlpha(30),
                          Colors.transparent,
                          Colors.black.withAlpha(60),
                          Colors.black.withAlpha(180),
                        ],
                      ),
                    ),
                  ),
                ),

                // Frosted glass status chip (top-right)
                Positioned(
                  top: 12,
                  right: 12,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: statusColor.withAlpha(140),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _statusIcon(trip.status),
                              size: 12,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              _statusLabel(trip.status),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                // Stop count chip (top-left)
                countsAsync.when(
                  data: (counts) {
                    if (counts.total == 0) return const SizedBox.shrink();
                    return Positioned(
                      top: 12,
                      left: 12,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: Colors.black.withAlpha(80),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.place_rounded,
                                    size: 12, color: Colors.white),
                                const SizedBox(width: 4),
                                Text(
                                  '${counts.selected} stop${counts.selected != 1 ? 's' : ''}',
                                  style:
                                      theme.textTheme.labelSmall?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                  loading: () => const SizedBox.shrink(),
                  error: (_, __) => const SizedBox.shrink(),
                ),

                // Overlapping info card at the bottom
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 12,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
                        decoration: BoxDecoration(
                          color: colorScheme.surface.withAlpha(140),
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withAlpha(15),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    title,
                                    style:
                                        theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: colorScheme.onSurface,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 4),
                                  // Date · Duration · Budget
                                  Row(
                                    children: [
                                      Icon(Icons.calendar_today_rounded,
                                          size: 11,
                                          color: colorScheme.onSurfaceVariant
                                              .withAlpha(160)),
                                      const SizedBox(width: 3),
                                      Text(
                                        date,
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                          fontSize: 10,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                      if (trip.durationDays != null) ...[
                                        _infoDot(colorScheme),
                                        Text(
                                          '${trip.durationDays} day${trip.durationDays! > 1 ? 's' : ''}',
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                            fontSize: 10,
                                            color:
                                                colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                      if (trip.budget != null) ...[
                                        _infoDot(colorScheme),
                                        Text(
                                          '₹${trip.budget!.toStringAsFixed(0)}',
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                            fontSize: 10,
                                            color:
                                                colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  // Vibe tags
                                  if (trip.vibeTags.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Wrap(
                                      spacing: 4,
                                      runSpacing: 4,
                                      children: trip.vibeTags.take(3).map(
                                        (tag) {
                                          return Container(
                                            padding: const EdgeInsets
                                                .symmetric(
                                                horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: AppTheme.teal
                                                  .withAlpha(25),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              tag,
                                              style: theme
                                                  .textTheme.labelSmall
                                                  ?.copyWith(
                                                fontSize: 9,
                                                fontWeight: FontWeight.w600,
                                                color: AppTheme.teal,
                                              ),
                                            ),
                                          );
                                        },
                                      ).toList(),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: colorScheme.primary.withAlpha(25),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                _contextualIcon(trip.status),
                                size: 18,
                                color: colorScheme.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildImage(AsyncValue<String?> coverAsync, ColorScheme colorScheme) {
    return coverAsync.when(
      data: (url) {
        final imageUrl = (url != null && url.isNotEmpty) ? url : _placeholderImageUrl(trip);
        return CachedNetworkImage(
          imageUrl: imageUrl,
          fit: BoxFit.cover,
          placeholder: (_, __) => Container(
            color: colorScheme.surfaceContainerHighest,
            child: Center(
              child: SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colorScheme.primary,
                ),
              ),
            ),
          ),
          errorWidget: (_, __, ___) => _gradientFallback(colorScheme),
        );
      },
      loading: () => Container(
        color: colorScheme.surfaceContainerHighest,
        child: Center(
          child: SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: colorScheme.primary,
            ),
          ),
        ),
      ),
      error: (_, __) => _gradientFallback(colorScheme),
    );
  }

  Widget _infoDot(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Container(
        width: 3,
        height: 3,
        decoration: BoxDecoration(
          color: colorScheme.onSurfaceVariant.withAlpha(100),
          shape: BoxShape.circle,
        ),
      ),
    );
  }

  static IconData _statusIcon(String status) {
    return switch (status) {
      'active' => Icons.navigation_rounded,
      'completed' => Icons.check_circle_rounded,
      'planned' => Icons.event_rounded,
      _ => Icons.edit_rounded,
    };
  }

  static String _statusLabel(String status) {
    return switch (status) {
      'draft' => 'Draft',
      'completed' => 'Done',
      'active' => 'Active',
      _ => 'Planned',
    };
  }

  static IconData _contextualIcon(String status) {
    return switch (status) {
      'active' => Icons.arrow_forward_rounded,
      'completed' => Icons.auto_awesome_rounded,
      'planned' => Icons.route_rounded,
      _ => Icons.edit_note_rounded,
    };
  }

  static Widget _gradientFallback(ColorScheme colorScheme) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colorScheme.primaryContainer,
            colorScheme.tertiaryContainer.withAlpha(200),
          ],
        ),
      ),
      child: Center(
        child: Icon(
          Icons.map_rounded,
          size: 48,
          color: colorScheme.primary.withAlpha(120),
        ),
      ),
    );
  }
}
