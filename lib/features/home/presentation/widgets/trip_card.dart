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
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: GestureDetector(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Image Container
            Container(
              height: 180,
              width: double.infinity,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: colorScheme.shadow.withAlpha(15),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _buildImage(coverAsync, colorScheme),
                  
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
                ],
              ),
            ),
            const SizedBox(height: 12),
            
            // Texts and details under the image container
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(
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
                              size: 12,
                              color: colorScheme.onSurfaceVariant),
                          const SizedBox(width: 4),
                          Text(
                            date,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          if (trip.durationDays != null) ...[
                            _infoDot(colorScheme),
                            Text(
                              '${trip.durationDays} day${trip.durationDays! > 1 ? 's' : ''}',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (trip.budget != null) ...[
                            _infoDot(colorScheme),
                            Text(
                              '₹${trip.budget!.toStringAsFixed(0)}',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                      // Vibe tags
                      if (trip.vibeTags.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: trip.vibeTags.take(3).map(
                            (tag) {
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: AppTheme.teal.withAlpha(20),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  tag,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontSize: 10,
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
              ],
            ),
          ],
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
          color: colorScheme.onSurfaceVariant.withAlpha(150),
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
