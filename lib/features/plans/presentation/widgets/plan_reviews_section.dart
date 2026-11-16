import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/ui/widgets/app_toast.dart';
import 'package:travelino/features/plans/data/plan_adoption_service.dart';
import 'package:travelino/features/plans/data/plan_review.dart';
import 'package:travelino/features/plans/data/plan_template.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';
import 'package:travelino/features/plans/presentation/providers/plan_template_providers.dart';
import 'package:travelino/features/plans/presentation/widgets/load_more_button.dart';
import 'package:travelino/features/plans/presentation/widgets/rating_stars.dart';

/// Reviews block on the plan detail screen: the community's written takes on a
/// plan, plus the current user's own review with edit/delete, and report on
/// others'. The closing move of the Letterboxd-style social loop.
class PlanReviewsSection extends ConsumerWidget {
  const PlanReviewsSection({super.key, required this.template});

  final PlanTemplate template;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final reviewsAsync = ref.watch(reviewsForTemplateProvider(template.id));
    final myReview = ref.watch(myReviewProvider(template.id)).valueOrNull;

    // The list is paginated, so count from the plan's denormalized
    // review_count (the passed-in template can be a little stale, hence max).
    final loaded = reviewsAsync.valueOrNull?.items.length ?? 0;
    final total = math.max(template.reviewCount, loaded);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              total == 0 ? 'Reviews' : 'Reviews ($total)',
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: () => _openWriteSheet(context, ref, myReview),
              icon: Icon(myReview != null
                  ? Icons.edit_outlined
                  : Icons.rate_review_outlined),
              label: Text(myReview != null ? 'Edit yours' : 'Write a review'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        reviewsAsync.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, __) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text('Could not load reviews.',
                style: theme.textTheme.bodyMedium),
          ),
          data: (paged) {
            final list = paged.items;
            if (list.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  'No reviews yet — be the first to share how this plan went.',
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              );
            }
            return Column(
              children: [
                for (final r in list)
                  _ReviewTile(review: r, templateId: template.id),
                if (paged.hasMore)
                  LoadMoreButton(
                    loading: paged.loadingMore,
                    label: 'Show more reviews',
                    onLoadMore: ref
                        .read(reviewsForTemplateProvider(template.id).notifier)
                        .loadMore,
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Future<void> _openWriteSheet(
    BuildContext context,
    WidgetRef ref,
    PlanReview? existing,
  ) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _WriteReviewSheet(
        templateId: template.id,
        initialBody: existing?.body,
      ),
    );
    if (saved == true) {
      ref.invalidate(reviewsForTemplateProvider(template.id));
      ref.invalidate(myReviewProvider(template.id));
      ref.invalidate(planTemplateByIdProvider(template.id));
    }
  }
}

class _ReviewTile extends ConsumerWidget {
  const _ReviewTile({required this.review, required this.templateId});

  final PlanReview review;
  final String templateId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final currentUid = ref.watch(supabaseUserIdProvider);
    final isMine = currentUid != null && currentUid == review.userId;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
                backgroundImage: review.authorAvatarUrl != null
                    ? CachedNetworkImageProvider(review.authorAvatarUrl!)
                    : null,
                child: review.authorAvatarUrl == null
                    ? Icon(Icons.person_rounded,
                        size: 18, color: theme.colorScheme.onSurfaceVariant)
                    : null,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            isMine ? 'You' : review.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        if (review.rating != null) ...[
                          const SizedBox(width: 8),
                          RatingStars(value: review.rating!.toDouble(), size: 13),
                        ],
                      ],
                    ),
                    Text(
                      _ago(review.createdAt),
                      style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              _ReviewMenu(
                isMine: isMine,
                onEdit: isMine ? () => _edit(context, ref) : null,
                onDelete: isMine ? () => _delete(context, ref) : null,
                onReport: isMine ? null : () => _report(context, ref),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(review.body,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.4)),
        ],
      ),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) =>
          _WriteReviewSheet(templateId: templateId, initialBody: review.body),
    );
    if (saved == true) {
      ref.invalidate(reviewsForTemplateProvider(templateId));
      ref.invalidate(myReviewProvider(templateId));
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete your review?'),
        content: const Text('This removes your review from this plan.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(planTemplateRepositoryProvider).deleteMyReview(templateId);
      ref.invalidate(reviewsForTemplateProvider(templateId));
      ref.invalidate(myReviewProvider(templateId));
      if (context.mounted) context.showSuccessToast('Review deleted');
    } on ContentUnderReviewException catch (e) {
      if (context.mounted) context.showErrorToast(e.message);
    } catch (_) {
      if (context.mounted) {
        context.showErrorToast("Couldn't delete your review. Please try again.");
      }
    }
  }

  Future<void> _report(BuildContext context, WidgetRef ref) async {
    const reasons = [
      'Inappropriate or offensive',
      'Spam or advertising',
      'Off-topic or misleading',
      'Other',
    ];
    final reason = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text('Report this review',
                  style: Theme.of(ctx)
                      .textTheme
                      .titleLarge
                      ?.copyWith(fontWeight: FontWeight.w800)),
            ),
            for (final r in reasons)
              ListTile(title: Text(r), onTap: () => Navigator.pop(ctx, r)),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (reason == null) return;
    try {
      await ref
          .read(planTemplateRepositoryProvider)
          .reportReview(review.id, reason: reason);
      ref.invalidate(reviewsForTemplateProvider(templateId));
      if (context.mounted) {
        context.showSuccessToast('Thanks — our team will take a look');
      }
    } catch (_) {
      if (context.mounted) {
        context.showErrorToast("Couldn't submit your report. Please try again.");
      }
    }
  }
}

class _ReviewMenu extends StatelessWidget {
  const _ReviewMenu({
    required this.isMine,
    this.onEdit,
    this.onDelete,
    this.onReport,
  });

  final bool isMine;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final VoidCallback? onReport;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_horiz_rounded, size: 20),
      onSelected: (v) {
        switch (v) {
          case 'edit':
            onEdit?.call();
          case 'delete':
            onDelete?.call();
          case 'report':
            onReport?.call();
        }
      },
      itemBuilder: (_) => [
        if (isMine) ...[
          const PopupMenuItem(value: 'edit', child: Text('Edit')),
          const PopupMenuItem(value: 'delete', child: Text('Delete')),
        ] else
          const PopupMenuItem(value: 'report', child: Text('Report')),
      ],
    );
  }
}

/// Compose / edit a review. Pops `true` when a review was saved.
class _WriteReviewSheet extends ConsumerStatefulWidget {
  const _WriteReviewSheet({required this.templateId, this.initialBody});

  final String templateId;
  final String? initialBody;

  @override
  ConsumerState<_WriteReviewSheet> createState() => _WriteReviewSheetState();
}

class _WriteReviewSheetState extends ConsumerState<_WriteReviewSheet> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initialBody ?? '');
  bool _saving = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final body = _ctrl.text.trim();
    if (body.isEmpty || _saving) return;
    setState(() => _saving = true);
    try {
      await ref
          .read(planTemplateRepositoryProvider)
          .upsertReview(widget.templateId, body);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        context.showErrorToast("Couldn't save your review. Please try again.");
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final editing = (widget.initialBody ?? '').isNotEmpty;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 4, 20, bottomInset + 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(editing ? 'Edit your review' : 'Write a review',
              style: theme.textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 12),
          TextField(
            controller: _ctrl,
            autofocus: true,
            maxLines: 6,
            minLines: 4,
            maxLength: 2000,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              hintText: 'How was this plan? What worked, what to skip…',
              filled: true,
              fillColor: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.4),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: 50,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : Text(editing ? 'Save changes' : 'Post review'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact "x time ago" string for review timestamps.
String _ago(DateTime dt) {
  final d = DateTime.now().difference(dt);
  if (d.inDays >= 365) return '${(d.inDays / 365).floor()}y ago';
  if (d.inDays >= 30) return '${(d.inDays / 30).floor()}mo ago';
  if (d.inDays >= 1) return '${d.inDays}d ago';
  if (d.inHours >= 1) return '${d.inHours}h ago';
  if (d.inMinutes >= 1) return '${d.inMinutes}m ago';
  return 'just now';
}
