import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_day_header.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_route_map.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_stat_row.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_timeline_card.dart';
import 'package:travelino/features/plans/data/plan_adoption_service.dart';
import 'package:travelino/features/plans/data/plan_template.dart';
import 'package:travelino/features/plans/presentation/providers/plan_template_providers.dart';
import 'package:travelino/features/plans/presentation/widgets/plan_reviews_section.dart';
import 'package:travelino/features/plans/presentation/widgets/rating_stars.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';

/// Read-only preview of a curated plan. Renders from the template's cached
/// `ai_itinerary` and offers a single "Use this plan" CTA that clones it into
/// the user's own trip and opens trip detail.
class PlanTemplateDetailScreen extends ConsumerStatefulWidget {
  const PlanTemplateDetailScreen({
    super.key,
    required this.templateId,
    this.template,
  });

  final String templateId;

  /// Passed via navigation `extra` from the carousel to avoid a refetch. Null
  /// when opened via a deep link, in which case we load it by id.
  final PlanTemplate? template;

  @override
  ConsumerState<PlanTemplateDetailScreen> createState() =>
      _PlanTemplateDetailScreenState();
}

class _PlanTemplateDetailScreenState
    extends ConsumerState<PlanTemplateDetailScreen> {
  bool _adopting = false;

  Future<void> _adopt(PlanTemplate template) async {
    setState(() => _adopting = true);
    try {
      final trip =
          await ref.read(planAdoptionServiceProvider).adoptTemplate(template);
      if (!mounted) return;
      context.go('/trip/${trip.id}');
    } on PartialAdoptionException catch (e) {
      // The trip exists and holds the full plan — open it rather than letting
      // a retry create a duplicate.
      if (!mounted) return;
      context.showErrorToast(
        "Your trip was created, but some stops couldn't be added. "
        'Open the plan to finish setting it up.',
      );
      context.go('/trip/${e.trip.id}');
    } catch (_) {
      if (!mounted) return;
      setState(() => _adopting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not start this plan. Please try again.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final passed = widget.template;
    if (passed != null) return _buildLoaded(context, passed);

    final async = ref.watch(planTemplateByIdProvider(widget.templateId));
    return async.when(
      loading: () => const BackToFallback(
        fallback: '/home',
        child: Scaffold(body: Center(child: CircularProgressIndicator())),
      ),
      error: (_, __) => const BackToFallback(
        fallback: '/home',
        child: Scaffold(body: Center(child: Text('Could not load this plan.'))),
      ),
      data: (template) {
        if (template == null) {
          return const BackToFallback(
            fallback: '/home',
            child: Scaffold(body: Center(child: Text('Plan not found.'))),
          );
        }
        return _buildLoaded(context, template);
      },
    );
  }

  Widget _buildLoaded(BuildContext context, PlanTemplate template) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final itinerary = template.aiItinerary ?? const {};
    final timeline = (itinerary['timeline'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
    final proTips = (itinerary['pro_tips'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();

    // Group timeline events by day for a clean day-by-day preview.
    final byDay = <int, List<Map<String, dynamic>>>{};
    for (final e in timeline) {
      final day = (e['day'] as num?)?.toInt() ?? 1;
      byDay.putIfAbsent(day, () => []).add(e);
    }
    final days = byDay.keys.toList()..sort();

    // Identity-keyed global index per event, so each timeline card knows
    // whether it's the first/last node on the rail.
    final globalIndex = <Map<String, dynamic>, int>{
      for (var i = 0; i < timeline.length; i++) timeline[i]: i,
    };
    final totalEvents = timeline.length;

    const placeTypes = {
      'attraction',
      'viewpoint',
      'hidden_gem',
      'photo_op',
      'hotel',
    };
    final points = <PlanMapPoint>[];
    for (final e in timeline) {
      if (!placeTypes.contains(e['type'])) continue;
      final lat = (e['lat'] as num?)?.toDouble();
      final lng = (e['lng'] as num?)?.toDouble();
      if (lat == null || lng == null || (lat == 0 && lng == 0)) continue;
      points.add(PlanMapPoint(
        lat: lat,
        lng: lng,
        isHiddenGem: e['is_hidden_gem'] == true,
      ));
    }

    final currency = currencySymbol(template.currency);
    final currencyCode = template.currency ?? 'USD';
    final totalCost = (itinerary['total_cost_estimate'] as num?)?.round();

    return BackToFallback(
      fallback: '/home',
      child: Scaffold(
        body: CustomScrollView(
          slivers: [
            _buildHeader(context, template),
            if (points.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                sliver: SliverToBoxAdapter(
                  child: PlanRouteMap(points: points),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
              sliver: SliverToBoxAdapter(
                child: PlanStatRow(
                  stats: [
                    if (template.durationDays != null)
                      PlanStat(
                        icon: Icons.event_rounded,
                        value:
                            '${template.durationDays} ${template.durationDays == 1 ? 'day' : 'days'}',
                        label: 'Duration',
                      ),
                    if (template.distanceKm != null)
                      PlanStat(
                        icon: Icons.straighten_rounded,
                        value: '${template.distanceKm!.round()} km',
                        label: 'Distance',
                      ),
                    if (totalCost != null)
                      PlanStat(
                        icon: Icons.account_balance_wallet_rounded,
                        value: '$currency$totalCost',
                        label: 'Est. cost',
                      ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              sliver: SliverToBoxAdapter(
                child: _SocialBar(template: template),
              ),
            ),
            if (template.summary != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    template.summary!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            // Day-by-day timeline
            for (final day in days) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
                sliver: SliverToBoxAdapter(
                  child: PlanDayHeader(
                    summary: PlanDaySummary.fromEvents(day, byDay[day]!),
                    single: days.length == 1,
                    currencyCode: currencyCode,
                    profileCurrencyCode: currencyCode,
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                sliver: SliverList.builder(
                  itemCount: byDay[day]!.length,
                  itemBuilder: (context, i) {
                    final event = byDay[day]![i];
                    final idx = globalIndex[event] ?? 0;
                    return PlanTimelineCard(
                      time: event['time']?.toString() ?? '',
                      endTime: event['end_time']?.toString(),
                      title: event['title']?.toString() ?? '',
                      subtitle: event['subtitle']?.toString(),
                      type: event['type']?.toString() ?? '',
                      durationMinutes: event['duration_minutes'] as num?,
                      distanceKm: event['distance_km'] as num?,
                      costEstimate: event['cost_estimate'] as num?,
                      roadInfo: event['road_info']?.toString(),
                      tip: event['tip']?.toString(),
                      isHiddenGem: event['is_hidden_gem'] == true,
                      isFirst: idx == 0,
                      isLast: idx == totalEvents - 1,
                      day: day,
                      currencyCode: currencyCode,
                      profileCurrencyCode: currencyCode,
                    );
                  },
                ),
              ),
            ],
            // Pro tips
            if (proTips.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
                sliver: SliverToBoxAdapter(
                  child: _ProTips(tips: proTips),
                ),
              ),
            // Reviews
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 28, 20, 0),
              sliver: SliverToBoxAdapter(
                child: PlanReviewsSection(template: template),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(height: MediaQuery.of(context).padding.bottom + 100),
            ),
          ],
        ),
        bottomNavigationBar: _buildCta(context, template),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, PlanTemplate template) {
    final theme = Theme.of(context);
    final topPad = MediaQuery.of(context).padding.top;
    return SliverToBoxAdapter(
      child: Stack(
        children: [
          SizedBox(
            height: 240,
            width: double.infinity,
            child: template.coverImageUrl != null
                ? CachedNetworkImage(
                    imageUrl: template.coverImageUrl!,
                    fit: BoxFit.cover,
                    errorWidget: (_, __, ___) =>
                        Container(color: AppTheme.darkGreen),
                  )
                : Container(color: AppTheme.darkGreen),
          ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.25),
                    Colors.black.withValues(alpha: 0.65),
                  ],
                ),
              ),
            ),
          ),
          // Back button
          Positioned(
            top: topPad + 8,
            left: 8,
            child: Material(
              color: Colors.black.withValues(alpha: 0.35),
              shape: const CircleBorder(),
              child: IconButton(
                icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                onPressed: () => popOrGo(context, '/home'),
              ),
            ),
          ),
          // Top-right actions: Save (everyone); remove for the author of a
          // community plan; report for every plan the user didn't author —
          // including AI-generated and editorial ones (Play AI-generated
          // content policy).
          Positioned(
            top: topPad + 8,
            right: 8,
            child: Row(
              children: [
                _SaveButton(templateId: template.id),
                if (_isMine(template) && template.source == 'community') ...[
                  const SizedBox(width: 8),
                  Material(
                    color: Colors.black.withValues(alpha: 0.35),
                    shape: const CircleBorder(),
                    child: IconButton(
                      icon: const Icon(Icons.delete_outline_rounded,
                          color: Colors.white),
                      tooltip: 'Remove from Trending',
                      onPressed: () => _confirmRemove(context, template),
                    ),
                  ),
                ] else if (!_isMine(template)) ...[
                  const SizedBox(width: 8),
                  Material(
                    color: Colors.black.withValues(alpha: 0.35),
                    shape: const CircleBorder(),
                    child: IconButton(
                      icon:
                          const Icon(Icons.flag_outlined, color: Colors.white),
                      tooltip: 'Report this plan',
                      onPressed: () => _confirmReport(context, template),
                    ),
                  ),
                ],
              ],
            ),
          ),
          // Licence credit for a Wikimedia Commons cover photo, below the
          // action buttons so it never covers the title.
          if (PhotoCreditLabel.forImageUrl(template.coverImageUrl,
                  onPhoto: true)
              case final credit?)
            Positioned(top: topPad + 56, right: 12, child: credit),
          Positioned(
            left: 20,
            right: 20,
            bottom: 18,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (template.source == 'community') ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.people_alt_rounded,
                            size: 12, color: Colors.white),
                        SizedBox(width: 4),
                        Text(
                          'Community plan',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Text(
                  template.title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.5,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(Icons.place_rounded,
                        size: 14, color: Colors.white70),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        '${template.startLocationName}  →  ${template.endLocationName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: Colors.white70),
                      ),
                    ),
                  ],
                ),
                if (template.authorName != null &&
                    template.authorName!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  GestureDetector(
                    onTap: template.authorId == null
                        ? null
                        : () => context.push('/u/${template.authorId}'),
                    behavior: HitTestBehavior.opaque,
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 11,
                          backgroundColor: Colors.white24,
                          backgroundImage: template.authorAvatarUrl != null
                              ? CachedNetworkImageProvider(
                                  template.authorAvatarUrl!)
                              : null,
                          child: template.authorAvatarUrl == null
                              ? const Icon(Icons.person_rounded,
                                  size: 13, color: Colors.white)
                              : null,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'by ${template.authorName}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (template.authorId != null) ...[
                          const SizedBox(width: 2),
                          const Icon(Icons.chevron_right_rounded,
                              size: 16, color: Colors.white70),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool _isMine(PlanTemplate template) =>
      template.authorId != null &&
      template.authorId == ref.read(supabaseUserIdProvider);

  Future<void> _confirmRemove(BuildContext context, PlanTemplate template) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove from Trending?'),
        content: const Text(
          'Your plan will no longer appear in "Trending near you". Your own '
          'trip stays untouched.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    try {
      await ref.read(planTemplateRepositoryProvider).deleteMyTemplate(template.id);
      ref.invalidate(nearbyPlanTemplatesProvider);
      if (!context.mounted) return;
      context.showSuccessToast('Removed from Trending');
      popOrGo(context, '/home');
    } on ContentUnderReviewException catch (e) {
      if (!context.mounted) return;
      context.showErrorToast(e.message);
    } catch (_) {
      if (!context.mounted) return;
      context.showErrorToast("Couldn't remove your plan. Please try again.");
    }
  }

  Future<void> _confirmReport(BuildContext context, PlanTemplate template) async {
    const reasons = [
      'Inappropriate or offensive',
      'Inaccurate or misleading',
      'Unsafe or dangerous advice',
      'Spam or advertising',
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
              child: Text(
                'Report this plan',
                style: Theme.of(ctx)
                    .textTheme
                    .titleLarge
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            for (final r in reasons)
              ListTile(
                title: Text(r),
                onTap: () => Navigator.of(ctx).pop(r),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (reason == null || !context.mounted) return;

    try {
      await ref
          .read(planTemplateRepositoryProvider)
          .reportTemplate(template.id, reason: reason);
      if (!context.mounted) return;
      context.showSuccessToast('Thanks — our team will take a look');
    } catch (_) {
      if (!context.mounted) return;
      context.showErrorToast("Couldn't submit your report. Please try again.");
    }
  }

  Widget _buildCta(BuildContext context, PlanTemplate template) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
        child: SizedBox(
          height: 54,
          child: FilledButton.icon(
            onPressed: _adopting ? null : () => _adopt(template),
            style: FilledButton.styleFrom(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            icon: _adopting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.add_road_rounded),
            label: Text(
              _adopting ? 'Setting up your trip…' : 'Use this plan',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProTips extends StatelessWidget {
  const _ProTips({required this.tips});
  final List<String> tips;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.secondaryContainer.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.lightbulb_rounded,
                  size: 18, color: AppTheme.terracotta),
              const SizedBox(width: 8),
              Text('Pro tips',
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w800)),
            ],
          ),
          const SizedBox(height: 10),
          for (final tip in tips)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('•  ',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: colorScheme.onSurfaceVariant)),
                  Expanded(
                    child: Text(tip,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(height: 1.35)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Circular Save (bookmark) button for the detail header. Reflects and toggles
/// the user's saved state.
class _SaveButton extends ConsumerStatefulWidget {
  const _SaveButton({required this.templateId});

  final String templateId;

  @override
  ConsumerState<_SaveButton> createState() => _SaveButtonState();
}

class _SaveButtonState extends ConsumerState<_SaveButton> {
  bool _busy = false;

  Future<void> _toggle(bool saved) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(planTemplateRepositoryProvider)
          .toggleSave(widget.templateId, save: !saved);
      if (!mounted) return;
      ref.invalidate(mySavedTemplateIdsProvider);
    } catch (_) {
      if (mounted) {
        context.showErrorToast(saved
            ? "Couldn't remove this plan from your saves. Please try again."
            : "Couldn't save this plan. Please try again.");
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = ref
            .watch(mySavedTemplateIdsProvider)
            .valueOrNull
            ?.contains(widget.templateId) ??
        false;
    return Material(
      color: Colors.black.withValues(alpha: 0.35),
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: saved ? 'Saved' : 'Save for later',
        icon: Icon(
          saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
          color: saved ? AppTheme.limeGreen : Colors.white,
        ),
        onPressed: _busy ? null : () => _toggle(saved),
      ),
    );
  }
}

/// Average rating + the user's own tappable rating, shown under the stat row.
class _SocialBar extends ConsumerWidget {
  const _SocialBar({required this.template});

  final PlanTemplate template;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final myRating = ref.watch(myTemplateRatingProvider(template.id)).valueOrNull;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (template.ratingAvg != null && template.ratingCount > 0)
                RatingStars(
                  value: template.ratingAvg!,
                  count: template.ratingCount,
                  size: 15,
                )
              else
                Text('Not rated yet',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 2),
              Text(
                myRating != null ? 'Your rating' : 'Tap to rate',
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
          const Spacer(),
          InteractiveStars(
            rating: myRating ?? 0,
            size: 28,
            onRate: (value) async {
              try {
                await ref
                    .read(planTemplateRepositoryProvider)
                    .rateTemplate(template.id, value);
              } catch (_) {
                if (context.mounted) {
                  context.showErrorToast(
                      "Couldn't save your rating. Please try again.");
                }
                return;
              }
              if (!context.mounted) return;
              ref.invalidate(myTemplateRatingProvider(template.id));
              context.showSuccessToast('Thanks for rating!');
            },
          ),
        ],
      ),
    );
  }
}
