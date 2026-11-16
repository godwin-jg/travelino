import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/features/plans/presentation/providers/plan_template_providers.dart';
import 'package:travelino/features/plans/presentation/widgets/plan_template_card.dart';

/// Searchable, sortable catalog of every published community/curated plan —
/// the "browse all plans" surface of the Letterboxd-style discovery loop.
class PlanDiscoverScreen extends ConsumerStatefulWidget {
  const PlanDiscoverScreen({super.key});

  @override
  ConsumerState<PlanDiscoverScreen> createState() => _PlanDiscoverScreenState();
}

class _PlanDiscoverScreenState extends ConsumerState<PlanDiscoverScreen> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 400) {
      ref.read(paginatedTemplatesProvider.notifier).loadMore();
    }
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      final notifier = ref.read(paginatedTemplatesProvider.notifier);
      final filters = ref.read(paginatedTemplatesProvider).filters;
      notifier.setFilters(filters.copyWith(query: value.trim()));
    });
  }

  Future<void> _selectSort(TemplateSort sort) async {
    final notifier = ref.read(paginatedTemplatesProvider.notifier);
    final filters = ref.read(paginatedTemplatesProvider).filters;
    if (sort == TemplateSort.nearby) {
      // Nearby ranks by distance from the user's current location.
      final loc = await ref.read(userLocationProvider.future);
      if (!mounted) return;
      notifier.setFilters(filters.copyWith(
        sort: sort,
        lat: loc?.lat,
        lng: loc?.lng,
      ));
    } else {
      notifier.setFilters(filters.copyWith(sort: sort));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(paginatedTemplatesProvider);

    return BackToFallback(
      fallback: '/home',
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => popOrGo(context, '/home'),
          ),
          title: const Text('Discover plans'),
          actions: [
            IconButton(
              tooltip: 'Following',
              icon: const Icon(Icons.group_outlined),
              onPressed: () => context.push('/plans/following'),
            ),
            IconButton(
              tooltip: 'Want to go',
              icon: const Icon(Icons.bookmark_border_rounded),
              onPressed: () => context.push('/plans/saved'),
            ),
          ],
        ),
        body: Column(
          children: [
            // Search
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                controller: _searchCtrl,
                textInputAction: TextInputAction.search,
                onChanged: _onQueryChanged,
                decoration: InputDecoration(
                  hintText: 'Search by place or plan…',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _searchCtrl.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () {
                            _searchCtrl.clear();
                            _onQueryChanged('');
                            setState(() {});
                          },
                        ),
                  isDense: true,
                  filled: true,
                  fillColor: theme.colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.4),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            // Sort chips
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final sort in TemplateSort.values) ...[
                    ChoiceChip(
                      label: Text(sort.label),
                      selected: state.filters.sort == sort &&
                          state.filters.query.isEmpty,
                      onSelected: (_) => _selectSort(sort),
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(child: _buildBody(context, state)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, PaginatedTemplatesState state) {
    if (state.status == DiscoveryStatus.loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.status == DiscoveryStatus.error) {
      return _Message(
        icon: Icons.cloud_off_rounded,
        text: "Couldn't load plans. Pull to retry.",
        onRetry: () => ref.read(paginatedTemplatesProvider.notifier).loadInitial(),
      );
    }
    if (state.templates.isEmpty) {
      return const _Message(
        icon: Icons.travel_explore_rounded,
        text: 'No plans match yet — try a different search or sort.',
      );
    }

    return RefreshIndicator(
      onRefresh: () =>
          ref.read(paginatedTemplatesProvider.notifier).loadInitial(),
      child: ListView.separated(
        controller: _scrollCtrl,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        itemCount: state.templates.length + (state.isLoadingMore ? 1 : 0),
        separatorBuilder: (_, __) => Divider(
          height: 1,
          color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.3),
        ),
        itemBuilder: (context, index) {
          if (index >= state.templates.length) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          return CompactPlanTemplateTile(
            template: state.templates[index],
            showHub: true,
          );
        },
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, this.onRetry});

  final IconData icon;
  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              text,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              FilledButton.tonal(
                onPressed: onRetry,
                child: const Text('Try again'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
