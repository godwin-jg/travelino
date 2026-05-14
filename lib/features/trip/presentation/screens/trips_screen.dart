import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/home/presentation/widgets/trip_card.dart';
import 'package:travelino/shared/widgets/compass_loading_indicator.dart';

class TripsScreen extends ConsumerStatefulWidget {
  const TripsScreen({super.key});

  @override
  ConsumerState<TripsScreen> createState() => _TripsScreenState();
}

class _TripsScreenState extends ConsumerState<TripsScreen> {
  String _filter = 'all';

  // Pending-delete state: the trip ID queued for deletion.
  // Set to null on Undo to cancel the upcoming deletion.
  String? _pendingDeleteId;

  static const _filters = ['all', 'draft', 'planned', 'active', 'completed'];

  String _filterLabel(String filter) {
    return switch (filter) {
      'all' => 'All',
      'draft' => 'Draft',
      'active' => 'Active',
      'planned' => 'Planned',
      'completed' => 'Completed',
      _ => filter,
    };
  }

  IconData _filterIcon(String filter) {
    return switch (filter) {
      'active' => Icons.directions_car_rounded,
      'draft' => Icons.edit_note_rounded,
      'planned' => Icons.schedule_rounded,
      'completed' => Icons.check_circle_outline_rounded,
      _ => Icons.list_rounded,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final tripsAsync = ref.watch(recentTripsProvider);

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(recentTripsProvider),
        color: AppTheme.limeGreen,
        child: CustomScrollView(
          slivers: [
            SliverAppBar(
              floating: true,
              snap: true,
              automaticallyImplyLeading: false,
              backgroundColor: colorScheme.surface,
              surfaceTintColor: Colors.transparent,
              title: Text(
                'Your Trips',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                ),
              ),
              actions: [
                IconButton(
                  onPressed: () =>
                      StatefulNavigationShell.of(context).goBranch(0),
                  icon: const Icon(Icons.add_rounded),
                  tooltip: 'Plan a new trip',
                ),
                const SizedBox(width: 4),
              ],
            ),

            // Filter chips
            SliverToBoxAdapter(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                child: Row(
                  children: _filters.map((f) {
                    final isActive = _filter == f;
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        label: Text(_filterLabel(f)),
                        avatar: Icon(
                          _filterIcon(f),
                          size: 16,
                          color: isActive
                              ? colorScheme.primary
                              : colorScheme.onSurfaceVariant,
                        ),
                        selected: isActive,
                        onSelected: (_) => setState(() => _filter = f),
                        showCheckmark: false,
                        side: BorderSide.none,
                        backgroundColor: colorScheme.surfaceContainerHighest
                            .withAlpha(80),
                        selectedColor: colorScheme.primary.withAlpha(30),
                        labelStyle: theme.textTheme.labelMedium?.copyWith(
                          fontWeight:
                              isActive ? FontWeight.w700 : FontWeight.w500,
                          color: isActive
                              ? colorScheme.primary
                              : colorScheme.onSurfaceVariant,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),

            const SliverToBoxAdapter(child: SizedBox(height: 8)),

            // Trip list
            tripsAsync.when(
              data: (trips) {
                final filtered = _filter == 'all'
                    ? trips
                    : trips.where((t) => t.effectiveStatus == _filter).toList();

                if (filtered.isEmpty) {
                  return SliverFillRemaining(
                    hasScrollBody: false,
                    child: _EmptyState(
                      filter: _filter,
                      hasTripsButFiltered: trips.isNotEmpty,
                      onPlanTrip: () =>
                          StatefulNavigationShell.of(context).goBranch(0),
                    ),
                  );
                }

                return SliverPadding(
                  padding: const EdgeInsets.only(bottom: 100),
                  sliver: SliverList.builder(
                    itemCount: filtered.length,
                    itemBuilder: (context, index) {
                      final trip = filtered[index];
                      return Dismissible(
                        key: ValueKey(trip.id),
                        direction: DismissDirection.endToStart,
                        background: Container(
                          alignment: Alignment.centerRight,
                          padding: const EdgeInsets.only(right: 24),
                          margin: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 4),
                          decoration: BoxDecoration(
                            color: colorScheme.errorContainer,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.delete_outline_rounded,
                                  color: colorScheme.onErrorContainer),
                              const SizedBox(height: 4),
                              Text(
                                'Delete',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onErrorContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        confirmDismiss: (_) async {
                          // Always allow the dismiss animation to proceed.
                          return true;
                        },
                        onDismissed: (_) {
                          final tripId = trip.id;
                          final tripLabel = trip.title ??
                              '${trip.startLocationName} → ${trip.endLocationName}';

                          // Mark this trip as pending-delete (cancels any
                          // prior pending delete for a different trip).
                          _pendingDeleteId = tripId;

                          // Schedule actual deletion after 4 s.
                          Future.delayed(
                            const Duration(seconds: 4),
                            () async {
                              if (_pendingDeleteId == tripId) {
                                _pendingDeleteId = null;
                                await ref
                                    .read(tripRepositoryProvider)
                                    .deleteTrip(tripId);
                                ref.invalidate(recentTripsProvider);
                              }
                            },
                          );

                          ScaffoldMessenger.of(context)
                              .clearSnackBars();
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                '"$tripLabel" deleted',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              duration: const Duration(seconds: 4),
                              action: SnackBarAction(
                                label: 'Undo',
                                onPressed: () {
                                  if (_pendingDeleteId == tripId) {
                                    _pendingDeleteId = null;
                                  }
                                  // Re-fetch so the item reappears.
                                  ref.invalidate(recentTripsProvider);
                                },
                              ),
                            ),
                          );
                        },
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0, end: 1),
                          duration: Duration(
                            milliseconds: 350 + (index.clamp(0, 6) * 60),
                          ),
                          curve: Curves.easeOutCubic,
                          builder: (context, value, child) {
                            return Opacity(
                              opacity: value,
                              child: Transform.translate(
                                offset: Offset(0, 20 * (1 - value)),
                                child: child,
                              ),
                            );
                          },
                          child: TripCard(
                            trip: trip,
                            onTap: () => context.push('/trip/${trip.id}'),
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
              loading: () => const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CompassLoadingIndicator()),
              ),
              error: (err, _) => SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.cloud_off_rounded,
                        size: 48,
                        color: colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(height: 12),
                      Text("Couldn't load trips",
                          style: theme.textTheme.bodyLarge),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () => ref.invalidate(recentTripsProvider),
                        child: const Text('Try again'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.filter,
    required this.hasTripsButFiltered,
    required this.onPlanTrip,
  });

  final String filter;
  final bool hasTripsButFiltered;
  final VoidCallback onPlanTrip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final isFiltered = hasTripsButFiltered && filter != 'all';
    final icon = isFiltered ? Icons.filter_list_off_rounded : Icons.luggage_outlined;
    final title = isFiltered ? 'No ${_filterTitle(filter)} trips' : 'No adventures yet';
    final subtitle = isFiltered
        ? 'Try a different filter'
        : 'Plan a trip from the Home tab\nand it will show up here.';

    return Padding(
      padding: const EdgeInsets.all(40),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 80,
            height: 80,
            decoration: BoxDecoration(
              color: colorScheme.primary.withAlpha(25),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 36, color: colorScheme.primary),
          ),
          const SizedBox(height: 20),
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          if (!isFiltered) ...[
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: onPlanTrip,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Plan a trip'),
            ),
          ],
        ],
      ),
    );
  }

  String _filterTitle(String filter) {
    return switch (filter) {
      'draft' => 'in-progress',
      _ => filter,
    };
  }
}
