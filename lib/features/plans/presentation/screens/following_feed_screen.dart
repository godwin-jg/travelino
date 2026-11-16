import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/features/plans/presentation/providers/plan_template_providers.dart';
import 'package:travelino/features/plans/presentation/widgets/load_more_button.dart';
import 'package:travelino/features/plans/presentation/widgets/plan_template_card.dart';

/// A feed of the newest plans from creators the user follows.
class FollowingFeedScreen extends ConsumerWidget {
  const FollowingFeedScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final feedAsync = ref.watch(followingFeedProvider);

    return BackToFallback(
      fallback: '/home',
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => popOrGo(context, '/home'),
          ),
          title: const Text('Following'),
        ),
        body: feedAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) =>
              const Center(child: Text('Could not load your feed.')),
          data: (paged) {
            final plans = paged.items;
            if (plans.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.group_outlined,
                          size: 56, color: theme.colorScheme.onSurfaceVariant),
                      const SizedBox(height: 12),
                      Text('Follow some creators',
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 6),
                      Text(
                        "Plans from people you follow will show up here. Open a "
                        "plan, tap the author, and hit Follow.",
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              );
            }
            return RefreshIndicator(
              onRefresh: () async => ref.invalidate(followingFeedProvider),
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                itemCount: plans.length + (paged.hasMore ? 1 : 0),
                separatorBuilder: (_, __) => Divider(
                  height: 1,
                  color:
                      theme.colorScheme.outlineVariant.withValues(alpha: 0.3),
                ),
                itemBuilder: (context, i) => i == plans.length
                    ? LoadMoreButton(
                        loading: paged.loadingMore,
                        onLoadMore:
                            ref.read(followingFeedProvider.notifier).loadMore,
                      )
                    : CompactPlanTemplateTile(
                        template: plans[i],
                        showHub: true,
                      ),
              ),
            );
          },
        ),
      ),
    );
  }
}
