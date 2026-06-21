import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/plans/data/builder_event.dart';
import 'package:travelino/features/plans/data/itinerary_scheduler.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/trip.dart';

class PlanBuilderState {
  const PlanBuilderState({
    this.events = const [],
    this.dayCount = 1,
    this.saving = false,
    this.initialized = false,
  });

  final List<BuilderEvent> events;
  final int dayCount;
  final bool saving;
  final bool initialized;

  PlanBuilderState copyWith({
    List<BuilderEvent>? events,
    int? dayCount,
    bool? saving,
    bool? initialized,
  }) {
    return PlanBuilderState(
      events: events ?? this.events,
      dayCount: dayCount ?? this.dayCount,
      saving: saving ?? this.saving,
      initialized: initialized ?? this.initialized,
    );
  }

  /// Live `ai_itinerary` preview (with `_local_id`s) for rendering the builder.
  Map<String, dynamic> get preview => ItineraryScheduler.build(events);

  List<BuilderEvent> eventsForDay(int day) =>
      events.where((e) => e.day == day).toList();
}

class PlanBuilderController extends StateNotifier<PlanBuilderState> {
  PlanBuilderController(this._ref, this.tripId)
      : super(const PlanBuilderState());

  final Ref _ref;
  final String tripId;
  static const _uuid = Uuid();

  /// Seed the builder once the trip has loaded — from an existing itinerary
  /// (edit mode) or empty (build-from-scratch). Idempotent.
  void initialize(Trip trip) {
    if (state.initialized) return;
    final events = <BuilderEvent>[];
    final timeline = (trip.aiItinerary?['timeline'] as List?) ?? const [];
    for (final raw in timeline) {
      if (raw is! Map) continue;
      final type = raw['type']?.toString() ?? 'attraction';
      // Drives are derived; depart/arrive are synthetic boundaries.
      if (type == 'drive' || type == 'depart' || type == 'arrive') continue;
      events.add(BuilderEvent(
        localId: _uuid.v4(),
        day: (raw['day'] as num?)?.toInt() ?? 1,
        type: type,
        title: raw['title']?.toString() ?? 'Stop',
        subtitle: raw['subtitle']?.toString(),
        durationMinutes: (raw['duration_minutes'] as num?)?.toInt() ?? 60,
        lat: (raw['lat'] as num?)?.toDouble(),
        lng: (raw['lng'] as num?)?.toDouble(),
        costEstimate: (raw['cost_estimate'] as num?)?.toDouble(),
        tip: raw['tip']?.toString(),
        isHiddenGem: raw['is_hidden_gem'] == true,
        time: raw['time']?.toString(),
      ));
    }
    final maxDay = events.fold<int>(1, (m, e) => e.day > m ? e.day : m);
    state = state.copyWith(
      events: events,
      dayCount: trip.durationDays != null && trip.durationDays! > maxDay
          ? trip.durationDays!
          : maxDay,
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
      final built = ItineraryScheduler.stripTimeline(
        ItineraryScheduler.build(state.events),
      );
      final itinerary = <String, dynamic>{
        'route_label': title ?? trip.title ?? trip.endLocationName,
        if (summary != null && summary.isNotEmpty) 'route_summary': summary,
        ...built,
      };

      await _ref
          .read(tripDetailRepositoryProvider)
          .updateTrip(trip.copyWith(aiItinerary: itinerary));

      // Materialize stops so the map, adoption and publishing all work. Pass
      // the place ids / photos the user picked, keyed by normalized name to
      // match applyItinerary's matching.
      final placeIds = <String, String>{};
      final photos = <String, String>{};
      for (final e in state.events) {
        if (!e.isPlace) continue;
        final key = _normalizeName(e.title);
        if (e.placeId != null) placeIds[key] = e.placeId!;
        if (e.photoUrl != null) photos[key] = e.photoUrl!;
      }
      await _ref.read(planApplicationServiceProvider).applyItinerary(
            trip: trip,
            itinerary: itinerary,
            placeIdLookup: placeIds,
            photoUrlLookup: photos,
          );

      _ref.invalidate(tripStopsProvider(tripId));
      _ref.invalidate(tripDetailProvider(tripId));
      return true;
    } catch (_) {
      return false;
    } finally {
      if (mounted) state = state.copyWith(saving: false);
    }
  }

  String _normalizeName(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

final planBuilderControllerProvider = StateNotifierProvider.family
    .autoDispose<PlanBuilderController, PlanBuilderState, String>(
  (ref, tripId) => PlanBuilderController(ref, tripId),
);
