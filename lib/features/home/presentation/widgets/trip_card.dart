import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:travelino/core/services/home_image_cache_manager.dart';
import 'package:travelino/core/services/palette_cache_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:travelino/core/providers/profile_currency_provider.dart';

import 'package:travelino/core/theme/category_colors.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';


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

    coverAsync.whenData((url) {
      final imageUrl = (url != null && url.isNotEmpty) ? url : null;
      if (imageUrl != null && imageUrl != _lastImageUrl) {
        _lastImageUrl = imageUrl;
        _updatePalette(imageUrl);
      }
    });

    final countsAsync = ref.watch(tripStopCountsProvider(widget.trip.id));
    // Trips the user joined via an invite are listed alongside their own.
    final userId = ref.watch(currentUserProvider.select((u) => u?.id));
    final isShared = userId != null && widget.trip.userId != userId;
    final title = widget.trip.title ?? '${widget.trip.startLocationName} → ${widget.trip.endLocationName}';
    final status = widget.trip.effectiveStatus;
    final fmt = DateFormat('MMM d, y');
    final String date;
    if (status == 'completed' && widget.trip.completedAt != null && widget.trip.startedAt != null) {
      date = '${fmt.format(widget.trip.startedAt!)} – ${fmt.format(widget.trip.completedAt!)}';
    } else if (widget.trip.startedAt != null) {
      date = fmt.format(widget.trip.startedAt!);
    } else {
      date = fmt.format(widget.trip.createdAt);
    }
    final isDark = theme.brightness == Brightness.dark;
    final statusColor = tripStatusColor(status);
    final accentColor = _extractedColor ?? colorScheme.primary;
    final accentTextColor = _getReadableTextColor(accentColor, isDark, colorScheme);

    // Build metadata string for the image overlay
    final metaParts = <String>[date];
    if (widget.trip.durationDays != null) {
      metaParts.add('${widget.trip.durationDays} day${widget.trip.durationDays! > 1 ? 's' : ''}');
    }
    if (widget.trip.budget != null) {
      final profileCurrency = ref.watch(profileCurrencyProvider);
      metaParts.add(formatPrice(
        widget.trip.budget!,
        currencyCode: widget.trip.currency ?? profileCurrency,
        profileCurrencyCode: profileCurrency,
      ));
    }
    final metaLine = metaParts.join('  ·  ');

    final hasTags = widget.trip.vibeTags.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 400),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: _extractedColor?.withValues(alpha: 0.06) ?? colorScheme.surface,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: _extractedColor?.withValues(alpha: 0.14) ??
                  colorScheme.outlineVariant.withAlpha(50),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: (_extractedColor ?? colorScheme.shadow).withAlpha(18),
                blurRadius: 16,
                offset: const Offset(0, 5),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── Cover image with title overlay ──────────────────────────
              SizedBox(
                height: 195,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _buildImage(coverAsync, colorScheme),

                    // Gradient — light vignette top, strong fade at bottom
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.black.withAlpha(25),
                              Colors.transparent,
                              Colors.black.withAlpha(170),
                            ],
                            stops: const [0.0, 0.38, 1.0],
                          ),
                        ),
                      ),
                    ),

                    // Status badge — top right
                    Positioned(
                      top: 12,
                      right: 12,
                      child: _FrostedBadge(
                        color: statusColor.withAlpha(210),
                        icon: _statusIcon(status),
                        label: _statusLabel(status),
                      ),
                    ),

                    // Licence credit for a Wikimedia Commons cover photo
                    // (stops from our OSM places table carry those).
                    if (PhotoCreditLabel.forImageUrl(coverAsync.valueOrNull,
                            onPhoto: true)
                        case final credit?)
                      Positioned(top: 46, right: 12, child: credit),

                    // Stop count + plan-ready badges — top left
                    Positioned(
                      top: 12,
                      left: 12,
                      child: Row(
                        children: [
                          countsAsync.when(
                            data: (counts) {
                              if (counts.total == 0) return const SizedBox.shrink();
                              return _FrostedBadge(
                                color: Colors.black.withAlpha(140),
                                icon: Icons.place_rounded,
                                label: '${counts.selected} stop${counts.selected != 1 ? 's' : ''}',
                              );
                            },
                            loading: () => const SizedBox.shrink(),
                            error: (_, __) => const SizedBox.shrink(),
                          ),
                          if (isShared) ...[
                            const SizedBox(width: 6),
                            _FrostedBadge(
                              color: Colors.black.withAlpha(140),
                              icon: Icons.group_rounded,
                              label: 'Shared',
                            ),
                          ],
                          if (widget.trip.aiItinerary != null) ...[
                            const SizedBox(width: 6),
                            _FrostedBadge(
                              color: Colors.transparent,
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: isDark
                                    ? [
                                        Colors.white.withValues(alpha: 0.12),
                                        colorScheme.primaryContainer.withValues(alpha: 0.6),
                                      ]
                                    : [
                                        Colors.white.withValues(alpha: 0.58),
                                        colorScheme.primaryContainer.withValues(alpha: 0.72),
                                      ],
                              ),
                              borderColor: isDark
                                  ? Colors.white.withValues(alpha: 0.2)
                                  : Colors.white.withValues(alpha: 0.72),
                              foregroundColor: colorScheme.onPrimaryContainer.withValues(alpha: 0.94),
                              icon: Icons.auto_awesome_rounded,
                              label: 'Plan ready',
                            ),
                          ],
                        ],
                      ),
                    ),

                    // Title + metadata overlaid at bottom of image
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 14,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.3,
                              shadows: const [
                                Shadow(color: Colors.black54, blurRadius: 10),
                              ],
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            metaLine,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: Colors.white.withValues(alpha: 0.78),
                              fontWeight: FontWeight.w500,
                              letterSpacing: 0.1,
                              shadows: const [
                                Shadow(color: Colors.black45, blurRadius: 6),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // ── Bottom section — tags + CTA ─────────────────────────────
              Padding(
                padding: EdgeInsets.fromLTRB(14, 12, 14, hasTags ? 10 : 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (hasTags) ...[
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: widget.trip.vibeTags.take(3).map((tag) {
                          return Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                            decoration: BoxDecoration(
                              color: accentColor.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              tag,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: accentTextColor,
                                letterSpacing: 0.1,
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 10),
                    ],

                    // CTA row
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: accentColor.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _nextActionIcon(widget.trip),
                            size: 16,
                            color: accentTextColor,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              _nextActionLabel(widget.trip),
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: accentTextColor,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.1,
                              ),
                            ),
                          ),
                          Icon(
                            Icons.arrow_forward_rounded,
                            size: 16,
                            color: accentTextColor.withValues(alpha: 0.72),
                          ),
                        ],
                      ),
                    ),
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
        // Same provider + cache manager as the displayed image, so the
        // palette reuses the cached file instead of downloading it again.
        CachedNetworkImageProvider(
          imageUrl,
          cacheManager: HomeImageCacheManager.instance,
        ),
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
        final imageUrl = (url != null && url.isNotEmpty) ? url : null;
        if (imageUrl == null) return _gradientFallback(colorScheme);
        return CachedNetworkImage(
          imageUrl: imageUrl,
          cacheManager: HomeImageCacheManager.instance,
          useOldImageOnUrlChange: true,
          fit: BoxFit.cover,
          placeholder: (_, __) => _loadingPlaceholder(colorScheme),
          errorWidget: (_, __, ___) => _gradientFallback(colorScheme),
        );
      },
      loading: () => _loadingPlaceholder(colorScheme),
      error: (_, __) => _gradientFallback(colorScheme),
    );
  }

  Widget _loadingPlaceholder(ColorScheme colorScheme) {
    return Container(
      color: colorScheme.surfaceContainerHighest,
      child: const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
    );
  }

  static IconData _statusIcon(String status) => tripStatusIcon(status);
  static String _statusLabel(String status) => tripStatusLabel(status);

  static String _nextActionLabel(Trip trip) {
    return switch (trip.effectiveStatus) {
      'completed' => 'Open journal',
      'active' => 'Continue drive',
      'planned' => 'View plan',
      _ => trip.aiItinerary == null ? 'Continue planning' : 'View plan',
    };
  }

  static IconData _nextActionIcon(Trip trip) {
    return switch (trip.effectiveStatus) {
      'completed' => Icons.auto_stories_rounded,
      'active' => Icons.navigation_rounded,
      'planned' => Icons.route_rounded,
      _ => Icons.arrow_forward_rounded,
    };
  }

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

  // Keep text/icons legible over soft tinted card sections.
  static Color _getReadableTextColor(Color base, bool isDark, ColorScheme colorScheme) {
    final hsl = HSLColor.fromColor(base);
    if (isDark) {
      // In dark mode, we want a light, desaturated version of the color (pastel)
      // to ensure it stands out clearly on dark surfaces.
      final lighter = hsl
          .withLightness((hsl.lightness * 1.5).clamp(0.70, 0.90))
          .withSaturation((hsl.saturation * 0.70).clamp(0.20, 0.70))
          .toColor();
      return lighter;
    } else {
      // In light mode, we want a dark, saturated version to read easily on light backgrounds.
      final darker = hsl
          .withLightness((hsl.lightness * 0.45).clamp(0.16, 0.34))
          .withSaturation((hsl.saturation * 0.95).clamp(0.35, 1.0))
          .toColor();

      // If extracted color is already very dark, avoid crushing contrast.
      if (base.computeLuminance() < 0.14) {
        return Color.alphaBlend(
          colorScheme.onSurface.withValues(alpha: 0.28),
          base,
        );
      }
      return darker;
    }
  }
}

class _FrostedBadge extends StatelessWidget {
  const _FrostedBadge({
    required this.color,
    required this.icon,
    required this.label,
    this.gradient,
    this.foregroundColor,
    this.borderColor,
  });

  final Color color;
  final IconData icon;
  final String label;
  final Gradient? gradient;
  final Color? foregroundColor;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final onBadge = foregroundColor ?? Colors.white;
    final iconColor = foregroundColor != null
        ? onBadge.withValues(alpha: 0.92)
        : onBadge.withAlpha(230);

    // Previously wrapped in a BackdropFilter blur. Over a photo with a dark
    // gradient the blur was barely perceptible but cost a live GPU pass per
    // badge (2–3 per card) — a real scroll-jank source. A solid translucent
    // fill looks ~identical and is effectively free.
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: gradient == null ? color : null,
          gradient: gradient,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: borderColor ?? Colors.white.withAlpha(60),
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11, color: iconColor),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: onBadge,
                fontWeight: FontWeight.w700,
                fontSize: 11,
                letterSpacing: 0.1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
