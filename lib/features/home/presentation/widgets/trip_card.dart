import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:travelino/core/services/home_image_cache_manager.dart';
import 'package:travelino/core/services/palette_cache_service.dart';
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

class TripCard extends ConsumerStatefulWidget {
  const TripCard({
    super.key,
    required this.trip,
    required this.onTap,
  });

  final Trip trip;
  final VoidCallback onTap;

  @override
  ConsumerState<TripCard> createState() => _TripCardState();
}

class _TripCardState extends ConsumerState<TripCard> {
  Color? _extractedColor;
  String? _lastImageUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final coverAsync = ref.watch(tripCoverImageUrlProvider(widget.trip.id));
    
    // Trigger palette update when image URL changes
    coverAsync.whenData((url) {
      final imageUrl = (url != null && url.isNotEmpty) ? url : _placeholderImageUrl(widget.trip);
      if (imageUrl != _lastImageUrl) {
        _lastImageUrl = imageUrl;
        _updatePalette(imageUrl);
      }
    });

    final countsAsync = ref.watch(tripStopCountsProvider(widget.trip.id));
    final title = widget.trip.title ?? '${widget.trip.startLocationName} → ${widget.trip.endLocationName}';
    final date = DateFormat('MMM d, y').format(widget.trip.createdAt);
    final statusColor = tripStatusColor(widget.trip.status);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 400),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: _extractedColor?.withValues(alpha: 0.08) ?? colorScheme.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: _extractedColor?.withValues(alpha: 0.15) ?? colorScheme.outlineVariant.withAlpha(50),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: (_extractedColor ?? colorScheme.shadow).withAlpha(15),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 172,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _buildImage(coverAsync, colorScheme),

                    // Warm gradient overlay
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.transparent,
                              Colors.transparent,
                              Colors.black.withAlpha(60),
                            ],
                            stops: const [0.0, 0.5, 1.0],
                          ),
                        ),
                      ),
                    ),

                    // Status chip
                    Positioned(
                      top: 10,
                      right: 10,
                      child: _FrostedBadge(
                        color: statusColor.withAlpha(140),
                        icon: _statusIcon(widget.trip.status),
                        label: _statusLabel(widget.trip.status),
                      ),
                    ),

                    // Stop count chip + Plan ready badge
                    Positioned(
                      top: 10,
                      left: 10,
                      child: Row(
                        children: [
                          countsAsync.when(
                            data: (counts) {
                              if (counts.total == 0) return const SizedBox.shrink();
                              return _FrostedBadge(
                                color: Colors.black.withAlpha(80),
                                icon: Icons.place_rounded,
                                label:
                                    '${counts.selected} stop${counts.selected != 1 ? 's' : ''}',
                              );
                            },
                            loading: () => const SizedBox.shrink(),
                            error: (_, __) => const SizedBox.shrink(),
                          ),
                          if (widget.trip.aiItinerary != null) ...[
                            const SizedBox(width: 6),
                            _FrostedBadge(
                              color: AppTheme.darkGreen.withAlpha(210),
                              icon: Icons.auto_awesome_rounded,
                              label: 'Plan ready',
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: colorScheme.onSurface,
                        letterSpacing: -0.2,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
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
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (widget.trip.durationDays != null) ...[
                          _infoDot(colorScheme),
                          Text(
                            '${widget.trip.durationDays} day${widget.trip.durationDays! > 1 ? 's' : ''}',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        if (widget.trip.budget != null) ...[
                          _infoDot(colorScheme),
                          Text(
                            '₹${widget.trip.budget!.toStringAsFixed(0)}',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (widget.trip.vibeTags.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: widget.trip.vibeTags.take(3).map(
                          (tag) {
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: (_extractedColor ?? AppTheme.limeGreen).withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                tag,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  color: _extractedColor?.withValues(alpha: 0.8) ?? AppTheme.darkGreen,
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
        ),
      ),
    );
  }

  Future<void> _updatePalette(String imageUrl) async {
    try {
      final palette = await PaletteCacheService().getPalette(
        NetworkImage(imageUrl),
        widget.trip.id,
      );
      if (mounted) {
        setState(() {
          _extractedColor = palette.vibrantColor?.color ?? 
                           palette.dominantColor?.color ?? 
                           palette.lightVibrantColor?.color;
        });
      }
    } catch (_) {}
  }

  Widget _buildImage(AsyncValue<String?> coverAsync, ColorScheme colorScheme) {
    return coverAsync.when(
      data: (url) {
        final imageUrl = (url != null && url.isNotEmpty) ? url : _placeholderImageUrl(widget.trip);
        return CachedNetworkImage(
          imageUrl: imageUrl,
          cacheManager: HomeImageCacheManager.instance,
          useOldImageOnUrlChange: true,
          fit: BoxFit.cover,
          placeholder: (_, __) => Container(
            color: colorScheme.surfaceContainerHighest,
            child: const Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
          errorWidget: (_, __, ___) => _gradientFallback(colorScheme),
        );
      },
      loading: () => Container(
        color: colorScheme.surfaceContainerHighest,
        child: const Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ),
      error: (_, __) => _gradientFallback(colorScheme),
    );
  }

  Widget _infoDot(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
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

  static IconData _statusIcon(String status) => tripStatusIcon(status);
  static String _statusLabel(String status) => tripStatusLabel(status);

  Widget _gradientFallback(ColorScheme colorScheme) {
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
          size: 40,
          color: colorScheme.primary.withAlpha(120),
        ),
      ),
    );
  }
}

class _FrostedBadge extends StatelessWidget {
  const _FrostedBadge({
    required this.color,
    required this.icon,
    required this.label,
  });

  final Color color;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12, color: Colors.white),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
