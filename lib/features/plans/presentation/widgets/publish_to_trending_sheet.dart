import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/core/services/geocoding_service.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';
import 'package:travelino/features/plans/data/plan_privacy.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';
import 'package:travelino/features/plans/presentation/providers/plan_teaser_providers.dart';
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

  /// The start point that will be published instead of the real one (which
  /// is often the author's home GPS). Resolved up front so the sheet can show
  /// it before anything goes public.
  late final Future<({String name, double lat, double lng})> _publicStart;

  /// The hub/destination point to publish. Explore's "Plan a day" trips
  /// start and end at the user's own (~1 km) position, so a destination that
  /// may be the user's position goes out on a ~5 km grid instead.
  late final ({double lat, double lng}) _publicEnd;

  @override
  void initState() {
    super.initState();
    final trip = widget.trip;
    final geocoding = ref.read(geocodingServiceProvider);
    final userPositions = _knownUserPositions();
    _publicEnd = PlanPrivacy.publicEnd(
      endName: trip.endLocationName,
      endLat: trip.endLat,
      endLng: trip.endLng,
      userPositions: userPositions,
    );
    _publicStart = PlanPrivacy.publicStart(
      startName: trip.startLocationName,
      startLat: trip.startLat,
      startLng: trip.startLng,
      endName: trip.endLocationName,
      endLat: trip.endLat,
      endLng: trip.endLng,
      userPositions: userPositions,
      // A stalled lookup must not keep Publish spinning: after the timeout
      // publicStart falls back to the destination.
      cityLookup: (lat, lng) => geocoding
          .cityForCoordinates(lat, lng)
          .timeout(const Duration(seconds: 8)),
    );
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

  /// Positions the app already knows the user is at (this session's GPS fix
  /// and current-city point). Never starts a GPS or (billed) geocoding
  /// lookup just for this.
  List<({double lat, double lng})> _knownUserPositions() {
    final gps = ref.exists(userLocationProvider)
        ? ref.read(userLocationProvider).valueOrNull
        : null;
    final city = ref.exists(currentCityProvider)
        ? ref.read(currentCityProvider).valueOrNull
        : null;
    return [?gps, if (city != null) (lat: city.lat, lng: city.lng)];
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
    // Published rows are world-readable: photo URLs go out key-less (the app
    // image cache injects the key at download time).
    final stopsPayload = _publishStops
        .map((s) => {
              'name': s.name,
              'lat': s.lat,
              'lng': s.lng,
              if (s.placeId != null) 'place_id': s.placeId,
              if (s.category != null) 'category': s.category,
              if (s.photoUrls.isNotEmpty)
                'photo_url': PlacePhotoUrls.stripKey(s.photoUrls.first),
            })
        .toList();

    String? cover;
    for (final s in _publishStops) {
      if (s.photoUrls.isNotEmpty) {
        cover = PlacePhotoUrls.stripKey(s.photoUrls.first);
        break;
      }
    }

    final distanceKm =
        (trip.aiItinerary?['total_distance_km'] as num?)?.toDouble();

    try {
      final start = await _publicStart;
      // Never publish the real start, the author's journal narrative, or
      // depart-event coordinates — only the public fields of the plan.
      // References to the author's own stops become their Google place ids
      // (adopters resolve meal stops through them).
      final itinerary = PlanPrivacy.itinerary(
        trip.aiItinerary,
        privateOrigin: (lat: trip.startLat, lng: trip.startLng),
        publicStartName: start.name,
        stopPlaceIds: {
          for (final s in widget.stops)
            if (s.placeId != null && s.placeId!.isNotEmpty) s.id: s.placeId!,
        },
      );
      final end = _publicEnd;
      await ref.read(planTemplateRepositoryProvider).publishCommunityTemplate(
            tripId: trip.id,
            title: title,
            summary: _summaryCtrl.text.trim().isEmpty
                ? null
                : _summaryCtrl.text.trim(),
            hubName: trip.endLocationName,
            hubLat: end.lat,
            hubLng: end.lng,
            startLocationName: start.name,
            startLat: start.lat,
            startLng: start.lng,
            endLocationName: trip.endLocationName,
            endLat: end.lat,
            endLng: end.lng,
            durationDays: trip.durationDays,
            distanceKm: distanceKm,
            currency: trip.currency,
            tags: trip.vibeTags,
            coverImageUrl: cover,
            aiItinerary: itinerary,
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
          FutureBuilder<({String name, double lat, double lng})>(
            future: _publicStart,
            builder: (context, snap) {
              final start = snap.data;
              if (start == null) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.lock_outline_rounded,
                        size: 14, color: theme.colorScheme.onSurfaceVariant),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Shown as starting from ${start.name}. Your exact '
                        'starting point and personal story stay private.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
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
