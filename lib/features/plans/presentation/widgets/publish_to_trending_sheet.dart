import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/ui/widgets/app_toast.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';
import 'package:travelino/features/plans/presentation/providers/plan_template_providers.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';

/// Opens the "Share to Trending near you" sheet for one of the user's own
/// trips. Lets them confirm a title/summary, then publishes the plan as a
/// community template (visible to other travellers in the carousel).
Future<void> showPublishToTrendingSheet(
  BuildContext context, {
  required Trip trip,
  required List<Stop> stops,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _PublishSheet(trip: trip, stops: stops),
  );
}

class _PublishSheet extends ConsumerStatefulWidget {
  const _PublishSheet({required this.trip, required this.stops});

  final Trip trip;
  final List<Stop> stops;

  @override
  ConsumerState<_PublishSheet> createState() => _PublishSheetState();
}

class _PublishSheetState extends ConsumerState<_PublishSheet> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _summaryCtrl;
  bool _publishing = false;

  @override
  void initState() {
    super.initState();
    final trip = widget.trip;
    final itinerary = trip.aiItinerary;
    _titleCtrl = TextEditingController(
      text: trip.title ??
          (itinerary?['route_label'] as String?) ??
          trip.endLocationName,
    );
    _summaryCtrl = TextEditingController(
      text: (itinerary?['route_summary'] as String?) ?? '',
    );
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _summaryCtrl.dispose();
    super.dispose();
  }

  /// Stops to publish — selected ones if any, otherwise all.
  List<Stop> get _publishStops {
    final selected = widget.stops.where((s) => s.isSelected).toList();
    return selected.isNotEmpty ? selected : widget.stops;
  }

  Future<void> _publish() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      context.showErrorToast('Give your plan a title first');
      return;
    }
    setState(() => _publishing = true);

    final trip = widget.trip;
    final stopsPayload = _publishStops
        .map((s) => {
              'name': s.name,
              'lat': s.lat,
              'lng': s.lng,
              if (s.placeId != null) 'place_id': s.placeId,
              if (s.category != null) 'category': s.category,
              if (s.photoUrls.isNotEmpty) 'photo_url': s.photoUrls.first,
            })
        .toList();

    String? cover;
    for (final s in _publishStops) {
      if (s.photoUrls.isNotEmpty) {
        cover = s.photoUrls.first;
        break;
      }
    }

    final distanceKm =
        (trip.aiItinerary?['total_distance_km'] as num?)?.toDouble();

    try {
      await ref.read(planTemplateRepositoryProvider).publishCommunityTemplate(
            tripId: trip.id,
            title: title,
            summary: _summaryCtrl.text.trim().isEmpty
                ? null
                : _summaryCtrl.text.trim(),
            hubName: trip.endLocationName,
            hubLat: trip.endLat,
            hubLng: trip.endLng,
            startLocationName: trip.startLocationName,
            startLat: trip.startLat,
            startLng: trip.startLng,
            endLocationName: trip.endLocationName,
            endLat: trip.endLat,
            endLng: trip.endLng,
            durationDays: trip.durationDays,
            distanceKm: distanceKm,
            currency: trip.currency,
            tags: trip.vibeTags,
            coverImageUrl: cover,
            aiItinerary: trip.aiItinerary,
            stops: stopsPayload,
          );

      // Refresh the home carousel so the author sees their plan appear.
      ref.invalidate(nearbyPlanTemplatesProvider);

      if (!mounted) return;
      Navigator.of(context).pop();
      context.showSuccessToast('Published to Trending near you ✨');
    } catch (_) {
      if (!mounted) return;
      setState(() => _publishing = false);
      context.showErrorToast("Couldn't publish your plan. Please try again.");
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.campaign_rounded, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              Text(
                'Share to Trending',
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Publish this plan so other travellers near ${widget.trip.endLocationName} '
            'can discover and adopt it. You can take it down anytime.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _titleCtrl,
            textCapitalization: TextCapitalization.sentences,
            maxLength: 60,
            decoration: const InputDecoration(
              labelText: 'Title',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _summaryCtrl,
            textCapitalization: TextCapitalization.sentences,
            maxLines: 3,
            minLines: 2,
            maxLength: 180,
            decoration: const InputDecoration(
              labelText: 'Summary',
              hintText: 'What makes this plan worth doing?',
              border: OutlineInputBorder(),
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${_publishStops.length} stops · '
            '${widget.trip.durationDays ?? 1} '
            '${(widget.trip.durationDays ?? 1) == 1 ? 'day' : 'days'}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _publishing ? null : _publish,
              icon: _publishing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.public_rounded),
              label: Text(_publishing ? 'Publishing…' : 'Publish plan'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
