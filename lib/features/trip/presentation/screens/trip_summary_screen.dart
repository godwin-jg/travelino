import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:travelino/core/providers/profile_currency_provider.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';

/// Ids of this trip's stops the user marked visited: drive mode's copy on
/// this device plus the stop_visits rows it syncs, so a reinstall or a
/// second device still counts them.
final _visitedStopsProvider =
    FutureProvider.autoDispose.family<Set<String>, String>((ref, tripId) async {
  final client = ref.watch(supabaseClientProvider);
  final stops = await ref.watch(tripStopsProvider(tripId).future);
  final prefs = await SharedPreferences.getInstance();
  final visited = prefs.getStringList('visited_stops_$tripId')?.toSet() ?? {};

  final userId = client.auth.currentUser?.id;
  final stopIds = stops.map((s) => s.id).toList();
  if (userId != null && stopIds.isNotEmpty) {
    try {
      final rows = await client
          .from('stop_visits')
          .select('stop_id')
          .eq('user_id', userId)
          .inFilter('stop_id', stopIds);
      for (final row in rows) {
        final id = row['stop_id'];
        if (id is String) visited.add(id);
      }
    } catch (e) {
      // Offline: the device's own record is the best we have.
      debugPrint('Could not load stop visits for trip $tripId: $e');
    }
  }
  return visited;
});

/// Post-trip summary screen — redesigned to fit perfectly within the viewport
/// without scrolling. Uses modern card styling, subtle gradients, and horizontal
/// layouts for stats, vibes, and tips.
class TripSummaryScreen extends ConsumerWidget {
  const TripSummaryScreen({super.key, required this.tripId});

  final String tripId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final tripAsync = ref.watch(tripDetailProvider(tripId));
    final stopsAsync = ref.watch(tripStopsProvider(tripId));
    final profileCurrency = ref.watch(profileCurrencyProvider);

    return Scaffold(
      body: tripAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, stack) => const Center(child: Text('Could not load trip summary.')),
        data: (trip) {
          if (trip == null) {
            return const Center(child: Text('Trip not found'));
          }

          final stops = stopsAsync.valueOrNull ?? const [];
          // Only stops the user actually marked visited count. With no visit
          // data the stat is hidden rather than guessed from the plan.
          final visitedIds =
              ref.watch(_visitedStopsProvider(tripId)).valueOrNull ?? const {};
          final visitedCount =
              stops.where((s) => visitedIds.contains(s.id)).length;

          final endTime = trip.completedAt ?? DateTime.now();
          final startTime = trip.startedAt;
          final elapsed = startTime != null && endTime.isAfter(startTime)
              ? endTime.difference(startTime)
              : null;

          final itinerary = trip.aiItinerary;
          final distanceKm =
              (itinerary?['total_distance_km'] as num?)?.toDouble();
          final budget = trip.budget;
          final spent = selectedEntryFees(stops);
          final title =
              trip.title ?? '${trip.startLocationName} → ${trip.endLocationName}';
          final tips = (itinerary?['pro_tips'] as List?)
                  ?.map((e) => e.toString())
                  .toList() ??
              const [];

          return Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  colorScheme.primary.withAlpha(isDark ? 30 : 15),
                  colorScheme.surfaceDim,
                ],
              ),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Spacer(),
                    
                    // Main Certificate Card
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerLow.withValues(alpha: isDark ? 0.6 : 0.9),
                        borderRadius: BorderRadius.circular(28),
                        border: Border.all(
                          color: colorScheme.outlineVariant.withValues(alpha: isDark ? 0.2 : 0.6),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.05),
                            blurRadius: 30,
                            spreadRadius: 5,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _CelebrationHeader(
                            title: title,
                            startName: trip.startLocationName,
                            endName: trip.endLocationName,
                            completedAt: endTime,
                          ),
                          const SizedBox(height: 32),
                          _StatsBar(
                            visitedCount: visitedCount,
                            elapsed: elapsed,
                            distanceKm: distanceKm,
                            budget: budget,
                            spent: spent,
                            currency: trip.currency ?? profileCurrency,
                            profileCurrency: profileCurrency,
                            formatDuration: _formatDuration,
                          ),
                          if (trip.vibeTags.isNotEmpty) ...[
                            const SizedBox(height: 24),
                            Divider(color: colorScheme.outlineVariant.withValues(alpha: 0.3)),
                            const SizedBox(height: 20),
                            Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 8,
                              runSpacing: 8,
                              children: trip.vibeTags.map((tag) => Container(
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                decoration: BoxDecoration(
                                  color: colorScheme.primary.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: colorScheme.primary.withValues(alpha: 0.2)),
                                ),
                                child: Text(
                                  tag,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: colorScheme.primary,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.2,
                                  ),
                                ),
                              )).toList(),
                            ),
                          ],
                        ],
                      ),
                    ),
                    
                    const Spacer(),

                    // ── Pro Tips Carousel (Compact, right above actions) ──
                    if (tips.isNotEmpty) ...[
                      _ProTipsCarousel(tips: tips),
                      const SizedBox(height: 16),
                    ],

                    // ── Action Dock ──────────────────────────────────────────
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: FilledButton.icon(
                            onPressed: () => context.go('/home'),
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              backgroundColor: colorScheme.primary,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(Icons.home_rounded, size: 20),
                            label: const Text(
                              'Back Home',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _ActionButton(
                          icon: Icons.book_outlined,
                          tooltip: 'Journal',
                          onPressed: () =>
                              context.push('/trip/$tripId/journal'),
                        ),
                        const SizedBox(width: 8),
                        _ActionButton(
                          icon: Icons.auto_stories,
                          tooltip: 'Story',
                          onPressed: () => context.push(
                            '/trip/$tripId/reel',
                            extra: {'trip': trip},
                          ),
                        ),
                        const SizedBox(width: 8),
                        _ActionButton(
                          icon: Icons.share_rounded,
                          tooltip: 'Share',
                          onPressed: () {
                            final parts = <String>[
                              '🗺️ Just completed $title!'
                            ];
                            if (distanceKm != null) {
                              parts.add(
                                  '📍 ${distanceKm.toStringAsFixed(0)} km covered');
                            }
                            if (elapsed != null) {
                              parts.add(
                                  '⏱️ ${_formatDuration(elapsed)} on the road');
                            }
                            if (visitedCount > 0) {
                              parts.add('✅ $visitedCount stops explored');
                            }
                            parts.add('\nPlanned with Travelino 🚗');
                            Share.share(parts.join('\n'));
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  String _formatDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    if (h == 0) return '${m}m';
    if (m == 0) return '${h}h';
    return '${h}h ${m}m';
  }
}

// ---------------------------------------------------------------------------
// Redesigned Centered Celebration Header
// ---------------------------------------------------------------------------
class _CelebrationHeader extends StatelessWidget {
  const _CelebrationHeader({
    required this.title,
    required this.startName,
    required this.endName,
    required this.completedAt,
  });

  final String title;
  final String startName;
  final String endName;
  final DateTime completedAt;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Premium checkmark badge
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            color: colorScheme.primary.withAlpha(isDark ? 40 : 20),
            shape: BoxShape.circle,
            border: Border.all(
              color: colorScheme.primary.withAlpha(isDark ? 80 : 40),
              width: 1.5,
            ),
          ),
          child: Icon(
            Icons.check_rounded,
            size: 32,
            color: colorScheme.primary,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'Thank you for the journey!',
          style: theme.textTheme.headlineSmall?.copyWith(
            color: colorScheme.onSurface,
            fontWeight: FontWeight.w900,
            letterSpacing: -0.5,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 4),
        Text(
          title,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 12),
        // Compact horizontal route capsule
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: colorScheme.outlineVariant),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.trip_origin_rounded, size: 12, color: colorScheme.primary),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  startName,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Icon(
                  Icons.arrow_forward_rounded,
                  size: 12,
                  color: colorScheme.onSurfaceVariant.withAlpha(160),
                ),
              ),
              Flexible(
                child: Text(
                  endName,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 6),
              Icon(Icons.place_rounded, size: 12, color: colorScheme.secondary),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Completed ${DateFormat("MMM d, y 'at' h:mm a").format(completedAt)}',
          style: theme.textTheme.labelSmall?.copyWith(
            color: colorScheme.onSurfaceVariant.withAlpha(160),
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Dashboard-Style Stats Bar
// ---------------------------------------------------------------------------
class _StatsBar extends StatelessWidget {
  const _StatsBar({
    required this.visitedCount,
    required this.elapsed,
    required this.distanceKm,
    required this.budget,
    required this.spent,
    required this.currency,
    required this.profileCurrency,
    required this.formatDuration,
  });

  final int visitedCount;
  final Duration? elapsed;
  final double? distanceKm;
  final double? budget;
  final double spent;
  final String currency;
  final String profileCurrency;
  final String Function(Duration) formatDuration;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final columns = <Widget>[
      if (visitedCount > 0)
        _StatColumn(
          icon: Icons.place_rounded,
          value: visitedCount.toString(),
          label: 'Stops',
          iconColor: colorScheme.primary,
        ),
      if (elapsed != null) ...[
        _StatColumn(
          icon: Icons.schedule_rounded,
          value: formatDuration(elapsed!),
          label: 'Time',
          iconColor: colorScheme.secondary,
        ),
      ],
      if (distanceKm != null) ...[
        _StatColumn(
          icon: Icons.straighten_rounded,
          value: '${distanceKm!.toStringAsFixed(0)} km',
          label: 'Distance',
          iconColor: colorScheme.tertiary,
        ),
      ],
      if (budget != null && budget! > 0) ...[
        _StatColumn(
          icon: Icons.account_balance_wallet_rounded,
          value: '${formatPrice(spent, currencyCode: currency, profileCurrencyCode: profileCurrency)}/${formatPrice(budget!, currencyCode: currency, profileCurrencyCode: profileCurrency)}',
          label: 'Spent',
          iconColor: spent <= budget!
              ? (isDark ? colorScheme.primary : AppTheme.darkGreen)
              : colorScheme.error,
        ),
      ],
    ];
    if (columns.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: List.generate(columns.length * 2 - 1, (index) {
          if (index.isOdd) {
            return Container(
              height: 32,
              width: 1,
              color: colorScheme.outlineVariant,
            );
          }
          final colIndex = index ~/ 2;
          return Expanded(child: columns[colIndex]);
        }),
      ),
    );
  }
}

class _StatColumn extends StatelessWidget {
  const _StatColumn({
    required this.icon,
    required this.value,
    required this.label,
    required this.iconColor,
  });

  final IconData icon;
  final String value;
  final String label;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 20, color: iconColor),
        const SizedBox(height: 6),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
              color: colorScheme.onSurface,
            ),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: colorScheme.onSurfaceVariant.withAlpha(180),
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Auto-Playing & Swipeable Pro Tips Carousel
// ---------------------------------------------------------------------------
class _ProTipsCarousel extends StatefulWidget {
  const _ProTipsCarousel({required this.tips});

  final List<String> tips;

  @override
  State<_ProTipsCarousel> createState() => _ProTipsCarouselState();
}

class _ProTipsCarouselState extends State<_ProTipsCarousel> {
  late final PageController _pageController;
  int _currentPage = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _pageController = PageController();
    if (widget.tips.length > 1) {
      _timer = Timer.periodic(const Duration(seconds: 5), (timer) {
        if (_pageController.hasClients) {
          final nextPage = (_currentPage + 1) % widget.tips.length;
          _pageController.animateToPage(
            nextPage,
            duration: const Duration(milliseconds: 350),
            curve: Curves.easeInOut,
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (widget.tips.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Carousel Header
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.lightbulb_rounded,
                    size: 16,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'Pro tips for next time',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
              if (widget.tips.length > 1)
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: colorScheme.primary.withAlpha(20),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${_currentPage + 1}/${widget.tips.length}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w700,
                      fontSize: 10,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          // Scrollable Text
          SizedBox(
            height: 44,
            child: PageView.builder(
              controller: _pageController,
              onPageChanged: (page) {
                setState(() {
                  _currentPage = page;
                });
              },
              itemCount: widget.tips.length,
              itemBuilder: (context, index) {
                return Text(
                  widget.tips[index],
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Sleek Action Button Widget
// ---------------------------------------------------------------------------
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Tooltip(
      message: tooltip,
      child: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: colorScheme.outlineVariant,
            width: 1.2,
          ),
        ),
        child: IconButton(
          icon: Icon(icon, size: 20, color: colorScheme.onSurface),
          onPressed: onPressed,
          style: IconButton.styleFrom(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
      ),
    );
  }
}
