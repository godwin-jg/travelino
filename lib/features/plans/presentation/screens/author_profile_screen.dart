import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/features/plans/data/author_profile.dart';
import 'package:travelino/features/plans/data/plan_adoption_service.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';
import 'package:travelino/features/plans/presentation/providers/plan_template_providers.dart';
import 'package:travelino/features/plans/presentation/widgets/plan_template_card.dart';

/// Public creator page: a traveller's identity, aggregate stats, and the plans
/// they've published. Reached by tapping an author anywhere in the app.
class AuthorProfileScreen extends ConsumerWidget {
  const AuthorProfileScreen({super.key, required this.userId});

  final String userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profileAsync = ref.watch(authorProfileProvider(userId));
    final plansAsync = ref.watch(authorTemplatesProvider(userId));

    return BackToFallback(
      fallback: '/home',
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => popOrGo(context, '/home'),
          ),
          title: const Text('Creator'),
        ),
        body: profileAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) =>
              const Center(child: Text('Could not load this creator.')),
          data: (profile) {
            if (profile == null) {
              return const Center(child: Text('Creator not found.'));
            }
            return RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(authorProfileProvider(userId));
                ref.invalidate(authorTemplatesProvider(userId));
              },
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  _Header(profile: profile),
                  const SizedBox(height: 20),
                  Text('Plans',
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  plansAsync.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (_, __) => const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('Could not load plans.'),
                    ),
                    data: (plans) {
                      if (plans.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Text('No published plans yet.',
                              style: Theme.of(context).textTheme.bodyMedium),
                        );
                      }
                      return Column(
                        children: [
                          for (final p in plans)
                            CompactPlanTemplateTile(template: p, showHub: true),
                        ],
                      );
                    },
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.profile});

  final AuthorProfile profile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final currentUid = ref.watch(supabaseUserIdProvider);
    final isOwn = currentUid != null && currentUid == profile.id;

    return Column(
      children: [
        Row(
          children: [
            CircleAvatar(
              radius: 32,
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
              backgroundImage: profile.avatarUrl != null
                  ? CachedNetworkImageProvider(profile.avatarUrl!)
                  : null,
              child: profile.avatarUrl == null
                  ? Icon(Icons.person_rounded,
                      size: 32, color: theme.colorScheme.onSurfaceVariant)
                  : null,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                profile.name,
                style: theme.textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            if (!isOwn && currentUid != null) ...[
              const SizedBox(width: 8),
              _FollowButton(profile: profile),
            ],
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            _Stat(value: '${profile.planCount}', label: 'Plans'),
            _Stat(value: '${profile.followerCount}', label: 'Followers'),
            _Stat(value: '${profile.totalAdoptions}', label: 'Adoptions'),
            _Stat(
              value: profile.avgRating != null
                  ? '★ ${profile.avgRating!.toStringAsFixed(1)}'
                  : '—',
              label: 'Avg rating',
            ),
          ],
        ),
      ],
    );
  }
}

class _FollowButton extends ConsumerStatefulWidget {
  const _FollowButton({required this.profile});

  final AuthorProfile profile;

  @override
  ConsumerState<_FollowButton> createState() => _FollowButtonState();
}

class _FollowButtonState extends ConsumerState<_FollowButton> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final following = widget.profile.isFollowing;
    Future<void> toggle() async {
      if (_busy) return;
      setState(() => _busy = true);
      await ref
          .read(planTemplateRepositoryProvider)
          .toggleFollow(widget.profile.id, follow: !following);
      ref.invalidate(authorProfileProvider(widget.profile.id));
      ref.invalidate(followingFeedProvider);
      if (mounted) setState(() => _busy = false);
    }

    final child = _busy
        ? const SizedBox(
            width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
        : Text(following ? 'Following' : 'Follow');

    return following
        ? OutlinedButton(onPressed: toggle, child: child)
        : FilledButton(onPressed: toggle, child: child);
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Column(
        children: [
          Text(value,
              style: theme.textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 2),
          Text(label,
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}
