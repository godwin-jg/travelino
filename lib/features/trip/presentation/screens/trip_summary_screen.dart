import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:travelino/core/providers/profile_currency_provider.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';

final _visitedStopsProvider =
    FutureProvider.family<Set<String>, String>((ref, tripId) async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getStringList('visited_stops_$tripId')?.toSet() ?? {};
});

/// Post-trip summary screen — shown immediately after the user marks a trip
/// as complete. Celebrates the journey and surfaces key stats before sending
/// the user back home.
///
/// Reads live from [tripDetailProvider] so `completedAt` is accurate even if
/// the DB write finishes slightly after navigation. Falls back to `DateTime.now()`
/// for the elapsed-time stat if `completedAt` is not yet populated.
class TripSummaryScreen extends ConsumerWidget {
  const TripSummaryScreen({super.key, required this.tripId});

  final String tripId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final tripAsync = ref.watch(tripDetailProvider(tripId));
    final stopsAsync = ref.watch(tripStopsProvider(tripId));
    final profileCurrency = ref.watch(profileCurrencyProvider);

    return Scaffold(
      body: tripAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => const Center(child: Text('Could not load trip summary.')),
        data: (trip) {
          if (trip == null) {
            return const Center(child: Text('Trip not found'));
          }

          final stops = stopsAsync.valueOrNull ?? const [];
          final selected = stops.where((s) => s.isSelected).toList();
          // Prefer drive-mode visited set; fall back to selected count.
          final visitedIds =
              ref.watch(_visitedStopsProvider(tripId)).valueOrNull;
          final visitedCount = (visitedIds != null && visitedIds.isNotEmpty)
              ? stops.where((s) => visitedIds.contains(s.id)).length
              : selected.length;

          // Duration: prefer DB-stamped completedAt, fall back to now.
          final endTime = trip.completedAt ?? DateTime.now();
          final startTime = trip.startedAt;
          final elapsed = startTime != null ? endTime.difference(startTime) : null;

          final itinerary = trip.aiItinerary;
          final distanceKm =
              (itinerary?['total_distance_km'] as num?)?.toDouble();
          final budget = trip.budget;
          final spent = trip.budgetSpent;
          final title =
              trip.title ?? '${trip.startLocationName} → ${trip.endLocationName}';

          return CustomScrollView(
            slivers: [
              // ── Celebration header ────────────────────────────────────────
              SliverToBoxAdapter(
                child: _CelebrationHeader(
                  title: title,
                  startName: trip.startLocationName,
                  endName: trip.endLocationName,
                  completedAt: endTime,
                ),
              ),

              // ── Stats grid ────────────────────────────────────────────────
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
                sliver: SliverGrid(
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 1.5,
                  ),
                  delegate: SliverChildListDelegate([
                    _StatCard(
                      icon: Icons.place_rounded,
                      label: 'Stops visited',
                      value: visitedCount.toString(),
                      color: colorScheme.primaryContainer,
                      onColor: colorScheme.onPrimaryContainer,
                    ),
                    if (elapsed != null)
                      _StatCard(
                        icon: Icons.schedule_rounded,
                        label: 'Time on road',
                        value: _formatDuration(elapsed),
                        color: colorScheme.secondaryContainer,
                        onColor: colorScheme.onSecondaryContainer,
                      ),
                    if (distanceKm != null)
                      _StatCard(
                        icon: Icons.straighten_rounded,
                        label: 'Distance',
                        value: '${distanceKm.toStringAsFixed(0)} km',
                        color: colorScheme.tertiaryContainer,
                        onColor: colorScheme.onTertiaryContainer,
                      ),
                    if (budget != null && budget > 0)
                      _StatCard(
                        icon: Icons.account_balance_wallet_rounded,
                        label: 'Budget used',
                        value: '${formatPrice(spent, currencyCode: trip.currency ?? profileCurrency, profileCurrencyCode: profileCurrency)} / ${formatPrice(budget, currencyCode: trip.currency ?? profileCurrency, profileCurrencyCode: profileCurrency)}',
                        color: spent <= budget
                            ? AppTheme.limeGreen.withAlpha(40)
                            : colorScheme.errorContainer,
                        onColor: spent <= budget
                            ? (theme.brightness == Brightness.dark ? colorScheme.primary : AppTheme.darkGreen)
                            : colorScheme.onErrorContainer,
                      ),
                  ]),
                ),
              ),

              // ── Vibe tags ─────────────────────────────────────────────────
              if (trip.vibeTags.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Trip vibe',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: trip.vibeTags.map((tag) {
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 6),
                              decoration: BoxDecoration(
                                color: AppTheme.limeGreen.withAlpha(30),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: AppTheme.limeGreen.withAlpha(60),
                                ),
                              ),
                              child: Text(
                                tag,
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: theme.brightness == Brightness.dark ? colorScheme.primary : AppTheme.darkGreen,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ),
                  ),
                ),

              // ── Pro tips from itinerary ───────────────────────────────────
              if ((itinerary?['pro_tips'] as List?)?.isNotEmpty == true)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
                  sliver: SliverToBoxAdapter(
                    child: _ProTipsCard(
                      tips: (itinerary!['pro_tips'] as List)
                          .map((e) => e.toString())
                          .toList(),
                    ),
                  ),
                ),

              // ── Action buttons ────────────────────────────────────────────
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  20,
                  32,
                  20,
                  MediaQuery.of(context).padding.bottom + 24,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: () => context.go('/home'),
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(vertical: 16),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              icon: const Icon(Icons.home_rounded),
                              label: const Text(
                                'Back Home',
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          OutlinedButton(
                            onPressed: () {
                              final parts = <String>['🗺️ Just completed $title!'];
                              if (distanceKm != null) {
                                parts.add('📍 ${distanceKm.toStringAsFixed(0)} km covered');
                              }
                              if (elapsed != null) {
                                parts.add('⏱️ ${_formatDuration(elapsed)} on the road');
                              }
                              if (visitedCount > 0) {
                                parts.add('✅ $visitedCount stops explored');
                              }
                              parts.add('\nPlanned with Travelino 🚗');
                              Share.share(parts.join('\n'));
                            },
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                  vertical: 16, horizontal: 16),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            child: const Icon(Icons.share_rounded),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () =>
                                  context.push('/trip/$tripId/journal'),
                              style: OutlinedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 13),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              icon: const Icon(Icons.book_outlined, size: 18),
                              label: const Text('Journal'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => context.push(
                                '/trip/$tripId/reel',
                                extra: {'trip': trip},
                              ),
                              style: OutlinedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 13),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              icon:
                                  const Icon(Icons.auto_stories, size: 18),
                              label: const Text('Story'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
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
// Sub-widgets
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
    final topPad = MediaQuery.of(context).padding.top;

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppTheme.darkGreen,
            AppTheme.limeGreen.withAlpha(200),
          ],
        ),
      ),
      padding: EdgeInsets.fromLTRB(24, topPad + 24, 24, 36),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Checkmark badge
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: Colors.white.withAlpha(30),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.check_rounded,
              size: 32,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Thank you for the journey!',
            style: theme.textTheme.headlineSmall?.copyWith(
              color: Colors.white,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            title,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: Colors.white.withAlpha(220),
              fontWeight: FontWeight.w600,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 16),
          // Route line
          Row(
            children: [
              const Icon(Icons.trip_origin, size: 14, color: Colors.white),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  startName,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: Colors.white.withAlpha(200),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.arrow_forward_rounded,
                  size: 14, color: Colors.white.withAlpha(160)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  endName,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: Colors.white.withAlpha(200),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                ),
              ),
              const Icon(Icons.place_rounded, size: 14, color: Colors.white),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Completed ${DateFormat("MMM d, y 'at' h:mm a").format(completedAt)}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: Colors.white.withAlpha(160),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
    required this.onColor,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color color;
  final Color onColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Icon(icon, size: 20, color: onColor),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w900,
                  color: onColor,
                  letterSpacing: -0.3,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: onColor.withAlpha(180),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ProTipsCard extends StatelessWidget {
  const _ProTipsCard({required this.tips});
  final List<String> tips;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.lightbulb_rounded,
                  size: 16, color: AppTheme.limeGreen),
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
          const SizedBox(height: 10),
          ...tips.take(3).map((tip) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          color: AppTheme.limeGreen,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        tip,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              )),
        ],
      ),
    );
  }
}
