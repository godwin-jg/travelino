import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/services/notification_service.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/home/presentation/widgets/trip_card.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/widgets/compass_loading_indicator.dart';

class TripsScreen extends ConsumerStatefulWidget {
  const TripsScreen({super.key});

  @override
  ConsumerState<TripsScreen> createState() => _TripsScreenState();
}

class _TripsScreenState extends ConsumerState<TripsScreen> {
  String _filter = 'all';

  final ScrollController _scrollController = ScrollController();

  static const _filters = ['all', 'draft', 'planned', 'active', 'completed'];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    // Pre-fetch the next page a little before the very bottom for a seamless
    // scroll.
    if (pos.pixels >= pos.maxScrollExtent - 600) {
      ref.read(paginatedTripsProvider.notifier).loadMore();
    }
  }

  /// Takes a swiped trip out of the list at once and deletes it on the server
  /// only once its Undo snackbar has closed without Undo being tapped.
  /// Several can be pending at once: each is tracked per trip and commits on
  /// its own, including when a newer swipe replaces its snackbar.
  void _deleteWithUndo(String tripId, String tripLabel) {
    // The commit can run after this screen is disposed, so it only uses
    // objects captured now, never this State's ref.
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    final trips = container.read(paginatedTripsProvider.notifier);

    // Also takes the dismissed widget out of the tree.
    trips.removeTripOptimistic(tripId);

    var settled = false;
    var shown = false;
    void settle({required bool undo}) {
      if (settled) return;
      settled = true;
      if (!undo) {
        _commitDelete(tripId, tripLabel, trips, container, messenger);
      } else if (trips.mounted) {
        trips.undoRemove(tripId);
      }
    }

    // A snackbar dropped from the messenger's queue (another clearSnackBars
    // while it waited) never reports closing, so this commits it anyway.
    // It holds off while the snackbar has been on screen (its timeout then
    // closes it) or while the app is in the background (no frames, so the
    // snackbar may still be on its way in): committing then would leave an
    // Undo on screen that no longer does anything.
    void safetyCheck() {
      if (settled) return;
      final foreground = WidgetsBinding.instance.lifecycleState ==
          AppLifecycleState.resumed;
      if (messenger.mounted && (shown || !foreground)) {
        Timer(const Duration(seconds: 6), safetyCheck);
        return;
      }
      settle(undo: false);
    }

    // Closing an earlier trip's snackbar commits that delete now.
    messenger.clearSnackBars();
    messenger
        .showSnackBar(
          SnackBar(
            content: Text(
              '"$tripLabel" deleted',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            duration: const Duration(seconds: 4),
            persist: false,
            onVisible: () {
              shown = true;
              // Shown only after the delete was already committed: its Undo
              // could no longer bring the trip back, so take it down.
              if (settled && messenger.mounted) {
                messenger.hideCurrentSnackBar();
              }
            },
            action: SnackBarAction(
              label: 'Undo',
              onPressed: () => settle(undo: true),
            ),
          ),
        )
        .closed
        .then((reason) => settle(undo: reason == SnackBarClosedReason.action));
    Timer(const Duration(seconds: 6), safetyCheck);
  }

  Future<void> _commitDelete(
    String tripId,
    String tripLabel,
    PaginatedTripsNotifier trips,
    ProviderContainer container,
    ScaffoldMessengerState messenger,
  ) async {
    try {
      // Also removes the trip's journal photos from storage.
      await container.read(tripDetailRepositoryProvider).deleteTrip(tripId);
    } catch (e) {
      debugPrint('Failed to delete trip $tripId: $e');
      // Bring it back: it still exists on the server.
      if (trips.mounted) trips.undoRemove(tripId);
      if (mounted) {
        context.showErrorToast("Couldn't delete \"$tripLabel\". Please try again.");
      } else if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(
          content: Text("Couldn't delete \"$tripLabel\". Please try again."),
        ));
      }
      return;
    }

    if (trips.mounted) trips.commitRemove(tripId);
    // Keep home / pickers in sync with the deletion.
    container.invalidate(recentTripsProvider);
    container.invalidate(tripDetailProvider(tripId));

    // Reminders for a deleted trip would deep-link to "Trip not found".
    try {
      await NotificationService.instance.cancelTripReminders(tripId);
    } catch (e) {
      debugPrint('cancelTripReminders failed for trip $tripId: $e');
    }
  }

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
    final tripsState = ref.watch(paginatedTripsProvider);

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: () => ref.read(paginatedTripsProvider.notifier).refresh(),
        color: AppTheme.limeGreen,
        child: CustomScrollView(
          controller: _scrollController,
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

            // Trip list (paginated, infinite scroll)
            ..._buildTripSlivers(tripsState, theme, colorScheme),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildTripSlivers(
    PaginatedTripsState tripsState,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    if (tripsState.status == PaginatedTripsStatus.loading) {
      return const [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: CompassLoadingIndicator()),
        ),
      ];
    }

    if (tripsState.status == PaginatedTripsStatus.error) {
      return [
        SliverFillRemaining(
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
                Text("Couldn't load trips", style: theme.textTheme.bodyLarge),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () =>
                      ref.read(paginatedTripsProvider.notifier).refresh(),
                  child: const Text('Try again'),
                ),
              ],
            ),
          ),
        ),
      ];
    }

    final trips = tripsState.trips;
    final userId = ref.watch(currentUserProvider)?.id;
    final filtered = _filter == 'all'
        ? trips
        : trips.where((t) => t.effectiveStatus == _filter).toList();

    // Filter + pagination gap: if nothing in the loaded pages matches the
    // active filter but more pages exist on the server, keep pulling pages
    // until we find matches or run out.
    if (filtered.isEmpty && tripsState.hasMore && !tripsState.isLoadingMore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(paginatedTripsProvider.notifier).loadMore();
      });
    }

    if (filtered.isEmpty) {
      // Still searching later pages → show a spinner instead of a premature
      // "no trips" state.
      if (tripsState.hasMore || tripsState.isLoadingMore) {
        return const [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CompassLoadingIndicator()),
          ),
        ];
      }
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _EmptyState(
            filter: _filter,
            hasTripsButFiltered: trips.isNotEmpty,
            onPlanTrip: () => StatefulNavigationShell.of(context).goBranch(0),
          ),
        ),
      ];
    }

    return [
      SliverList.builder(
        itemCount: filtered.length,
        itemBuilder: (context, index) {
          final trip = filtered[index];
          return Dismissible(
            key: ValueKey(trip.id),
            // Only the owner can delete a trip; joined trips can't be swiped.
            direction: trip.userId == userId
                ? DismissDirection.endToStart
                : DismissDirection.none,
            background: Container(
              alignment: Alignment.centerRight,
              padding: const EdgeInsets.only(right: 24),
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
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
            confirmDismiss: (_) async => true,
            onDismissed: (_) => _deleteWithUndo(
              trip.id,
              trip.title ??
                  '${trip.startLocationName} → ${trip.endLocationName}',
            ),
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
                // Route to match the card's CTA: completed trips open the
                // journal ("Open journal"); everything else opens the plan.
                onTap: () => context.push(
                  trip.effectiveStatus == 'completed'
                      ? '/trip/${trip.id}/journal'
                      : '/trip/${trip.id}',
                ),
              ),
            ),
          );
        },
      ),
      // Load-more footer / bottom spacer.
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 100),
          child: Center(
            child: tripsState.isLoadingMore
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ),
    ];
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
