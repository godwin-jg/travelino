import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:travelino/core/providers/profile_currency_provider.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/shared/models/journal_entry.dart';
import 'package:travelino/shared/models/trip.dart';

class TripStoryCard extends ConsumerWidget {
  const TripStoryCard({
    super.key,
    required this.trip,
    required this.entries,
    required this.stopsVisited,
    required this.totalDistanceKm,
    this.spent,
    this.narrative,
  });

  final Trip trip;
  final List<JournalEntry> entries;
  final int stopsVisited;
  final double totalDistanceKm;

  /// What the trip cost: pass `selectedEntryFees(stops)` when the stops are
  /// loaded. Falls back to the stored `trips.budget_spent`.
  final double? spent;
  final String? narrative;

  List<String> get _photoUrls => entries
      .where((e) => e.entryType == 'photo' && e.photoUrl != null)
      .map((e) => e.photoUrl!)
      .toList();

  String get _duration {
    final start = trip.startedAt ?? trip.createdAt;
    final end = trip.completedAt ?? DateTime.now();
    final diff = end.difference(start);
    if (diff.inDays > 0) return '${diff.inDays}d ${diff.inHours % 24}h';
    return '${diff.inHours}h ${diff.inMinutes % 60}m';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final dateFormat = DateFormat('MMM d, yyyy');
    final profileCurrency = ref.watch(profileCurrencyProvider);
    final tripCurrency = trip.currency ?? profileCurrency;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF00897B),
            Color(0xFF004D40),
            Color(0xFF1A237E),
          ],
          stops: [0.0, 0.5, 1.0],
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF004D40).withValues(alpha: 0.4),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 28, 24, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    trip.title ?? 'My Trip',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Icon(Icons.trip_origin,
                          color: Colors.white70, size: 14),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          trip.startLocationName,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: Colors.white70,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8),
                        child: Icon(Icons.arrow_forward,
                            color: Colors.white54, size: 14),
                      ),
                      Flexible(
                        child: Text(
                          trip.endLocationName,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: Colors.white70,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${dateFormat.format(trip.startedAt ?? trip.createdAt)}'
                    ' – '
                    '${dateFormat.format(trip.completedAt ?? DateTime.now())}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: Colors.white54,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  _StatChip(
                    icon: Icons.straighten,
                    value: '${totalDistanceKm.toStringAsFixed(0)} km',
                    label: 'Distance',
                  ),
                  const SizedBox(width: 8),
                  _StatChip(
                    icon: Icons.schedule,
                    value: _duration,
                    label: 'Duration',
                  ),
                  const SizedBox(width: 8),
                  _StatChip(
                    icon: Icons.place,
                    value: '$stopsVisited',
                    label: 'Stops',
                  ),
                  const SizedBox(width: 8),
                  _StatChip(
                    icon: Icons.account_balance_wallet,
                    value: formatPrice(
                      spent ?? trip.budgetSpent,
                      currencyCode: tripCurrency,
                      profileCurrencyCode: profileCurrency,
                    ),
                    label: 'Spent',
                  ),
                ],
              ),
            ),
            if (_photoUrls.isNotEmpty) ...[
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _PhotoGrid(photoUrls: _photoUrls),
              ),
            ],
            if (narrative != null && narrative!.isNotEmpty) ...[
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  narrative!,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: Colors.white.withValues(alpha: 0.9),
                    height: 1.6,
                    fontFamily: 'Georgia',
                  ),
                  maxLines: 8,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(
                    'Travelino',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: Colors.white38,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  const _StatChip({
    required this.icon,
    required this.value,
    required this.label,
  });

  final IconData icon;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          children: [
            Icon(icon, color: Colors.white70, size: 18),
            const SizedBox(height: 4),
            Text(
              value,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.6),
                fontSize: 10,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PhotoGrid extends StatelessWidget {
  const _PhotoGrid({required this.photoUrls});

  final List<String> photoUrls;

  @override
  Widget build(BuildContext context) {
    final displayCount = photoUrls.length.clamp(0, 4);
    final remaining = photoUrls.length - displayCount;

    return SizedBox(
      height: 100,
      child: Row(
        children: [
          for (int i = 0; i < displayCount; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: CachedNetworkImage(
                      imageUrl: photoUrls[i],
                      fit: BoxFit.cover,
                      placeholder: (context, url) => Container(
                        color: Colors.white12,
                      ),
                      errorWidget: (context, url, error) => Container(
                        color: Colors.white12,
                        child: const Icon(Icons.broken_image,
                            color: Colors.white38),
                      ),
                    ),
                  ),
                  if (i == displayCount - 1 && remaining > 0)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        color: Colors.black54,
                        alignment: Alignment.center,
                        child: Text(
                          '+$remaining',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 20,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
