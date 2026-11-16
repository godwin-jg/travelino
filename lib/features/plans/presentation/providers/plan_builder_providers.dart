import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/core/utils/geo_utils.dart';
import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/plans/data/builder_event.dart';
import 'package:travelino/features/plans/data/itinerary_scheduler.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/trip.dart';

class PlanBuilderState {
  const PlanBuilderState({
    this.events = const [],
    this.dayCount = 1,
    this.dayStarts = const {},
    this.saving = false,
    this.initialized = false,
  });

  final List<BuilderEvent> events;
  final int dayCount;

  /// Start-of-day clock (minutes since midnight) per day, seeded from the
  /// imported itinerary so editing an AI plan keeps its day start.
  final Map<int, int> dayStarts;
  final bool saving;
  final bool initialized;

  PlanBuilderState copyWith({
    List<BuilderEvent>? events,
    int? dayCount,
    Map<int, int>? dayStarts,
    bool? saving,
    bool? initialized,
  }) {
    return PlanBuilderState(
      events: events ?? this.events,
      dayCount: dayCount ?? this.dayCount,
      dayStarts: dayStarts ?? this.dayStarts,
      saving: saving ?? this.saving,
      initialized: initialized ?? this.initialized,
    );
  }

  /// Live `ai_itinerary` preview (with `_local_id`s) for rendering the builder.
  Map<String, dynamic> get preview =>
      ItineraryScheduler.build(events, dayStarts: dayStarts);

  List<BuilderEvent> eventsForDay(int day) =>
      events.where((e) => e.day == day).toList();
}

typedef _PlaceRef = ({String title, double lat, double lng});

class PlanBuilderController extends StateNotifier<PlanBuilderState> {
  PlanBuilderController(this._ref, this.tripId)
      : super(const PlanBuilderState());

  final Ref _ref;
  final String tripId;
  static const _uuid = Uuid();

  /// Geo-located places in the itinerary when the builder opened — used on
  /// save to deselect the stops of places the user removed.
  List<_PlaceRef> _originalPlaces = const [];

  /// Seed the builder once the trip has loaded — from an existing itinerary
  /// (edit mode) or empty (build-from-scratch). Idempotent.
  void initialize(Trip trip) {
    if (state.initialized) return;
    final events = <BuilderEvent>[];
    final dayStarts = <int, int>{};
    final originalPlaces = <_PlaceRef>[];
    final timeline = (trip.aiItinerary?['timeline'] as List?) ?? const [];
    for (final raw in timeline) {
      if (raw is! Map) continue;
      final type = raw['type']?.toString() ?? 'attraction';
      // Drives are derived; depart/arrive are synthetic boundaries.
      if (type == 'drive' || type == 'depart' || type == 'arrive') continue;
      final day = (raw['day'] as num?)?.toInt() ?? 1;
      // Keep the AI's start of each day as that day's clock anchor, but don't
      // import per-event AI times: the scheduler treats a time as a manual pin,
      // so reordering would leave events out of time order.
      final start = ItineraryScheduler.parseHhmm(raw['time']?.toString());
      if (start != null) dayStarts.putIfAbsent(day, () => start);
      final event = BuilderEvent(
        localId: _uuid.v4(),
        day: day,
        type: type,
        title: raw['title']?.toString() ?? 'Stop',
        subtitle: raw['subtitle']?.toString(),
        durationMinutes: (raw['duration_minutes'] as num?)?.toInt() ?? 60,
        lat: (raw['lat'] as num?)?.toDouble(),
        lng: (raw['lng'] as num?)?.toDouble(),
        costEstimate: (raw['cost_estimate'] as num?)?.toDouble(),
        tip: raw['tip']?.toString(),
        isHiddenGem: raw['is_hidden_gem'] == true,
      );
      events.add(event);
      if (event.isPlace && event.lat != null && event.lng != null) {
        originalPlaces
            .add((title: event.title, lat: event.lat!, lng: event.lng!));
      }
    }
    _originalPlaces = originalPlaces;
    final maxDay = events.fold<int>(1, (m, e) => e.day > m ? e.day : m);
    state = state.copyWith(
      events: events,
      dayCount: trip.durationDays != null && trip.durationDays! > maxDay
          ? trip.durationDays!
          : maxDay,
      dayStarts: dayStarts,
      initialized: true,
    );
  }

  // ── mutations ──────────────────────────────────────────────
  void addPlace({
    required int day,
    required String name,
    required double lat,
    required double lng,
    String? placeId,
    String? photoUrl,
    String? category,
  }) {
    final e = BuilderEvent(
      localId: _uuid.v4(),
      day: day,
      type: 'attraction',
      title: name,
      lat: lat,
      lng: lng,
      placeId: placeId,
      photoUrl: photoUrl,
      category: category,
    );
    _setEvents([...state.events, e]);
  }

  void addManualEvent({required int day, required String type}) {
    final meta = kManualEventTypes.firstWhere(
      (m) => m.type == type,
      orElse: () => kManualEventTypes.first,
    );
    final e = BuilderEvent(
      localId: _uuid.v4(),
      day: day,
      type: type,
      title: meta.label,
      durationMinutes: meta.defaultMins,
    );
    _setEvents([...state.events, e]);
  }

  void updateEvent(BuilderEvent updated) {
    _setEvents([
      for (final e in state.events) e.localId == updated.localId ? updated : e,
    ]);
  }

  void removeEvent(String localId) {
    _setEvents(state.events.where((e) => e.localId != localId).toList());
  }

  void reorderWithinDay(int day, int oldIndex, int newIndex) {
    final dayItems = state.eventsForDay(day);
    if (oldIndex < 0 || oldIndex >= dayItems.length) return;
    if (newIndex > oldIndex) newIndex -= 1;
    final moved = dayItems.removeAt(oldIndex);
    dayItems.insert(newIndex.clamp(0, dayItems.length), moved);
    _rebuildDay(day, dayItems);
  }

  void addDay() => state = state.copyWith(dayCount: state.dayCount + 1);

  /// Reassembles the flat list keeping day order, with [day] replaced by the
  /// supplied [ordered] list.
  void _rebuildDay(int day, List<BuilderEvent> ordered) {
    final byDay = <int, List<BuilderEvent>>{};
    for (final e in state.events) {
      byDay.putIfAbsent(e.day, () => []).add(e);
    }
    byDay[day] = ordered;
    final days = byDay.keys.toList()..sort();
    _setEvents([for (final d in days) ...byDay[d]!]);
  }

  /// Clears every manual time so the next preview/save is fully auto-scheduled.
  void autoSchedule() {
    _setEvents([
      for (final e in state.events) e.copyWith(clearTime: true),
    ]);
  }

  void _setEvents(List<BuilderEvent> events) =>
      state = state.copyWith(events: events);

  // ── persistence ────────────────────────────────────────────
  /// Writes the built itinerary onto the trip and materializes its stops.
  /// Returns true on success. [trip] is the current trip (for metadata).
  Future<bool> save(Trip trip, {String? title, String? summary}) async {
    if (state.events.isEmpty) return false;
    state = state.copyWith(saving: true);
    try {
      final original = trip.aiItinerary ?? const <String, dynamic>{};
      final built = ItineraryScheduler.stripTimeline(
        ItineraryScheduler.build(state.events, dayStarts: state.dayStarts),
      );
      _carryRoadInfo(built, original);
      final budget = _mergeBudget(built, original);
      final itinerary = <String, dynamic>{
        // Merge over the existing itinerary: the builder only rebuilds the
        // timeline and its totals (distance, driving and trip hours, cost),
        // so everything else — summary, pro tips, warnings, pros/cons, the
        // journal's custom narrative, the fuel estimate — must survive a
        // save.
        ...original,
        ...built,
        'route_label': title ??
            original['route_label'] ??
            trip.title ??
            trip.endLocationName,
        if (summary != null && summary.isNotEmpty) 'route_summary': summary,
        'budget_breakdown': budget,
        'total_cost_estimate': budget['total'],
      };

      await _ref
          .read(tripDetailRepositoryProvider)
          .updateTrip(trip.copyWith(aiItinerary: itinerary));

      // Materialize stops so the map, adoption and publishing all work. The
      // edited plan replaces the route; pass the places the user picked so
      // their place ids, coordinates and photos carry over.
      await _ref.read(planApplicationServiceProvider).applyItinerary(
            trip: trip,
            itinerary: itinerary,
            deselectUnplanned: true,
            knownPlaces: [
              for (final e in state.events)
                if (e.isPlace)
                  PlanPlaceRef(
                    name: e.title,
                    placeId: e.placeId,
                    lat: e.lat,
                    lng: e.lng,
                    photoUrl: e.photoUrl,
                  ),
            ],
          );
      await _deselectRemovedPlaces();

      _ref.invalidate(tripStopsProvider(tripId));
      _ref.invalidate(tripDetailProvider(tripId));
      return true;
    } catch (_) {
      return false;
    } finally {
      if (mounted) state = state.copyWith(saving: false);
    }
  }

  /// applyItinerary skips deselecting when some planned place couldn't be
  /// resolved. Places the user removed in the builder would then stay
  /// selected and keep routing the map and drive mode through them, so
  /// deselect their stops here.
  Future<void> _deselectRemovedPlaces() async {
    final current = <_PlaceRef>[
      for (final e in state.events)
        if (e.isPlace && e.lat != null && e.lng != null)
          (title: e.title, lat: e.lat!, lng: e.lng!),
    ];
    final currentPlaceIds = {
      for (final e in state.events)
        if (e.isPlace && e.placeId != null) e.placeId!,
    };
    final removed = _originalPlaces
        .where((o) => !current.any((c) => _samePlace(o, c)))
        .toList();
    if (removed.isEmpty) return;

    final stopRepo = _ref.read(stopRepositoryProvider);
    final stops = await stopRepo.getStopsForTrip(tripId);
    final ids = <String>[
      for (final s in stops)
        if (s.isSelected &&
            !(s.placeId != null && currentPlaceIds.contains(s.placeId)) &&
            removed.any((r) =>
                _samePlace(r, (title: s.name, lat: s.lat, lng: s.lng))) &&
            !current.any(
                (c) => _samePlace(c, (title: s.name, lat: s.lat, lng: s.lng))))
          s.id,
    ];
    if (ids.isNotEmpty) {
      await stopRepo.bulkSetSelection(ids, isSelected: false);
    }
  }

  /// Mirrors applyItinerary's matching: same name within 350 m, or anything
  /// within 120 m (covers renamed events).
  bool _samePlace(_PlaceRef a, _PlaceRef b) {
    final km = haversineKm(a.lat, a.lng, b.lat, b.lng);
    if (km <= 0.12) return true;
    final name = _normalizeName(a.title);
    return km <= 0.35 && name.isNotEmpty && name == _normalizeName(b.title);
  }

  /// Copies the AI's `road_info` onto rebuilt drive legs whose endpoints
  /// didn't change (the builder re-derives drives and would drop it).
  void _carryRoadInfo(
    Map<String, dynamic> built,
    Map<String, dynamic> original,
  ) {
    final roadInfo = <String, Object>{};
    String? lastPlace;
    Object? pendingInfo;
    String? pendingFrom;
    final timeline = original['timeline'];
    for (final e in timeline is List ? timeline : const []) {
      if (e is! Map) continue;
      final type = e['type']?.toString();
      if (type == 'drive') {
        pendingInfo = e['road_info'];
        pendingFrom = lastPlace;
      } else if (kPlaceEventTypes.contains(type)) {
        final name = _normalizeName(e['title']?.toString() ?? '');
        // A name that normalizes to nothing can't identify the leg.
        if (pendingInfo != null &&
            pendingFrom != null &&
            pendingFrom.isNotEmpty &&
            name.isNotEmpty) {
          roadInfo['$pendingFrom|$name'] = pendingInfo;
        }
        pendingInfo = null;
        lastPlace = name;
      }
    }
    if (roadInfo.isEmpty) return;

    String? prev;
    for (final e in (built['timeline'] as List?) ?? const []) {
      if (e is! Map<String, dynamic>) continue;
      final type = e['type']?.toString();
      if (type == 'drive') {
        final to = _normalizeName(
          (e['title']?.toString() ?? '').replaceFirst('Drive to ', ''),
        );
        final info = prev == null ? null : roadInfo['$prev|$to'];
        if (info != null) e['road_info'] = info;
      } else if (kPlaceEventTypes.contains(type)) {
        prev = _normalizeName(e['title']?.toString() ?? '');
      }
    }
  }

  /// The scheduler only knows food and entry fees; keep the AI's fuel and
  /// toll estimates so the plan's total cost doesn't silently shrink.
  Map<String, dynamic> _mergeBudget(
    Map<String, dynamic> built,
    Map<String, dynamic> original,
  ) {
    num? asNum(Object? v) => v is num ? v : null;
    final b = built['budget_breakdown'] is Map
        ? built['budget_breakdown'] as Map
        : const {};
    final ob = original['budget_breakdown'] is Map
        ? original['budget_breakdown'] as Map
        : const {};
    final food = asNum(b['food']) ?? 0;
    final entry = asNum(b['entry_fees']) ?? 0;
    final fuel = asNum(ob['fuel']) ?? asNum(original['fuel_cost_estimate']);
    final tolls = asNum(ob['tolls']);
    return {
      'food': food,
      'entry_fees': entry,
      'fuel': ?fuel,
      'tolls': ?tolls,
      'total': (food + entry + (fuel ?? 0) + (tolls ?? 0)).round(),
    };
  }

  /// Unicode-aware: letters (with their combining marks, e.g. Devanagari
  /// vowel signs) and digits of every script are kept, so non-Latin names
  /// don't all normalize to ''.
  String _normalizeName(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

final planBuilderControllerProvider = StateNotifierProvider.family
    .autoDispose<PlanBuilderController, PlanBuilderState, String>(
  (ref, tripId) => PlanBuilderController(ref, tripId),
);
