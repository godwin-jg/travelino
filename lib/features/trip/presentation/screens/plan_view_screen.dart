import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/core/providers/profile_currency_provider.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/ui/ui.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/ai/presentation/providers/ai_providers.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_day_header.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_route_map.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_stat_row.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_timeline_card.dart';
import 'package:travelino/features/ai/presentation/widgets/stop_photo_gallery.dart';
import 'package:travelino/features/billing/data/affiliate_partners.dart';
import 'package:travelino/features/billing/presentation/widgets/affiliate_links.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/journal/presentation/providers/journal_providers.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';
import 'package:travelino/features/plans/presentation/widgets/publish_to_trending_sheet.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/vehicle.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/stop.dart';

// Lenient readers for the saved itinerary, which is model output (or a
// community template) and may carry 2.0 or "2" where an int is expected. A
// hard cast there would throw in build and break this trip's plan screen.

num? _jsonNum(Object? v) =>
    v is num ? v : (v == null ? null : num.tryParse(v.toString().trim()));

int? _jsonInt(Object? v) => _jsonNum(v)?.toInt();

List<String> _jsonStrings(Object? v) =>
    v is List ? [for (final e in v) if (e != null) e.toString()] : const [];

List<dynamic> _jsonList(Object? v) => v is List ? v : const [];

bool _jsonBool(Object? v) =>
    v == true || (v is String && v.trim().toLowerCase() == 'true');

/// Photo references a photos-only Place Details lookup returned this
/// session, per place id. A lookup that finds nothing new leaves nothing to
/// save on the stop, so without this every open of that stop's gallery
/// would repeat the billed request.
final _sessionPlacePhotoRefs = <String, List<String>>{};

/// Saved stops (ids) whose photos-only lookup already ran on this device and
/// whose result is on the stop — saved, or nothing new to save — so later
/// sessions don't repeat the billed request either. Per stop rather than
/// per place: another trip's stop for the same place has its own photos.
const _photoLookupDoneKey = 'stop_photo_lookup_done';
const _photoLookupDoneCap = 500;

Future<bool> _photoLookupDone(String stopId) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_photoLookupDoneKey)?.contains(stopId) ?? false;
  } catch (_) {
    return false;
  }
}

Future<void> _markPhotoLookupDone(String stopId) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final done = [...?prefs.getStringList(_photoLookupDoneKey)]
      ..remove(stopId)
      ..add(stopId);
    await prefs.setStringList(
      _photoLookupDoneKey,
      done.length > _photoLookupDoneCap
          ? done.sublist(done.length - _photoLookupDoneCap)
          : done,
    );
  } catch (e) {
    debugPrint('Could not record photo lookup for stop $stopId: $e');
  }
}

class PlanViewScreen extends ConsumerStatefulWidget {
  const PlanViewScreen({super.key, required this.tripId});

  final String tripId;

  @override
  ConsumerState<PlanViewScreen> createState() => _PlanViewScreenState();
}

class _PlanViewScreenState extends ConsumerState<PlanViewScreen> {
  bool _isApplying = false;

  /// Unicode-aware (letters, combining marks and digits of every script), so
  /// non-Latin names don't all normalize to ''.
  static final _nonWordChars =
      RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true);

  String _normalize(String value) => value
      .toLowerCase()
      .replaceAll(_nonWordChars, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Returns stored photos + placeId for a place-type timeline event.
  ///
  /// Matches the event's echoed `place_id` first (a Google id, or
  /// `existing_<stopId>` for the trip's own stops), so a meal event such as
  /// "Lunch at Bademiya" finds the restaurant stop named "Bademiya"; then
  /// falls back to the event title.
  ({List<String> photos, String? placeId, String? stopId}) _stopDataForEvent(
      Map<String, dynamic> event, List<Stop> stops) {
    final eventPlaceId = event['place_id']?.toString().trim();
    if (eventPlaceId != null &&
        eventPlaceId.isNotEmpty &&
        eventPlaceId != 'null') {
      for (final stop in stops) {
        if (stop.placeId == eventPlaceId ||
            'existing_${stop.id}' == eventPlaceId) {
          return (
            photos: stop.photoUrls,
            placeId: stop.placeId,
            stopId: stop.id,
          );
        }
      }
    }
    final title = (event['title']?.toString() ?? '').trim();
    if (title.isEmpty) return (photos: const [], placeId: null, stopId: null);
    final key = _normalize(title);
    for (final stop in stops) {
      if (_normalize(stop.name) == key) {
        // stopId is the saved stop's UUID — the only valid value for the
        // journal_entries.stop_id FK. placeId (a Google place_id) is kept for
        // the photo gallery, never for journal writes.
        return (
          photos: stop.photoUrls,
          placeId: stop.placeId,
          stopId: stop.id,
        );
      }
    }
    return (photos: const [], placeId: null, stopId: null);
  }

  /// Most photos the gallery shows for one stop.
  static const _galleryPhotoLimit = 5;

  /// Opens the photo gallery for a stop. Photos already stored on the stop
  /// are free to show. Only a stop with at most one stored photo triggers a
  /// photos-only Place Details lookup. What it finds is saved on the stop, so
  /// the lookup (and its cost) happens once per stop rather than on every
  /// open; a lookup that finds nothing new is remembered too (on the device).
  Future<void> _openPhotoGallery(
    String title,
    List<String> storedPhotos,
    String? placeId,
    String? stopId,
  ) async {
    var urls = storedPhotos;
    if (placeId != null && storedPhotos.length <= 1) {
      urls = await _lookUpStopPhotos(placeId, stopId, storedPhotos);
    }
    if (mounted && urls.isNotEmpty) {
      await showStopPhotoGallery(context, title: title, imageUrls: urls);
    }
  }

  Future<List<String>> _lookUpStopPhotos(
    String placeId,
    String? stopId,
    List<String> storedPhotos,
  ) async {
    final placesService = ref.read(placesServiceProvider);
    final stopRepo = ref.read(stopRepositoryProvider);
    // Outlives this State, so the saved photos still reach the stop list if
    // the user leaves while they're being saved.
    final container = ProviderScope.containerOf(context, listen: false);

    var refs = _sessionPlacePhotoRefs[placeId];
    final fetched = refs == null;
    if (refs == null) {
      // Looked up in an earlier session: its result is already on the stop.
      if (stopId != null && await _photoLookupDone(stopId)) {
        return storedPhotos;
      }
      try {
        final details = await placesService.getPlaceDetails(
          placeId: placeId,
          fields: PlaceFields.photos,
        );
        refs = (details['photos'] as List<dynamic>? ?? const [])
            .whereType<Map<dynamic, dynamic>>()
            .map((p) => p['photo_reference'])
            .whereType<String>()
            .take(_galleryPhotoLimit)
            .toList();
        _sessionPlacePhotoRefs[placeId] = refs;
      } catch (e) {
        debugPrint('Stop photo lookup failed for $placeId: $e');
        return storedPhotos;
      }
    }

    // The same photo keeps its photo_reference whatever width it was
    // stored at, so compare references rather than whole URLs.
    final seen = storedPhotos.map(_photoReferenceOf).whereType<String>().toSet();
    final merged = [...storedPhotos];
    for (final photoRef in refs) {
      if (merged.length >= _galleryPhotoLimit) break;
      if (seen.add(photoRef)) {
        merged.add(placesService.getPlacePhotoUrl(
          photoReference: photoRef,
          maxWidth: PlacePhotoUrls.large,
        ));
      }
    }

    // Saved once, right after the lookup. A save that failed (e.g. a
    // view-only collaborator, whom RLS doesn't let update stops) isn't
    // retried on every open; the session cache above covers this session.
    // Once the stop holds the result (saved, or nothing new found), later
    // sessions skip the lookup too.
    if (fetched && stopId != null) {
      if (merged.length > storedPhotos.length) {
        try {
          await stopRepo.setPhotoUrls(
            stopId,
            merged.map(PlacePhotoUrls.stripKey).toList(),
          );
          await _markPhotoLookupDone(stopId);
          container.invalidate(tripStopsProvider(widget.tripId));
        } catch (e) {
          debugPrint('Could not save photos for stop $stopId: $e');
        }
      } else {
        await _markPhotoLookupDone(stopId);
      }
    }
    return merged;
  }

  /// canonicalize also maps the legacy `photoreference` spelling.
  static String? _photoReferenceOf(String url) =>
      PlacePhotoUrls.isPlacePhoto(url)
          ? Uri.tryParse(PlacePhotoUrls.canonicalize(url))
              ?.queryParameters['photo_reference']
          : null;

  Future<void> _addNoteForStop(String title, String? stopId) async {
    final controller = TextEditingController();
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Add Note for $title',
              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
            const SizedBox(height: 16),
            TextField(
              onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
              controller: controller,
              autofocus: true,
              maxLines: 4,
              decoration: InputDecoration(
                hintText: 'What\'s happening here?',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                if (controller.text.trim().isNotEmpty) {
                  Navigator.pop(ctx, controller.text.trim());
                }
              },
              child: const Text('Save Note'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();

    if (result != null && result.isNotEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Note added to journal'),
          behavior: SnackBarBehavior.floating,
          action: SnackBarAction(
            label: 'View',
            onPressed: () =>
                context.push('/trip/${widget.tripId}/journal'),
          ),
        ),
      );
      ref.read(journalNotifierProvider.notifier).addNote(
            tripId: widget.tripId,
            content: result,
            stopIdFuture: Future.value(stopId),
          ).catchError((e) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Could not save note: $e'),
                  behavior: SnackBarBehavior.floating,
                  backgroundColor: Theme.of(context).colorScheme.error,
                ),
              );
            }
          });
    }
  }

  Future<void> _takePhotoForStop(String? stopId) async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt),
              title: const Text('Take Photo'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('Choose from Gallery'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );

    if (source == null) return;

    final picker = ImagePicker();
    final image = await picker.pickImage(
      source: source,
      maxWidth: 1920,
      maxHeight: 1920,
      imageQuality: 85,
      // Skips the photo-library metadata request on iOS. It does NOT strip
      // EXIF (image_picker_android ignores it and copies GPS tags into the
      // resized file): JournalRepository.uploadPhoto removes the metadata
      // before the photo goes to the public bucket.
      requestFullMetadata: false,
    );

    if (image == null || !mounted) return;
    // Read before the await (this State's ref throws once it's disposed),
    // so the upload still happens if the user leaves while it's read.
    final journal = ref.read(journalNotifierProvider.notifier);

    try {
      final bytes = await image.readAsBytes();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final fileName = 'photo_$timestamp.jpg';

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Photo added to journal'),
            behavior: SnackBarBehavior.floating,
            action: SnackBarAction(
              label: 'View',
              onPressed: () =>
                  context.push('/trip/${widget.tripId}/journal'),
            ),
          ),
        );
      }

      journal.addPhotoEntry(
            tripId: widget.tripId,
            bytes: bytes,
            fileName: fileName,
            stopId: stopId,
          ).catchError((e) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Failed to upload photo: $e'),
                  behavior: SnackBarBehavior.floating,
                  backgroundColor: Theme.of(context).colorScheme.error,
                ),
              );
            }
          });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to read photo: $e'),
            behavior: SnackBarBehavior.floating,
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }

  /// Per-stop action hub opened from the card's corner control.
  void _showStopActions(
    Trip trip,
    Map<String, dynamic> event,
    List<String> photos,
    String? placeId,
    String? stopId,
    bool removable,
  ) {
    final title = (event['title']?.toString() ?? 'Stop').trim();
    final canViewPhotos = photos.isNotEmpty || placeId != null;
    // Journal entries key off the saved stop's UUID. A timeline event with no
    // matching saved stop (stopId == null) logs a trip-level note instead.
    final myEntryCount = stopId == null
        ? 0
        : (ref.read(journalEntriesProvider(widget.tripId)).valueOrNull ??
                const [])
            .where((e) => e.stopId == stopId)
            .length;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_note_rounded),
              title: const Text('Log Note'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _addNoteForStop(title, stopId);
              },
            ),
            ListTile(
              leading: const Icon(Icons.add_a_photo_outlined),
              title: const Text('Add Photo'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _takePhotoForStop(stopId);
              },
            ),
            if (canViewPhotos)
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('View place photos'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _openPhotoGallery(title, photos, placeId, stopId);
                },
              ),
            if (myEntryCount > 0)
              ListTile(
                leading: const Icon(Icons.auto_stories_outlined),
                title: Text('View my notes & photos ($myEntryCount)'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  context.push(
                    '/trip/${widget.tripId}/journal?stop=${Uri.encodeComponent(stopId!)}',
                  );
                },
              ),
            if (removable)
              ListTile(
                leading: Icon(Icons.delete_outline_rounded,
                    color: Theme.of(sheetContext).colorScheme.error),
                title: Text('Remove from plan',
                    style: TextStyle(
                        color: Theme.of(sheetContext).colorScheme.error)),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _removeEvent(trip, event);
                },
              ),
          ],
        ),
      ),
    );
  }

  /// "Find stays" under hotel events and "Book tickets & tours" under
  /// attractions, from the enabled affiliate partners (renders nothing when
  /// none applies). Dates are only filled in for a trip that has started.
  Widget? _affiliateLinksFor(
    Trip trip,
    Map<String, dynamic> event, {
    required bool isLast,
  }) {
    final kind = switch (event['type']) {
      'hotel' => AffiliateKind.stay,
      'attraction' => AffiliateKind.activity,
      _ => null,
    };
    if (kind == null) return null;
    final title = (event['title']?.toString() ?? '').trim();
    final query = kind == AffiliateKind.stay ? stayQueryFromTitle(title) : title;
    var lat = _jsonNum(event['lat'])?.toDouble();
    var lng = _jsonNum(event['lng'])?.toDouble();
    if (lat == null || lng == null || (lat == 0 && lng == 0)) {
      lat = null;
      lng = null;
    }
    DateTime? checkIn;
    final started = trip.startedAt;
    if (kind == AffiliateKind.stay && started != null) {
      final day = (_jsonInt(event['day']) ?? 1).clamp(1, 366);
      final date = DateTime(started.year, started.month, started.day + day - 1);
      final now = DateTime.now();
      if (!date.isBefore(DateTime(now.year, now.month, now.day))) checkIn = date;
    }
    return AffiliateLinksRow(
      kind: kind,
      target: AffiliateLinkTarget(
        query: query.isEmpty ? trip.endLocationName : query,
        lat: lat,
        lng: lng,
        checkIn: checkIn,
      ),
      destination: (lat: trip.endLat, lng: trip.endLng),
      showRail: !isLast,
    );
  }

  /// Timeline event types that are places the trip visits (and can remove).
  static const _placeTypes = {
    'attraction',
    'viewpoint',
    'hidden_gem',
    'photo_op',
    'hotel',
  };

  /// Removes a place from the plan, with an undo affordance: drops its event
  /// and the "Drive to" leg leading to it from the saved timeline, and
  /// deselects its saved stop, which is what the map, drive mode, ETAs and
  /// fee totals read.
  Future<void> _removeEvent(Trip trip, Map<String, dynamic> target) async {
    final itinerary = trip.aiItinerary;
    if (itinerary == null) return;
    final timeline = _jsonList(itinerary['timeline']);
    final idx = timeline.indexWhere((e) => identical(e, target));
    if (idx < 0) return;

    final previous = idx > 0 ? timeline[idx - 1] : null;
    final removeFrom =
        previous is Map && previous['type'] == 'drive' ? idx - 1 : idx;
    final updatedTimeline = [...timeline]..removeRange(removeFrom, idx + 1);
    final updatedItinerary = {...itinerary, 'timeline': updatedTimeline};

    // Deselect the matching stop unless another place event left in the
    // plan (e.g. the same hotel on another night) still visits it.
    final stops = ref.read(tripStopsProvider(widget.tripId)).valueOrNull ??
        const <Stop>[];
    final stopId = _stopDataForEvent(target, stops).stopId;
    final stillPlanned = stopId != null &&
        updatedTimeline.whereType<Map<String, dynamic>>().any((e) =>
            // A meal that echoes the stop's place_id also visits it (plan
            // apply turns such meals into restaurant stops).
            (_placeTypes.contains(e['type']) ||
                (e['place_id']?.toString().trim() ?? '').isNotEmpty) &&
            _stopDataForEvent(e, stops).stopId == stopId);
    final deselectId = stopId != null &&
            !stillPlanned &&
            stops.any((s) => s.id == stopId && s.isSelected)
        ? stopId
        : null;

    // The Undo action can run after this screen is gone, so it uses
    // objects captured now instead of this State's ref.
    final container = ProviderScope.containerOf(context, listen: false);
    final tripRepo = ref.read(tripDetailRepositoryProvider);
    final stopRepo = ref.read(stopRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    final errorColor = Theme.of(context).colorScheme.error;
    void refreshPlan() {
      container.invalidate(tripDetailProvider(widget.tripId));
      container.invalidate(tripStopsProvider(widget.tripId));
    }

    try {
      if (deselectId != null) {
        await stopRepo.toggleStopSelection(deselectId, false);
      }
      try {
        await tripRepo.updateItinerary(trip.id, updatedItinerary);
      } catch (_) {
        // Keep the stop and the plan in agreement.
        if (deselectId != null) {
          await stopRepo
              .toggleStopSelection(deselectId, true)
              .catchError((_) {});
        }
        rethrow;
      }
    } catch (e) {
      debugPrint('Failed to remove plan event: $e');
      refreshPlan();
      if (mounted) {
        context.showErrorToast('Could not update the plan. Please try again.');
      }
      return;
    }
    refreshPlan();

    final title = target['title']?.toString() ?? 'Stop';
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text('Removed "$title" from your plan'),
          persist: false,
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () async {
              try {
                await tripRepo.updateItinerary(trip.id, itinerary);
                if (deselectId != null) {
                  await stopRepo.toggleStopSelection(deselectId, true);
                }
              } catch (e) {
                debugPrint('Failed to restore plan event: $e');
                messenger.showSnackBar(SnackBar(
                  content: Text('Could not restore "$title". Please try again.'),
                  backgroundColor: errorColor,
                ));
              } finally {
                refreshPlan();
              }
            },
          ),
        ),
      );
  }

  Future<void> _applyPlan(Trip trip) async {
    final itinerary = trip.aiItinerary;
    if (itinerary == null) return;

    // The save can take seconds and the user may leave meanwhile. The
    // container outlives this State, so the stops it writes still reach the
    // trip detail, map, drive mode and home (this State's ref would throw).
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _isApplying = true);

    try {
      final result = await ref.read(planApplicationServiceProvider).applyItinerary(
            trip: trip,
            itinerary: itinerary,
          );
      container.invalidate(tripStopsProvider(widget.tripId));
      container.invalidate(tripPlanningProvider(widget.tripId));
      container.invalidate(recentTripsProvider);

      if (!mounted) return;
      if (result.alreadySaved) {
        context.showInfoToast('Route already saved — opening map.');
      }
      context.push('/trip/${widget.tripId}/map');
    } catch (e) {
      debugPrint('Failed to apply saved plan for trip ${widget.tripId}: $e');
      if (mounted) {
        context.showErrorToast('Could not save this route. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _isApplying = false);
    }
  }

  /// Reports this AI-generated itinerary for moderation, with a snapshot of
  /// what the user saw (the saved plan can change afterwards).
  Future<void> _reportItinerary(Trip trip) async {
    final itinerary = trip.aiItinerary;
    if (itinerary == null) return;
    const reasons = [
      'Inappropriate or offensive',
      'Inaccurate or misleading',
      'Unsafe or dangerous advice',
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
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
              child: Text(
                'Report this plan',
                style: Theme.of(ctx)
                    .textTheme
                    .titleLarge
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'This itinerary was generated by AI. Our team will review '
                'it.',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ),
            for (final r in reasons)
              ListTile(title: Text(r), onTap: () => Navigator.pop(ctx, r)),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (reason == null || !mounted) return;
    try {
      await ref.read(planTemplateRepositoryProvider).reportAiContent(
            kind: 'itinerary',
            subject: trip.id,
            content: _reportSnapshot(itinerary),
            reason: reason,
          );
      if (mounted) {
        context.showSuccessToast('Thanks — our team will take a look');
      }
    } catch (e) {
      debugPrint('Itinerary report failed for trip ${trip.id}: $e');
      if (mounted) {
        context.showErrorToast("Couldn't send your report. Please try again.");
      }
    }
  }

  /// Compact-JSON budget for a report. report_ai_content rejects content
  /// whose `jsonb::text` exceeds 65,536 bytes, and Postgres prints jsonb with
  /// a space after every `:` and `,` (one extra byte each), so the stored
  /// text is larger than the compact JSON measured here. 45,000 compact bytes
  /// leaves ~45% headroom for that.
  static const _reportMaxBytes = 45000;

  /// What the report stores: the plan's label, summary and events, trimmed
  /// to stay under report_ai_content's 64 KB limit.
  static Map<String, dynamic> _reportSnapshot(Map<String, dynamic> itinerary) {
    final timeline = _jsonList(itinerary['timeline']);
    final eventsKey = timeline.isNotEmpty ? 'timeline' : 'stops';
    var events = timeline.isNotEmpty ? timeline : _jsonList(itinerary['stops']);
    String? capped(Object? value, int maxChars) {
      final s = value?.toString();
      if (s == null || s.length <= maxChars) return s;
      // Don't split a surrogate pair.
      final end = (s.codeUnitAt(maxChars - 1) & 0xFC00) == 0xD800
          ? maxChars - 1
          : maxChars;
      return s.substring(0, end);
    }

    // Capped so an oversized model string can't push the report over the
    // limit on its own (the loop below only trims events).
    final label = capped(itinerary['route_label'], 300);
    final summary = capped(itinerary['route_summary'], 4000);
    Map<String, dynamic> snapshot() => {
          'route_label': label,
          'route_summary': summary,
          eventsKey: events,
        };
    while (events.isNotEmpty &&
        utf8.encode(jsonEncode(snapshot())).length > _reportMaxBytes) {
      events = events.sublist(0, events.length * 3 ~/ 4);
    }
    return snapshot();
  }

  @override
  Widget build(BuildContext context) {
    final tripAsync = ref.watch(tripDetailProvider(widget.tripId));
    final stopsAsync = ref.watch(tripStopsProvider(widget.tripId));
    final replanState = ref.watch(replanProvider(widget.tripId));
    final userPos = ref.watch(userLocationProvider);
    final profileCurrency = ref.watch(profileCurrencyProvider);
    final allStops = stopsAsync.valueOrNull ?? const [];
    final hasSelectedStops = allStops.any((stop) => stop.isSelected);

    ref.listen(replanProvider(widget.tripId), (_, next) {
      if (!context.mounted) return;
      if (next.completed) {
        context.showSuccessToast('Plan updated from your current position');
        ref.read(replanProvider(widget.tripId).notifier).reset();
      } else if (next.hasError) {
        context.showErrorToast('Replan failed: ${next.error}');
        ref.read(replanProvider(widget.tripId).notifier).reset();
      }
    });

    return BackToFallback(
      fallback: '/home',
      child: Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => popOrGo(context, '/home'),
        ),
        title: const Text('Your Route Plan'),
        actions: [
          IconButton(
            onPressed: () => context.push('/trip/${widget.tripId}/journal'),
            icon: const Icon(Icons.menu_book_outlined),
            tooltip: 'Journal',
          ),
          IconButton(
            onPressed: () => context.push('/trip/${widget.tripId}/edit'),
            icon: const Icon(Icons.tune_rounded),
            tooltip: 'Edit stops',
          ),
          if (hasSelectedStops)
            IconButton(
              onPressed: () => context.push('/trip/${widget.tripId}/map'),
              icon: const Icon(Icons.map_outlined),
              tooltip: 'Open map',
            ),
          if (tripAsync.valueOrNull?.aiItinerary != null) ...[
            IconButton(
              onPressed: () => context.push('/trip/${widget.tripId}/build'),
              icon: const Icon(Icons.edit_note_rounded),
              tooltip: 'Edit plan',
            ),
            IconButton(
              onPressed: () => showPublishToTrendingSheet(
                context,
                trip: tripAsync.value!,
                stops: allStops,
              ),
              icon: const Icon(Icons.campaign_outlined),
              tooltip: 'Share to Trending',
            ),
            // Play's AI-generated content policy: AI output must be
            // reportable from where it is shown.
            PopupMenuButton<String>(
              tooltip: 'More',
              onSelected: (_) => _reportItinerary(tripAsync.value!),
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'report',
                  child: ListTile(
                    leading: Icon(Icons.flag_outlined),
                    title: Text('Report AI content'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
      body: tripAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, stack) => const Center(child: Text('Could not load plan. Please try again.')),
        data: (trip) {
          if (trip == null) {
            return const Center(child: Text('Trip not found'));
          }

          final itinerary = trip.aiItinerary;
          if (itinerary == null) {
            return _EmptyState(tripId: widget.tripId);
          }

          final timeline = _jsonList(itinerary['timeline']);
          final summary = itinerary['route_summary']?.toString();
          final totalDist = _jsonNum(itinerary['total_distance_km']);
          final totalTripHrs = _jsonNum(itinerary['total_trip_hours']);
          final totalCost = _jsonNum(itinerary['total_cost_estimate']);
          final isPlanSaved = ref.watch(planApplicationServiceProvider).isItineraryApplied(
                itinerary: itinerary,
                stops: allStops,
              );

          // Fallback for old-format plans
          final legacyStops = _jsonList(itinerary['stops'])
              .whereType<Map<String, dynamic>>()
              .toList();
          if (timeline.isEmpty && legacyStops.isEmpty) {
            return _EmptyState(tripId: widget.tripId);
          }

          final tripCurrency = trip.currency ?? profileCurrency;

          final points = <PlanMapPoint>[];
          for (final raw in timeline) {
            if (raw is! Map) continue;
            if (!_placeTypes.contains(raw['type'])) continue;
            final lat = _jsonNum(raw['lat'])?.toDouble();
            final lng = _jsonNum(raw['lng'])?.toDouble();
            if (lat == null || lng == null || (lat == 0 && lng == 0)) continue;
            points.add(PlanMapPoint(
              lat: lat,
              lng: lng,
              isHiddenGem: _jsonBool(raw['is_hidden_gem']),
            ));
          }

          final prosCons = itinerary['pros_cons'];
          final pros =
              _jsonStrings(prosCons is Map ? prosCons['pros'] : null);
          final cons =
              _jsonStrings(prosCons is Map ? prosCons['cons'] : null);
          final warnings = _jsonStrings(itinerary['warnings']);
          final proTips = _jsonStrings(itinerary['pro_tips']);

          final overview = _PlanOverviewHeader(
            totalDist: totalDist,
            totalTripHrs: totalTripHrs,
            totalCost: totalCost,
            summary: summary,
            points: points,
            onOpenMap: () => context.push('/trip/${widget.tripId}/map'),
            currencyCode: tripCurrency,
            profileCurrencyCode: profileCurrency,
            pros: pros,
            cons: cons,
          );
          // Safety warnings + pro-tips now live at the bottom, after the
          // itinerary and just above the action buttons.
          final cautions =
              _PlanCautionsSection(warnings: warnings, proTips: proTips);
          final actions = _BottomActions(
            isApplying: _isApplying,
            isPlanSaved: isPlanSaved,
            canReplan: isPlanSaved && userPos != null,
            isReplanning: replanState.isLoading,
            isSticky: false,
            onOpenMap: () => context.push('/trip/${widget.tripId}/map'),
            onApply: () => _applyPlan(trip),
            onRegenerate: () {
              final stopsAsync = ref.read(tripStopsProvider(widget.tripId));
              final stops = stopsAsync.valueOrNull ?? [];
              final vehiclesAsync = ref.read(vehiclesProvider);
              Vehicle? vehicle;
              if (trip.vehicleId != null) {
                vehicle = vehiclesAsync.whenOrNull(
                  data: (vehicles) {
                    try {
                      return vehicles.firstWhere((v) => v.id == trip.vehicleId);
                    } catch (_) {
                      return null;
                    }
                  },
                );
              }
              context.push(
                '/trip/${widget.tripId}/discover',
                extra: {
                  'trip': trip,
                  'stops': stops,
                  'vehicle': vehicle,
                },
              );
            },
            onReplanFromHere: () {
              final selected = allStops.where((s) => s.isSelected).toList();
              if (userPos == null || selected.isEmpty) return;
              // The trip's own vehicle (mileage, tank size), not whichever
              // vehicle happens to be first in the garage.
              final vehicle = trip.vehicleId == null
                  ? null
                  : ref
                      .read(vehiclesProvider)
                      .valueOrNull
                      ?.where((v) => v.id == trip.vehicleId)
                      .firstOrNull;
              ref.read(replanProvider(widget.tripId).notifier).replan(
                    trip: trip,
                    remainingStops: selected,
                    currentPos: userPos,
                    vehicle: vehicle,
                  );
            },
          );

          if (timeline.isNotEmpty) {
            return _DayGroupedTimeline(
              timeline: timeline.whereType<Map<String, dynamic>>().toList(),
              recommendedDays: _jsonInt(itinerary['recommended_days']) ?? 1,
              topContent: overview,
              bottomContent: cautions,
              footer: actions,
              currencyCode: tripCurrency,
              profileCurrencyCode: profileCurrency,
              belowCard: (event, isLast) =>
                  _affiliateLinksFor(trip, event, isLast: isLast),
              onMoreFor: (event) {
                final data = _stopDataForEvent(event, allStops);
                final removable = _placeTypes.contains(event['type']);
                final hasPhotos =
                    data.photos.isNotEmpty || data.placeId != null;
                if (!hasPhotos && !removable) return null;
                return () => _showStopActions(trip, event, data.photos,
                    data.placeId, data.stopId, removable);
              },
              moreIconFor: (event) {
                final data = _stopDataForEvent(event, allStops);
                return (data.photos.isNotEmpty || data.placeId != null)
                    ? Icons.photo_library_outlined
                    : Icons.more_horiz_rounded;
              },
            );
          }

          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            itemCount: legacyStops.length + 2,
            itemBuilder: (context, index) {
              if (index == 0) return overview;
              if (index == legacyStops.length + 1) {
                return Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [cautions, const SizedBox(height: 12), actions],
                  ),
                );
              }
              final stop = legacyStops[index - 1];
              return _LegacyTimelineItem(
                stop: stop,
                index: index - 1,
                isLast: index == legacyStops.length,
                currencyCode: tripCurrency,
                profileCurrencyCode: profileCurrency,
              );
            },
          );
        },
      ),
      ),
    );
  }
}

class _PlanOverviewHeader extends StatelessWidget {
  const _PlanOverviewHeader({
    required this.totalDist,
    required this.totalTripHrs,
    required this.totalCost,
    required this.summary,
    required this.points,
    required this.onOpenMap,
    this.currencyCode = 'USD',
    this.profileCurrencyCode = 'USD',
    required this.pros,
    required this.cons,
  });

  final num? totalDist;
  final num? totalTripHrs;
  final num? totalCost;
  final String? summary;
  final List<PlanMapPoint> points;
  final VoidCallback onOpenMap;
  final String currencyCode;
  final String profileCurrencyCode;
  final List<String> pros;
  final List<String> cons;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final stats = <PlanStat>[
      if (totalDist != null)
        PlanStat(
          icon: Icons.straighten_rounded,
          value: '${totalDist!.toStringAsFixed(0)} km',
          label: 'Distance',
        ),
      if (totalTripHrs != null)
        PlanStat(
          icon: Icons.schedule_rounded,
          value: '${totalTripHrs!.toStringAsFixed(1)}h',
          label: 'Duration',
        ),
      if (totalCost != null)
        PlanStat(
          icon: Icons.account_balance_wallet_rounded,
          value: formatPrice(totalCost!,
              currencyCode: currencyCode,
              profileCurrencyCode: profileCurrencyCode),
          label: 'Est. cost',
        ),
    ];

    return Column(
      children: [
        if (points.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: PlanRouteMap(points: points, onTap: onOpenMap),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: PlanStatRow(stats: stats),
        ),
        if (summary != null && summary!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colorScheme.primaryContainer.withAlpha(40),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: colorScheme.primary.withAlpha(40)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.auto_awesome, size: 16, color: colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      summary!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (pros.isNotEmpty || cons.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: _ProsConsCard(pros: pros, cons: cons),
          ),
      ],
    );
  }
}

/// Safety warnings + pro-tips, rendered *below* the day-by-day timeline (just
/// above the action buttons) rather than at the top — so the plan leads with
/// the itinerary and "why this works", and ends on the cautions before the CTA.
class _PlanCautionsSection extends StatelessWidget {
  const _PlanCautionsSection({required this.warnings, required this.proTips});

  final List<String> warnings;
  final List<String> proTips;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (warnings.isEmpty && proTips.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (proTips.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: colorScheme.primary.withAlpha(10),
                border: Border.all(color: colorScheme.primary.withAlpha(30)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.lightbulb_rounded,
                        size: 20,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Expert Pro-Tips',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: colorScheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _CollapsibleBulletList(
                    items: proTips,
                    accentColor: colorScheme.primary,
                    bullet: Text(
                      '• ',
                      style: TextStyle(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    textStyle: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (warnings.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: colorScheme.errorContainer.withAlpha(40),
                border: Border.all(
                    color: colorScheme.error.withAlpha(60), width: 1.5),
                boxShadow: [
                  BoxShadow(
                    color: colorScheme.error.withAlpha(15),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: colorScheme.error,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.warning_amber_rounded,
                          size: 14,
                          color: colorScheme.onError,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Safety Warnings',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: colorScheme.error,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.2,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _CollapsibleBulletList(
                    items: warnings,
                    accentColor: colorScheme.error,
                    bullet: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Icon(
                        Icons.error_outline_rounded,
                        size: 14,
                        color: colorScheme.error.withAlpha(180),
                      ),
                    ),
                    textStyle: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onErrorContainer,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _ProsConsCard extends StatelessWidget {
  const _ProsConsCard({required this.pros, required this.cons});
  final List<String> pros;
  final List<String> cons;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      width: double.infinity,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: colorScheme.surface,
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(50)),
      ),
      child: Column(
        children: [
          if (pros.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              color: Colors.green.withAlpha(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.thumb_up_alt_rounded, size: 16, color: Colors.green),
                      const SizedBox(width: 8),
                      Text(
                        'Why this plan works',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: Colors.green.shade800,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _CollapsibleBulletList(
                    items: pros,
                    accentColor: Colors.green.shade800,
                    bullet: const Text('• ', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
                    textStyle: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          if (pros.isNotEmpty && cons.isNotEmpty)
            Divider(height: 1, color: colorScheme.outlineVariant.withAlpha(50)),
          if (cons.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              color: Colors.orange.withAlpha(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.info_outline_rounded, size: 16, color: Colors.orange),
                      const SizedBox(width: 8),
                      Text(
                        'Keep in mind',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: Colors.orange.shade900,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _CollapsibleBulletList(
                    items: cons,
                    accentColor: Colors.orange.shade900,
                    bullet: const Text('• ', style: TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)),
                    textStyle: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _CollapsibleBulletList extends StatefulWidget {
  const _CollapsibleBulletList({
    required this.items,
    required this.accentColor,
    this.bullet,
    this.textStyle,
  });

  final List<dynamic> items;
  final Widget? bullet;
  final TextStyle? textStyle;
  final Color accentColor;

  @override
  State<_CollapsibleBulletList> createState() => _CollapsibleBulletListState();
}

class _CollapsibleBulletListState extends State<_CollapsibleBulletList> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = widget.items.length;
    final showCount = _expanded ? total : (total > 3 ? 3 : total);
    final hasMore = total > 3;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ...List.generate(showCount, (index) {
          final item = widget.items[index].toString();
          return Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                widget.bullet ??
                    Text(
                      '• ',
                      style: TextStyle(
                        color: widget.accentColor,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    item,
                    style: widget.textStyle ?? theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          );
        }),
        if (hasMore) ...[
          const SizedBox(height: 2),
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _expanded ? 'Show less' : 'Show ${total - 3} more',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: widget.accentColor,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _expanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 14,
                    color: widget.accentColor,
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _LegacyTimelineItem extends StatelessWidget {
  const _LegacyTimelineItem({
    required this.stop,
    required this.index,
    required this.isLast,
    this.currencyCode = 'USD',
    this.profileCurrencyCode = 'USD',
  });

  final Map<String, dynamic> stop;
  final int index;
  final bool isLast;
  final String currencyCode;
  final String profileCurrencyCode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final name = stop['name']?.toString() ?? 'Stop ${index + 1}';
    final duration = _jsonInt(stop['duration_minutes']);
    final fee = _jsonNum(stop['entry_fee'])?.toDouble() ?? 0;
    final time = stop['time']?.toString();
    final notes = stop['notes']?.toString();
    final category = stop['category']?.toString();

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 32,
            child: Column(
              children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: colorScheme.secondary,
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: colorScheme.surface, width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: colorScheme.secondary.withAlpha(40),
                        blurRadius: 6,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 2,
                      color: colorScheme.outlineVariant,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
              child: Padding(
                  padding: EdgeInsets.only(bottom: isLast ? 0 : 20),
                  child: Card(
                    margin: EdgeInsets.zero,
                    elevation: 0,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (time != null) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: colorScheme.primary,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                time,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onPrimary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            child: Text(
                              name,
                              style: theme.textTheme.titleSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (category != null) ...[
                            Icon(Icons.category_outlined,
                                size: 14,
                                color: colorScheme.onSurfaceVariant),
                            const SizedBox(width: 4),
                            Text(
                              category,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(width: 12),
                          ],
                          if (duration != null) ...[
                            Icon(Icons.schedule,
                                size: 14,
                                color: colorScheme.onSurfaceVariant),
                            const SizedBox(width: 4),
                            Text(
                              '${duration}m',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(width: 12),
                          ],
                          if (fee > 0) ...[
                            Icon(Icons.account_balance_wallet_outlined,
                                size: 14,
                                color: colorScheme.onSurfaceVariant),
                            const SizedBox(width: 2),
                            Text(
                              formatPrice(fee, currencyCode: currencyCode, profileCurrencyCode: profileCurrencyCode),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (notes != null && notes.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          notes,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyState extends ConsumerWidget {
  const _EmptyState({required this.tripId});

  final String tripId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.auto_awesome,
              size: 64,
              color: colorScheme.primary.withAlpha(120),
            ),
            const SizedBox(height: 16),
            Text(
              'No Plan Yet',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              'Generate an AI-powered travel plan for your trip with optimized stops and timing.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: () => _navigateToGenerator(context, ref),
              icon: const Icon(Icons.auto_awesome),
              label: const Text('Generate Plan'),
            ),
            const SizedBox(height: 10),
            TextButton.icon(
              onPressed: () => context.push('/trip/$tripId/build'),
              icon: const Icon(Icons.edit_note_rounded, size: 20),
              label: const Text('Build it myself'),
            ),
          ],
        ),
      ),
    );
  }

  void _navigateToGenerator(BuildContext context, WidgetRef ref) {
    final tripAsync = ref.read(tripDetailProvider(tripId));
    final trip = tripAsync.valueOrNull;
    if (trip == null) return;

    final stopsAsync = ref.read(tripStopsProvider(tripId));
    final stops = stopsAsync.valueOrNull ?? [];

    final vehiclesAsync = ref.read(vehiclesProvider);
    Vehicle? vehicle;
    if (trip.vehicleId != null) {
      vehicle = vehiclesAsync.whenOrNull(
        data: (vehicles) {
          try {
            return vehicles.firstWhere((v) => v.id == trip.vehicleId);
          } catch (_) {
            return null;
          }
        },
      );
    }

    context.push(
      '/trip/$tripId/discover',
      extra: {
        'trip': trip,
        'stops': stops,
        'vehicle': vehicle,
      },
    );
  }
}

class _BottomActions extends StatelessWidget {
  const _BottomActions({
    required this.isApplying,
    required this.isPlanSaved,
    required this.canReplan,
    required this.isReplanning,
    this.isSticky = true,
    required this.onApply,
    required this.onOpenMap,
    required this.onRegenerate,
    required this.onReplanFromHere,
  });

  final bool isApplying;
  final bool isPlanSaved;
  final bool canReplan;
  final bool isReplanning;
  final bool isSticky;
  final VoidCallback onApply;
  final VoidCallback onOpenMap;
  final VoidCallback onRegenerate;
  final VoidCallback onReplanFromHere;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: EdgeInsets.fromLTRB(
        20,
        12,
        20,
        isSticky ? MediaQuery.of(context).padding.bottom + 12 : 12,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: isSticky
            ? Border(
                top: BorderSide(color: colorScheme.outlineVariant.withAlpha(60)),
              )
            : Border.all(color: colorScheme.outlineVariant.withAlpha(60)),
        borderRadius: isSticky ? null : BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          OutlinedButton.icon(
            onPressed: isApplying || isReplanning
                ? null
                : (canReplan ? onReplanFromHere : onRegenerate),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            icon: isReplanning
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(canReplan ? Icons.my_location_rounded : Icons.refresh, size: 18),
            label: Text(canReplan ? 'Replan From Here' : 'Regenerate'),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton.icon(
              onPressed: isApplying
                  ? null
                  : (isPlanSaved ? onOpenMap : onApply),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              icon: isApplying
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(isPlanSaved ? Icons.map_rounded : Icons.check),
              label: Text(isApplying
                  ? 'Applying...'
                  : (isPlanSaved ? 'Open Map' : 'Start Trip')),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Day-grouped timeline — single overlay sticky day chip + inline day labels
// ---------------------------------------------------------------------------

class _DayEvent {
  const _DayEvent({required this.event, required this.globalIndex});
  final Map<String, dynamic> event;
  final int globalIndex;
}

class _DayGroupedTimeline extends StatefulWidget {
  const _DayGroupedTimeline({
    required this.timeline,
    required this.recommendedDays,
    required this.topContent,
    required this.footer,
    required this.onMoreFor,
    required this.moreIconFor,
    this.bottomContent,
    this.belowCard,
    this.currencyCode = 'USD',
    this.profileCurrencyCode = 'USD',
  });

  final List<Map<String, dynamic>> timeline;
  final int recommendedDays;
  final Widget topContent;
  final Widget footer;
  // Rendered after the day cards, just above the footer (safety + pro-tips).
  final Widget? bottomContent;
  final VoidCallback? Function(Map<String, dynamic> event) onMoreFor;
  final IconData Function(Map<String, dynamic> event) moreIconFor;

  /// Extra content under an event's card (affiliate links); [isLast] is
  /// true for the timeline's last event.
  final Widget? Function(Map<String, dynamic> event, bool isLast)? belowCard;
  final String currencyCode;
  final String profileCurrencyCode;

  @override
  State<_DayGroupedTimeline> createState() => _DayGroupedTimelineState();
}

class _DayGroupedTimelineState extends State<_DayGroupedTimeline> {
  final _scrollController = ScrollController();
  final _stickyDayNotifier = ValueNotifier<int?>(null);
  final _dayStartKeys = <int, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_updateStickyDay);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateStickyDay());
  }

  @override
  void dispose() {
    _scrollController.removeListener(_updateStickyDay);
    _scrollController.dispose();
    _stickyDayNotifier.dispose();
    super.dispose();
  }

  // Pill is `Positioned(top: 8)` and ~32 px tall, so its bottom sits at ~40.
  // Switching the day when a boundary crosses this line keeps the pill in
  // sync with whatever content is visually entering from below the pill.
  static const double _stickyThreshold = 40.0;

  void _updateStickyDay() {
    if (!mounted) return;
    final hostBox = context.findRenderObject() as RenderBox?;
    if (hostBox == null || !hostBox.hasSize) return;

    final sortedDays = _dayStartKeys.keys.toList()..sort();
    int? currentDay;
    for (final day in sortedDays) {
      final key = _dayStartKeys[day]!;
      final box = key.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) continue;
      final localY = box.localToGlobal(Offset.zero, ancestor: hostBox).dy;
      if (localY <= _stickyThreshold) {
        currentDay = day;
      } else {
        break;
      }
    }

    // No fallback. While the overview header is still at the top, no day
    // boundary has reached the pill yet — the pill stays hidden instead of
    // being forced onto a "Day 1" label that overlaps the overview. As soon
    // as Day 1's first card crosses the pill it animates in naturally.
    _stickyDayNotifier.value = currentDay;
  }

  @override
  Widget build(BuildContext context) {
    // Group events by day, preserving insertion order.
    final grouped = <int, List<_DayEvent>>{};
    for (var i = 0; i < widget.timeline.length; i++) {
      final event = widget.timeline[i];
      // Model output: "day" may arrive as 2.0 or "2".
      final day = _jsonInt(event['day']) ?? 1;
      grouped.putIfAbsent(day, () => []).add(_DayEvent(event: event, globalIndex: i));
    }

    final days = grouped.keys.toList()..sort();
    final totalEvents = widget.timeline.length;
    final multiDay = widget.recommendedDays > 1 && days.length > 1;

    for (final day in days) {
      _dayStartKeys.putIfAbsent(day, () => GlobalKey());
    }
    _dayStartKeys.removeWhere((day, _) => !days.contains(day));

    final slivers = <Widget>[
      SliverToBoxAdapter(child: widget.topContent),
      const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.lg)),
    ];

    for (final day in days) {
      final events = grouped[day]!;

      // Zero-height SliverToBoxAdapter as the day's position anchor.
      // SliverToBoxAdapter's child is not managed by a builder delegate, so
      // unlike SliverList items it is never recycled when scrolled outside
      // the cache extent. That keeps the GlobalKey attached to a live
      // RenderBox no matter how far the user has scrolled — without this,
      // deep scrolls disposed the key-bearing card and the detector fell
      // back to "Day 1".
      if (multiDay) {
        slivers.add(SliverToBoxAdapter(
          child: SizedBox(key: _dayStartKeys[day], height: 0),
        ));
        slivers.add(SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.md,
          ),
          sliver: SliverToBoxAdapter(
            child: PlanDayHeader(
              summary: PlanDaySummary.fromEvents(
                day,
                events.map((e) => e.event).toList(),
              ),
              currencyCode: widget.currencyCode,
              profileCurrencyCode: widget.profileCurrencyCode,
            ),
          ),
        ));
      }

      slivers.add(SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            final item = events[index];
            final globalIdx = item.globalIndex;
            final event = item.event;
            final card = PlanTimelineCard(
              time: event['time']?.toString() ?? '',
              endTime: event['end_time']?.toString(),
              title: event['title']?.toString() ?? '',
              subtitle: event['subtitle']?.toString(),
              type: event['type']?.toString() ?? '',
              durationMinutes: _jsonNum(event['duration_minutes']),
              distanceKm: _jsonNum(event['distance_km']),
              costEstimate: _jsonNum(event['cost_estimate']),
              roadInfo: event['road_info']?.toString(),
              tip: event['tip']?.toString(),
              isHiddenGem: _jsonBool(event['is_hidden_gem']),
              onMore: widget.onMoreFor(event),
              moreIcon: widget.moreIconFor(event),
              isFirst: globalIdx == 0,
              isLast: globalIdx == totalEvents - 1,
              day: day,
              // The PlanDayHeader owns the day label, so the per-card
              // mini-badge is suppressed to avoid duplication.
              isFirstInDay: false,
              currencyCode: widget.currencyCode,
              profileCurrencyCode: widget.profileCurrencyCode,
            );
            final below =
                widget.belowCard?.call(event, globalIdx == totalEvents - 1);
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: below == null
                  ? card
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [card, below],
                    ),
            );
          },
          childCount: events.length,
        ),
      ));
    }

    if (widget.bottomContent != null) {
      slivers.add(SliverToBoxAdapter(child: widget.bottomContent!));
    }

    slivers.add(
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.xl,
          ),
          child: widget.footer,
        ),
      ),
    );

    final scrollView = CustomScrollView(
      controller: _scrollController,
      slivers: slivers,
    );

    if (!multiDay) return scrollView;

    return Stack(
      children: [
        scrollView,
        Positioned(
          top: 8,
          left: AppSpacing.lg,
          child: ValueListenableBuilder<int?>(
            valueListenable: _stickyDayNotifier,
            builder: (context, day, _) {
              if (day == null) return const SizedBox.shrink();
              return IgnorePointer(child: _AnimatedDayBadge(day: day));
            },
          ),
        ),
      ],
    );
  }
}

class _AnimatedDayBadge extends StatefulWidget {
  const _AnimatedDayBadge({required this.day});
  final int day;

  @override
  State<_AnimatedDayBadge> createState() => _AnimatedDayBadgeState();
}

class _AnimatedDayBadgeState extends State<_AnimatedDayBadge> {
  int _prevDay = 0;

  @override
  void didUpdateWidget(_AnimatedDayBadge old) {
    super.didUpdateWidget(old);
    _prevDay = old.day;
  }

  @override
  Widget build(BuildContext context) {
    final forward = widget.day >= _prevDay;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 350),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, anim) {
        final isIncoming = (child.key as ValueKey<int>).value == widget.day;
        final inOffset = forward ? const Offset(0, 1) : const Offset(0, -1);
        final outOffset = forward ? const Offset(0, -1) : const Offset(0, 1);
        return FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: isIncoming ? inOffset : outOffset,
              end: Offset.zero,
            ).animate(anim),
            child: child,
          ),
        );
      },
      child: _StickyDayChip(key: ValueKey(widget.day), day: widget.day),
    );
  }
}

class _StickyDayChip extends StatelessWidget {
  const _StickyDayChip({super.key, required this.day});
  final int day;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Material(
      elevation: 6,
      borderRadius: AppRadii.brPill,
      shadowColor: cs.shadow.withAlpha(80),
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs + 1,
        ),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: AppRadii.brPill,
          border: Border.all(color: cs.primary.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.calendar_today_rounded, size: 14, color: cs.primary),
            const SizedBox(width: AppSpacing.sm),
            Text(
              'Day $day',
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w800,
                color: cs.primary,
                letterSpacing: -0.2,
                height: 1.0,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
