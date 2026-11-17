import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';

class PlanApplyResult {
  const PlanApplyResult({
    required this.totalPlannedStops,
    required this.addedStops,
    required this.reusedStops,
    this.reselectedStops = 0,
    this.deselectedStops = 0,
    this.reordered = false,
  });

  final int totalPlannedStops;
  final int addedStops;

  /// Planned stops that matched a stop the trip already had.
  final int reusedStops;

  /// Matched stops that were not selected and have been selected.
  final int reselectedStops;

  /// Selected stops the plan no longer contains, now deselected.
  final int deselectedStops;

  /// Whether the stop order changed to follow the plan.
  final bool reordered;

  bool get alreadySaved =>
      totalPlannedStops > 0 &&
      addedStops == 0 &&
      reusedStops == totalPlannedStops &&
      reselectedStops == 0 &&
      deselectedStops == 0 &&
      !reordered;
}

/// A real place an itinerary was generated from. Lets
/// [PlanApplicationService.applyItinerary] resolve the model's timeline events
/// back to the place (place_id, coordinates, photo, rating, hours) even when
/// the model renames it or leaves its coordinates out.
class PlanPlaceRef {
  const PlanPlaceRef({
    required this.name,
    this.placeId,
    this.lat,
    this.lng,
    this.photoUrl,
    this.rating,
    this.reviewCount,
    this.openingHoursText,
  });

  /// Builds a ref from a discovered place. The photo URL is the place's one
  /// canonical photo URL ([DiscoveredPlace.photoUrl]): for an OSM place its
  /// Wikimedia Commons thumbnail, else the key-less Place Photo URL (see
  /// [PlacePhotoUrls]). Both are safe to persist. An OSM place keeps its
  /// `osm:` id as the place id, so the stop made from it stores that id.
  factory PlanPlaceRef.fromDiscoveredPlace(DiscoveredPlace place) {
    return PlanPlaceRef(
      name: place.name,
      placeId: place.placeId,
      lat: place.lat,
      lng: place.lng,
      photoUrl: place.photoUrl,
      rating: place.rating,
      reviewCount: place.userRatingsTotal,
      openingHoursText: place.openingHoursText,
    );
  }

  /// Top-level itinerary key under which a generated plan saves the selected
  /// places it visits ([toJson] entries). A saved plan applied later, e.g.
  /// from Plan View, resolves its events to the same places the generator
  /// did. This matters most for meals at selected restaurants, which are
  /// matched by place_id alone. [PlanApplicationService] reads it on every
  /// apply and check.
  static const itineraryKey = 'known_places';

  /// The places saved under [itineraryKey], parsed leniently: the itinerary
  /// is stored JSON, so a malformed entry is skipped rather than thrown on.
  static List<PlanPlaceRef> listFromItinerary(Map<String, dynamic> itinerary) {
    final raw = itinerary[itineraryKey];
    if (raw is! List) return const [];
    return [for (final entry in raw) ?_tryParse(entry)];
  }

  static PlanPlaceRef? _tryParse(Object? raw) {
    if (raw is! Map) return null;
    final name = _asString(raw['name']);
    if (name == null) return null;
    final hours = raw['opening_hours_text'];
    return PlanPlaceRef(
      name: name,
      placeId: _asString(raw['place_id']),
      lat: _asDouble(raw['lat']),
      lng: _asDouble(raw['lng']),
      photoUrl: _asString(raw['photo_url']),
      rating: _asDouble(raw['rating']),
      reviewCount: _asDouble(raw['review_count'])?.round(),
      openingHoursText: hours is List
          ? [for (final line in hours) ?_asString(line)]
          : null,
    );
  }

  /// One [itineraryKey] entry. The photo URL is key-less, so it is safe to
  /// store.
  Map<String, dynamic> toJson() {
    final id = placeId?.trim();
    final hours = openingHoursText;
    return {
      'name': name,
      if (id != null && id.isNotEmpty) 'place_id': id,
      'lat': ?lat,
      'lng': ?lng,
      'photo_url': ?photoUrl,
      'rating': ?rating,
      'review_count': ?reviewCount,
      if (hours != null && hours.isNotEmpty) 'opening_hours_text': hours,
    };
  }

  final String name;

  /// Google place_id, or the `osm:` id of a place from the OSM places table.
  /// `existing_<stopId>` (how route discovery passes stops the trip already
  /// has) is understood as a reference to that stop.
  final String? placeId;
  final double? lat;
  final double? lng;
  final String? photoUrl;
  final double? rating;
  final int? reviewCount;

  /// Google `opening_hours.weekday_text`.
  final List<String>? openingHoursText;
}

class PlanApplicationService {
  PlanApplicationService(this._stopRepo, this._tripRepo);

  final StopRepository _stopRepo;
  final TripDetailRepository _tripRepo;

  static const _stoppableTypes = {
    'attraction',
    'viewpoint',
    'hidden_gem',
    'photo_op',
    'hotel',
  };

  /// Meal event types (the schema's plus ones models drift to). A meal is a
  /// planned stop only when its echoed place_id is a known place or stop (a
  /// selected restaurant or cafe); otherwise it is logistics.
  static const _mealTypes = {
    'breakfast',
    'lunch',
    'dinner',
    'snack',
    'meal',
    'restaurant',
    'cafe',
    'food',
  };

  /// Prefix route discovery uses for stops the trip already has.
  static const _existingStopPrefix = 'existing_';

  /// When the event has coordinates, a known place with the same name only
  /// counts this close ("Sunset Point" on day 1 vs day 3 of a road trip are
  /// different places).
  static const _sameNameMaxKm = 2.0;

  /// Name containment ("Visit Mysore Palace" / "Mysore Palace") only counts
  /// this close when the event has coordinates; a broader place ("Hampi")
  /// must not swallow a nearby sight ("Lotus Mahal, Hampi").
  static const _containedNameMaxKm = 0.5;

  /// The model echoed a place's coordinates under a different title.
  static const _sameSpotKm = 0.15;

  /// Single words too generic to identify a place by containment alone.
  static const _genericNameWords = {
    'temple', 'fort', 'palace', 'beach', 'lake', 'park', 'museum', 'falls',
    'waterfall', 'viewpoint', 'view', 'point', 'hill', 'hills', 'garden',
    'church', 'mosque', 'market', 'hotel', 'resort', 'dam', 'cave', 'caves',
    'island', 'river', 'zoo', 'gate', 'lunch', 'dinner', 'breakfast',
    'brunch', 'snack', 'snacks', 'meal', 'food', 'cafe', 'café', 'coffee',
    'restaurant', 'bakery', 'dhaba',
  };

  /// Materializes [itinerary] as the trip's route: stops in the plan are
  /// matched to existing stops or created and selected, and the plan's stops
  /// are ordered as the plan visits them (day by day, as the model scheduled
  /// them). Other selected stops stay where they were in the route, after the
  /// planned stop they followed.
  ///
  /// [deselectUnplanned]: the plan replaces the route (a newly generated or
  /// rebuilt plan), so selected stops it doesn't visit are deselected. Leave
  /// it false when re-applying a saved plan (Plan View), where selected stops
  /// outside the plan are the user's own additions. Deselection is skipped
  /// when some planned place could not be resolved to a stop or coordinates,
  /// since that place may be one of those stops.
  ///
  /// [knownPlaces] are the places the plan was generated from; timeline
  /// events are resolved to them by the `place_id` the model echoes, by name,
  /// or by coordinates. The places a generated plan saved with itself
  /// ([PlanPlaceRef.itineraryKey]) are always used as well, so applying a
  /// saved plan without them (Plan View) still turns meals at selected
  /// restaurants into stops. [placeIdLookup] / [photoUrlLookup] (keyed by
  /// normalized name) are the older, name-only form of the same data.
  Future<PlanApplyResult> applyItinerary({
    required Trip trip,
    required Map<String, dynamic> itinerary,
    bool deselectUnplanned = false,
    List<PlanPlaceRef> knownPlaces = const [],
    Map<String, String> placeIdLookup = const {},
    Map<String, String> photoUrlLookup = const {},
  }) async {
    const nothingPlanned = PlanApplyResult(
      totalPlannedStops: 0,
      addedStops: 0,
      reusedStops: 0,
    );
    final events = _parseEvents(itinerary);
    // A meal with a place_id may be at a selected restaurant (a food-only
    // plan); _plannedStops decides once the known places and stops are in.
    if (!events.any((e) => e.stoppable || e.mayBeMealStop)) {
      return nothingPlanned;
    }

    final existingStops = await _stopRepo.getStopsForTrip(trip.id);
    final plannedStops = _plannedStops(events, [
      ...knownPlaces.map(_refFromKnownPlace),
      ...PlanPlaceRef.listFromItinerary(itinerary).map(_refFromKnownPlace),
      ...existingStops.map(_refFromStop),
      ..._refsFromLookups(placeIdLookup, photoUrlLookup),
    ]);
    if (plannedStops.isEmpty) return nothingPlanned;

    final usedStopIds = <String>{};
    final matched = <({_PlannedStopDraft draft, Stop stop})>[];
    final newDrafts = <_PlannedStopDraft>[];
    // Stop events with no title can't be matched to anything either.
    var unplaceable =
        events.where((e) => e.stoppable && e.title.isEmpty).length;

    for (final planned in plannedStops) {
      final match = _findMatchingStop(planned, existingStops, usedStopIds);
      if (match != null) {
        usedStopIds.add(match.id);
        matched.add((draft: planned, stop: match));
      } else if (planned.hasCoords) {
        newDrafts.add(planned);
      } else {
        unplaceable++;
      }
    }
    if (unplaceable > 0) {
      debugPrint(
        '[PlanApply] trip=${trip.id} skipped $unplaceable planned stops '
        'without a title, coordinates or a known place',
      );
    }
    // Nothing could be placed: leave the route alone.
    if (matched.isEmpty && newDrafts.isEmpty) return nothingPlanned;

    // Selected stops the plan doesn't visit. Keep those a non-stop event
    // (meal, fuel, ...) refers to, and place them where that event is.
    final extras = existingStops
        .where((s) => s.isSelected && !usedStopIds.contains(s.id))
        .toList();
    final referencedExtras = _stopsReferencedByOtherEvents(events, extras);
    // A replaced route drops stops the new plan doesn't visit (they would
    // otherwise still be navigated to), unless a planned place couldn't be
    // resolved: the stop it stands for is then among the extras.
    final idsToDeselect = deselectUnplanned && unplaceable == 0
        ? [
            for (final stop in extras)
              if (!referencedExtras.containsKey(stop.id)) stop.id,
          ]
        : const <String>[];
    final idsToSelect = [
      for (final m in matched)
        if (!m.stop.isSelected) m.stop.id,
    ];

    if (idsToSelect.isNotEmpty) {
      await _stopRepo.bulkSetSelection(idsToSelect, isSelected: true);
    }
    if (idsToDeselect.isNotEmpty) {
      await _stopRepo.bulkSetSelection(idsToDeselect, isSelected: false);
    }

    if (newDrafts.isNotEmpty) {
      final now = DateTime.now();
      final baseIndex =
          existingStops.fold<int>(-1, (m, s) => max(m, s.orderIndex)) + 1;
      final newStops = [
        for (var i = 0; i < newDrafts.length; i++)
          _newStop(
            newDrafts[i],
            tripId: trip.id,
            orderIndex: baseIndex + i,
            now: now,
          ),
      ];
      await _stopRepo.addStops(newStops);
    }

    final reordered = await _orderStopsByPlan(
      tripId: trip.id,
      planPositionByStopId: {
        for (final m in matched) m.stop.id: m.draft.eventIndex,
        ...referencedExtras,
      },
      newDrafts: newDrafts,
      previousStopIds: {for (final s in existingStops) s.id},
    );

    if (trip.status == 'draft') {
      await _tripRepo.updateTripStatus(trip.id, 'planned');
    }

    // Best-effort, after the route is complete: a failed photo write must not
    // leave the route half-applied.
    await _repairStopPhotos(matched);

    return PlanApplyResult(
      totalPlannedStops: matched.length + newDrafts.length,
      addedStops: newDrafts.length,
      reusedStops: matched.length,
      reselectedStops: idsToSelect.length,
      deselectedStops: idsToDeselect.length,
      reordered: reordered,
    );
  }

  /// Whether every place the plan stops at is a selected stop, i.e. applying
  /// the plan again (as Plan View does) would add or select nothing. Selected
  /// stops outside the plan don't count against it: they are the user's own
  /// additions (Map View, Explore, Edit stops), which re-applying keeps.
  /// Resolves events with the same refs a Plan View apply uses (the plan's
  /// saved known places, then the stops), so a meal at a selected restaurant
  /// that is not a stop yet counts as unapplied.
  /// Runs during build, so it must stay cheap and never throw on odd model
  /// output.
  bool isItineraryApplied({
    required Map<String, dynamic>? itinerary,
    required List<Stop> stops,
  }) {
    if (itinerary == null) return false;

    final events = _parseEvents(itinerary);
    final plannedStops = _plannedStops(events, [
      ...PlanPlaceRef.listFromItinerary(itinerary).map(_refFromKnownPlace),
      ...stops.map(_refFromStop),
    ]);
    if (plannedStops.isEmpty) return false;

    final selectedStops = stops.where((stop) => stop.isSelected).toList();
    final usedStopIds = <String>{};
    for (final planned in plannedStops) {
      final match = _findMatchingStop(planned, selectedStops, usedStopIds);
      if (match != null) {
        usedStopIds.add(match.id);
        continue;
      }
      // Applying would add (or select) a stop for it. A stop that can't be
      // placed at all is skipped by applyItinerary too, so it doesn't count.
      if (planned.hasCoords ||
          _findMatchingStop(planned, stops, usedStopIds) != null) {
        return false;
      }
    }
    return true;
  }

  // ── parsing ────────────────────────────────────────────────

  List<_PlanEvent> _parseEvents(Map<String, dynamic> itinerary) {
    final timeline = itinerary['timeline'];
    if (timeline is List && timeline.isNotEmpty) {
      return [
        for (final raw in timeline)
          if (raw is Map) _PlanEvent.fromTimeline(raw),
      ];
    }
    final legacyStops = itinerary['stops'];
    if (legacyStops is List) {
      return [
        for (final raw in legacyStops)
          if (raw is Map) _PlanEvent.fromLegacyStop(raw),
      ];
    }
    return const [];
  }

  /// One draft per distinct place the plan stops at, in plan order. A meal
  /// event counts only when its echoed place_id is one of [refs] (a selected
  /// restaurant or a stop), so a food-only plan still becomes a route.
  List<_PlannedStopDraft> _plannedStops(
    List<_PlanEvent> events,
    List<_PlaceRef> refs,
  ) {
    final drafts = <_PlannedStopDraft>[];
    final seen = <String>{};

    for (var i = 0; i < events.length; i++) {
      final event = events[i];
      final ({_PlaceRef ref, bool trustCoords})? resolved;
      if (event.stoppable) {
        if (event.title.isEmpty) continue;
        resolved = _resolveRef(event, refs);
      } else if (event.mayBeMealStop) {
        // Never by name or coordinates: "Lunch" near a selected cafe is
        // still just lunch.
        final ref = _refByEchoedId(event, refs);
        if (ref == null) continue;
        resolved = (ref: ref, trustCoords: true);
      } else {
        continue;
      }
      final ref = resolved?.ref;
      // A name-containment match ("Virupaksha Temple, Hampi" -> "Hampi") may
      // be a broader place, so the event keeps its own coordinates if it has
      // them.
      final useRefCoords = ref != null &&
          ref.hasCoords &&
          (resolved!.trustCoords || !event.hasCoords);
      final lat = useRefCoords ? ref.lat : event.lat;
      final lng = useRefCoords ? ref.lng : event.lng;
      final trustedId =
          event.placeIdTrusted ? _splitPlaceId(event.placeId) : null;
      final placeId = ref?.placeId ?? trustedId?.placeId;
      final stopId = ref?.stopId ?? trustedId?.stopId;

      // A meal's title is "Lunch at <place>": a stop made from it takes the
      // place's own name.
      final name =
          event.stoppable ? event.title : (ref?.name ?? event.title).trim();
      if (name.isEmpty) continue;
      final nameKey = _normalizeName(name);
      final String key;
      if (placeId != null) {
        key = 'place:$placeId';
      } else if (stopId != null) {
        key = 'stop:$stopId';
      } else if (lat != null && lng != null) {
        key = 'name:$nameKey:${lat.toStringAsFixed(3)}:${lng.toStringAsFixed(3)}';
      } else {
        key = 'name:$nameKey';
      }
      if (!seen.add(key)) continue;

      final photoUrl = ref?.photoUrl;
      drafts.add(
        _PlannedStopDraft(
          eventIndex: i,
          name: name,
          nameKey: nameKey,
          lat: lat,
          lng: lng,
          category: event.category,
          entryFee: event.entryFee,
          estimatedDurationMinutes: event.durationMinutes,
          isHiddenGem: event.isHiddenGem,
          placeId: placeId,
          stopId: stopId,
          photoUrls: photoUrl == null ? const [] : [photoUrl],
          averageRating: ref?.rating,
          reviewCount: ref?.reviewCount,
          openingHoursText: ref?.openingHoursText,
        ),
      );
    }

    return drafts;
  }

  /// Finds the place a model event stands for: by echoed place_id, then by
  /// exact name (within [_sameNameMaxKm]), then by the event sitting on the
  /// place's coordinates or one name containing the other (within
  /// [_containedNameMaxKm]; the containing match wins only when it is also on
  /// the spot). Distance limits apply only when both sides have coordinates.
  /// Without a match the event keeps its own coordinates. [trustCoords] is
  /// false for a containment match away from the event, whose ref may be a
  /// broader place.
  ({_PlaceRef ref, bool trustCoords})? _resolveRef(
    _PlanEvent event,
    List<_PlaceRef> refs,
  ) {
    if (refs.isEmpty) return null;

    final echoedRef = _refByEchoedId(event, refs);
    if (echoedRef != null) return (ref: echoedRef, trustCoords: true);

    // 0 when either side has no coordinates (nothing to compare).
    double distanceTo(_PlaceRef ref) => event.hasCoords && ref.hasCoords
        ? _haversineKm(event.lat!, event.lng!, ref.lat!, ref.lng!)
        : 0;

    final key = _normalizeName(event.title);
    _PlaceRef? contained;
    var containedDistance = double.infinity;
    if (key.isNotEmpty) {
      // Same name far away is a different place ("Sunset Point" on day 1 vs
      // day 3 of a road trip).
      _PlaceRef? sameName;
      var sameNameDistance = double.infinity;
      for (final ref in refs) {
        if (ref.key != key) continue;
        final d = distanceTo(ref);
        if (d <= _sameNameMaxKm && d < sameNameDistance) {
          sameName = ref;
          sameNameDistance = d;
        }
      }
      if (sameName != null) return (ref: sameName, trustCoords: true);

      // The most specific (longest) contained name wins.
      var bestLength = 0;
      for (final ref in refs) {
        if (ref.key.isEmpty || ref.key == key) continue;
        final (shorter, longer) =
            ref.key.length <= key.length ? (ref.key, key) : (key, ref.key);
        if (shorter.length < 4 || _genericNameWords.contains(shorter)) continue;
        if (!' $longer '.contains(' $shorter ')) continue;
        final d = distanceTo(ref);
        if (d > _containedNameMaxKm) continue;
        if (ref.key.length > bestLength ||
            (ref.key.length == bestLength && d < containedDistance)) {
          contained = ref;
          bestLength = ref.key.length;
          containedDistance = d;
        }
      }
    }

    // A hotel can sit right next to an attraction, so it needs a name match.
    _PlaceRef? onSpot;
    if (event.hasCoords && !event.isHotel) {
      var onSpotDistance = double.infinity;
      for (final ref in refs) {
        if (!ref.hasCoords) continue;
        final d = distanceTo(ref);
        if (d <= _sameSpotKm && d < onSpotDistance) {
          onSpot = ref;
          onSpotDistance = d;
        }
      }
    }

    if (contained != null) {
      final containedOnSpot =
          event.hasCoords && contained.hasCoords && containedDistance <= _sameSpotKm;
      if (containedOnSpot) return (ref: contained, trustCoords: true);
      // Another place sits right where the event is: that's the one.
      if (onSpot != null) return (ref: onSpot, trustCoords: true);
      return (ref: contained, trustCoords: false);
    }
    return onSpot == null ? null : (ref: onSpot, trustCoords: true);
  }

  /// The ref whose Google place_id or stop the event's echoed place_id
  /// names, if any.
  _PlaceRef? _refByEchoedId(_PlanEvent event, List<_PlaceRef> refs) {
    final echoed = _splitPlaceId(event.placeId);
    if (echoed == null) return null;
    for (final ref in refs) {
      if ((echoed.placeId != null && ref.placeId == echoed.placeId) ||
          (echoed.stopId != null && ref.stopId == echoed.stopId)) {
        return ref;
      }
    }
    return null;
  }

  /// Stops among [candidates] that a non-stop event (meal, fuel, rest, ...)
  /// refers to, mapped to the index of the first such event.
  Map<String, int> _stopsReferencedByOtherEvents(
    List<_PlanEvent> events,
    List<Stop> candidates,
  ) {
    if (candidates.isEmpty) return const {};
    final refs = candidates.map(_refFromStop).toList();
    final referenced = <String, int>{};
    for (var i = 0; i < events.length; i++) {
      final event = events[i];
      if (event.stoppable) continue;
      final stopId = _resolveRef(event, refs)?.ref.stopId;
      if (stopId != null) referenced.putIfAbsent(stopId, () => i);
    }
    return referenced;
  }

  _PlaceRef _refFromKnownPlace(PlanPlaceRef place) {
    final id = _splitPlaceId(place.placeId);
    final coords = _validCoords(place.lat, place.lng);
    final hours = place.openingHoursText;
    return _PlaceRef(
      key: _normalizeName(place.name),
      name: place.name,
      placeId: id?.placeId,
      stopId: id?.stopId,
      lat: coords?.lat,
      lng: coords?.lng,
      photoUrl: _cleanPhotoUrl(place.photoUrl),
      rating: place.rating,
      reviewCount: place.reviewCount,
      openingHoursText: hours == null || hours.isEmpty ? null : hours,
    );
  }

  _PlaceRef _refFromStop(Stop stop) {
    final placeId = stop.placeId;
    final coords = _validCoords(stop.lat, stop.lng);
    return _PlaceRef(
      key: _normalizeName(stop.name),
      name: stop.name,
      placeId: placeId == null || placeId.isEmpty ? null : placeId,
      stopId: stop.id,
      lat: coords?.lat,
      lng: coords?.lng,
    );
  }

  List<_PlaceRef> _refsFromLookups(
    Map<String, String> placeIdLookup,
    Map<String, String> photoUrlLookup,
  ) {
    return [
      for (final name in {...placeIdLookup.keys, ...photoUrlLookup.keys})
        if (_normalizeName(name).isNotEmpty)
          _PlaceRef(
            key: _normalizeName(name),
            placeId: _splitPlaceId(placeIdLookup[name])?.placeId,
            stopId: _splitPlaceId(placeIdLookup[name])?.stopId,
            photoUrl: _cleanPhotoUrl(photoUrlLookup[name]),
          ),
    ];
  }

  /// Splits an id into a Google place_id or an `existing_<stopId>` stop
  /// reference. Null for a missing or blank id.
  ({String? placeId, String? stopId})? _splitPlaceId(String? raw) {
    final id = raw?.trim();
    if (id == null || id.isEmpty) return null;
    if (id.startsWith(_existingStopPrefix)) {
      final stopId = id.substring(_existingStopPrefix.length);
      return stopId.isEmpty ? null : (placeId: null, stopId: stopId);
    }
    return (placeId: id, stopId: null);
  }

  /// Photo URLs are persisted, so they must never carry the Maps API key.
  String? _cleanPhotoUrl(String? url) {
    final trimmed = url?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return PlacePhotoUrls.stripKey(trimmed);
  }

  // ── writes ─────────────────────────────────────────────────

  Stop _newStop(
    _PlannedStopDraft draft, {
    required String tripId,
    required int orderIndex,
    required DateTime now,
  }) {
    final hours = draft.openingHoursText;
    return Stop(
      id: '',
      tripId: tripId,
      placeId: draft.placeId,
      name: draft.name,
      lat: draft.lat!,
      lng: draft.lng!,
      category: draft.category,
      entryFee: draft.entryFee,
      estimatedDurationMinutes: draft.estimatedDurationMinutes,
      vibeTags: const [],
      isHiddenGem: draft.isHiddenGem,
      isSelected: true,
      orderIndex: orderIndex,
      reviewCount: draft.reviewCount,
      averageRating: draft.averageRating,
      openingHours: hours == null ? null : {'weekday_text': hours},
      photoUrls: draft.photoUrls,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Strips API keys from matched stops' photo URLs and gives a photo to
  /// matched stops that have none, so the lookup isn't repeated per view.
  /// Best-effort: a failed write is logged and the next apply retries it.
  Future<void> _repairStopPhotos(
    List<({_PlannedStopDraft draft, Stop stop})> matched,
  ) async {
    final writes = <Future<void>>[];
    for (final m in matched) {
      final current = m.stop.photoUrls;
      final cleaned = current.map(PlacePhotoUrls.stripKey).toList();
      final next = cleaned.isNotEmpty ? cleaned : m.draft.photoUrls;
      if (!listEquals(next, current)) {
        writes.add(
          _stopRepo.setPhotoUrls(m.stop.id, next).catchError((Object e) {
            debugPrint('[PlanApply] photo repair failed stop=${m.stop.id}: $e');
          }),
        );
      }
    }
    await Future.wait(writes);
  }

  /// Orders the selected stops as the plan visits them (the model's day and
  /// time order, which Plan View shows), keeping unselected stops in their
  /// slots. A selected stop the plan doesn't place (one the user added) stays
  /// right after the planned stop it followed. Returns whether anything
  /// moved.
  Future<bool> _orderStopsByPlan({
    required String tripId,
    required Map<String, int> planPositionByStopId,
    required List<_PlannedStopDraft> newDrafts,
    required Set<String> previousStopIds,
  }) async {
    final allStops = await _stopRepo.getStopsForTrip(tripId);
    if (allStops.length < 2) return false;

    final positions = Map<String, int>.of(planPositionByStopId);
    if (newDrafts.isNotEmpty) {
      final created =
          allStops.where((s) => !previousStopIds.contains(s.id)).toList();
      final used = <String>{};
      for (final draft in newDrafts) {
        final stop = _findMatchingStop(draft, created, used);
        if (stop == null) continue;
        used.add(stop.id);
        positions.putIfAbsent(stop.id, () => draft.eventIndex);
      }
    }

    final currentIndex = {
      for (var i = 0; i < allStops.length; i++) allStops[i].id: i,
    };
    final selected = allStops.where((s) => s.isSelected).toList();
    // Unplaced selected stops travel with the planned stop before them.
    final leading = <Stop>[];
    final following = <String, List<Stop>>{};
    String? lastPlanned;
    for (final stop in selected) {
      if (positions.containsKey(stop.id)) {
        lastPlanned = stop.id;
        following[stop.id] = [];
      } else if (lastPlanned == null) {
        leading.add(stop);
      } else {
        following[lastPlanned]!.add(stop);
      }
    }
    final planned = selected.where((s) => positions.containsKey(s.id)).toList()
      ..sort((a, b) {
        final byPlan = positions[a.id]!.compareTo(positions[b.id]!);
        if (byPlan != 0) return byPlan;
        return currentIndex[a.id]!.compareTo(currentIndex[b.id]!);
      });
    final selectedInPlanOrder = [
      ...leading,
      for (final stop in planned) ...[stop, ...following[stop.id]!],
    ];

    var cursor = 0;
    final reordered = [
      for (final stop in allStops)
        stop.isSelected ? selectedInPlanOrder[cursor++] : stop,
    ];
    if (_sameStopOrder(allStops, reordered)) return false;

    await _stopRepo.reorderStops(tripId, reordered);
    return true;
  }

  // ── matching ───────────────────────────────────────────────

  Stop? _findMatchingStop(
    _PlannedStopDraft planned,
    List<Stop> candidates,
    Set<String> usedStopIds,
  ) {
    final stopId = planned.stopId;
    if (stopId != null && !usedStopIds.contains(stopId)) {
      for (final stop in candidates) {
        if (stop.id == stopId) return stop;
      }
    }
    for (final stop in candidates) {
      if (usedStopIds.contains(stop.id)) continue;
      if (_matchesPlannedStop(stop, planned)) return stop;
    }
    return null;
  }

  bool _matchesPlannedStop(Stop stop, _PlannedStopDraft planned) {
    if (planned.placeId != null &&
        stop.placeId != null &&
        planned.placeId == stop.placeId) {
      return true;
    }

    final sameName = planned.nameKey.isNotEmpty &&
        _normalizeName(stop.name) == planned.nameKey;
    if (!planned.hasCoords) return sameName;

    final distanceKm =
        _haversineKm(stop.lat, stop.lng, planned.lat!, planned.lng!);
    if (sameName && distanceKm <= 0.35) {
      return true;
    }

    return distanceKm <= 0.12 && stop.category == planned.category;
  }

  double _haversineKm(double lat1, double lng1, double lat2, double lng2) {
    const radiusKm = 6371.0;
    final dLat = (lat2 - lat1) * pi / 180;
    final dLng = (lng2 - lng1) * pi / 180;
    final sinLat = sin(dLat / 2);
    final sinLng = sin(dLng / 2);
    final a = sinLat * sinLat +
        cos(lat1 * pi / 180) * cos(lat2 * pi / 180) * sinLng * sinLng;
    return radiusKm * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  /// Lower-case words, keeping letters (with combining marks, e.g.
  /// Devanagari vowel signs) and digits of every script; an ASCII-only filter
  /// turned every non-Latin name into ''.
  String _normalizeName(String value) {
    return value
        .toLowerCase()
        .replaceAll(_nonWordChars, ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static final _nonWordChars =
      RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true);

  bool _sameStopOrder(List<Stop> a, List<Stop> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }
}

/// A timeline event (or legacy plan stop), parsed defensively: model output
/// is untrusted, so numbers may arrive as strings ("Free", "₹50") and flags
/// as "false".
class _PlanEvent {
  const _PlanEvent({
    required this.title,
    required this.stoppable,
    required this.isHotel,
    required this.isMeal,
    required this.category,
    required this.entryFee,
    required this.durationMinutes,
    required this.isHiddenGem,
    required this.lat,
    required this.lng,
    required this.placeId,
    required this.placeIdTrusted,
  });

  factory _PlanEvent.fromTimeline(Map<dynamic, dynamic> raw) {
    final type = _asString(raw['type'])?.trim();
    final coords = _validCoords(_asDouble(raw['lat']), _asDouble(raw['lng']));
    final isMeal = PlanApplicationService._mealTypes.contains(type);
    return _PlanEvent(
      title: (_asString(raw['title']) ?? '').trim(),
      stoppable: PlanApplicationService._stoppableTypes.contains(type),
      isHotel: type == 'hotel',
      isMeal: isMeal,
      category: isMeal ? 'restaurant' : AppConstants.mapCategoryForDb(type),
      // A meal's cost is the food, not an entry fee.
      entryFee: isMeal ? 0 : max(0, _asDouble(raw['cost_estimate']) ?? 0),
      durationMinutes: _asMinutes(raw['duration_minutes']),
      isHiddenGem: _asBool(raw['is_hidden_gem']),
      lat: coords?.lat,
      lng: coords?.lng,
      // Echoed by the model: only used when it matches a known place/stop.
      placeId: _asString(raw['place_id']),
      placeIdTrusted: false,
    );
  }

  factory _PlanEvent.fromLegacyStop(Map<dynamic, dynamic> raw) {
    final coords = _validCoords(_asDouble(raw['lat']), _asDouble(raw['lng']));
    return _PlanEvent(
      title: (_asString(raw['name']) ?? '').trim(),
      stoppable: true,
      isHotel: false,
      isMeal: false,
      category: AppConstants.mapCategoryForDb(_asString(raw['category'])),
      entryFee: max(0, _asDouble(raw['entry_fee']) ?? 0),
      durationMinutes: _asMinutes(raw['duration_minutes']),
      isHiddenGem: _asBool(raw['is_hidden_gem']),
      lat: coords?.lat,
      lng: coords?.lng,
      placeId: _asString(raw['place_id']),
      placeIdTrusted: true,
    );
  }

  final String title;
  final bool stoppable;
  final bool isHotel;

  /// Breakfast/lunch/dinner/snack (see [PlanApplicationService._mealTypes]).
  final bool isMeal;
  final String category;
  final double entryFee;
  final int? durationMinutes;
  final bool isHiddenGem;
  final double? lat;
  final double? lng;
  final String? placeId;

  /// Legacy plans stored place ids the app wrote itself.
  final bool placeIdTrusted;

  bool get hasCoords => lat != null && lng != null;

  /// A meal that names a place: a stop when that place_id is a known place
  /// or stop.
  bool get mayBeMealStop => isMeal && placeId != null;
}

class _PlaceRef {
  const _PlaceRef({
    required this.key,
    this.name,
    this.placeId,
    this.stopId,
    this.lat,
    this.lng,
    this.photoUrl,
    this.rating,
    this.reviewCount,
    this.openingHoursText,
  });

  /// Normalized name.
  final String key;

  /// Display name (null for the name-keyed lookups).
  final String? name;
  final String? placeId;

  /// The trip stop this ref stands for, if any.
  final String? stopId;
  final double? lat;
  final double? lng;

  /// Key-less photo URL.
  final String? photoUrl;
  final double? rating;
  final int? reviewCount;
  final List<String>? openingHoursText;

  bool get hasCoords => lat != null && lng != null;
}

class _PlannedStopDraft {
  const _PlannedStopDraft({
    required this.eventIndex,
    required this.name,
    required this.nameKey,
    required this.lat,
    required this.lng,
    required this.category,
    required this.entryFee,
    required this.estimatedDurationMinutes,
    required this.isHiddenGem,
    required this.placeId,
    required this.stopId,
    required this.photoUrls,
    required this.averageRating,
    required this.reviewCount,
    required this.openingHoursText,
  });

  /// Index of the first timeline event that visits this stop.
  final int eventIndex;

  /// The model's title, kept as the stop name: Plan View links timeline
  /// events to stops by this name.
  final String name;
  final String nameKey;
  final double? lat;
  final double? lng;
  final String? category;
  final double entryFee;
  final int? estimatedDurationMinutes;
  final bool isHiddenGem;
  final String? placeId;
  final String? stopId;
  final List<String> photoUrls;
  final double? averageRating;
  final int? reviewCount;
  final List<String>? openingHoursText;

  bool get hasCoords => lat != null && lng != null;
}

String? _asString(Object? value) {
  if (value == null) return null;
  final text = value.toString().trim();
  return text.isEmpty ? null : text;
}

/// Numbers from model output: `12.3`, `"12.3"`, `"₹1,200"`. "Free" -> null.
double? _asDouble(Object? value) {
  if (value is num) return value.isFinite ? value.toDouble() : null;
  if (value is String) {
    final match =
        RegExp(r'-?\d+(?:\.\d+)?').firstMatch(value.replaceAll(',', ''));
    return match == null ? null : double.tryParse(match.group(0)!);
  }
  return null;
}

int? _asMinutes(Object? value) {
  final minutes = _asDouble(value)?.round();
  return minutes == null || minutes < 0 ? null : minutes;
}

bool _asBool(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    return const {'true', 'yes', '1'}.contains(value.trim().toLowerCase());
  }
  return false;
}

/// Null unless both are real coordinates (0,0 is the model's "unknown").
({double lat, double lng})? _validCoords(double? lat, double? lng) {
  if (lat == null || lng == null || !lat.isFinite || !lng.isFinite) {
    return null;
  }
  if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
  if (lat == 0 && lng == 0) return null;
  return (lat: lat, lng: lng);
}

final planApplicationServiceProvider = Provider<PlanApplicationService>((ref) {
  return PlanApplicationService(
    ref.watch(stopRepositoryProvider),
    ref.watch(tripDetailRepositoryProvider),
  );
});
