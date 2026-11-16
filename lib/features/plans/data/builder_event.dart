import 'package:flutter/material.dart';

/// A single editable item in the manual plan builder. The builder holds a flat
/// list of these; [ItineraryScheduler] turns them into the `ai_itinerary`
/// timeline JSON (computing times and inserting drive legs).
class BuilderEvent {
  BuilderEvent({
    required this.localId,
    required this.day,
    required this.type,
    required this.title,
    this.subtitle,
    this.durationMinutes = 60,
    this.lat,
    this.lng,
    this.placeId,
    this.photoUrl,
    this.category,
    this.costEstimate,
    this.tip,
    this.isHiddenGem = false,
    this.time, // manual "HH:mm"; null = let auto-schedule fill it
  });

  final String localId;
  final int day;
  final String type;
  final String title;
  final String? subtitle;
  final int durationMinutes;
  final double? lat;
  final double? lng;
  final String? placeId;
  final String? photoUrl;
  final String? category;
  final double? costEstimate;
  final String? tip;
  final bool isHiddenGem;
  final String? time;

  bool get isPlace => kPlaceEventTypes.contains(type);

  BuilderEvent copyWith({
    int? day,
    String? type,
    String? title,
    String? subtitle,
    int? durationMinutes,
    double? costEstimate,
    String? tip,
    bool? isHiddenGem,
    String? time,
    bool clearTime = false,
    bool clearCost = false,
  }) {
    return BuilderEvent(
      localId: localId,
      day: day ?? this.day,
      type: type ?? this.type,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      durationMinutes: durationMinutes ?? this.durationMinutes,
      lat: lat,
      lng: lng,
      placeId: placeId,
      photoUrl: photoUrl,
      category: category,
      costEstimate: clearCost ? null : (costEstimate ?? this.costEstimate),
      tip: tip ?? this.tip,
      isHiddenGem: isHiddenGem ?? this.isHiddenGem,
      time: clearTime ? null : (time ?? this.time),
    );
  }
}

/// Place-anchored event types — the ones that carry coordinates and get drive
/// legs auto-inserted between them. Mirrors AIRepository's place-event set.
const Set<String> kPlaceEventTypes = {
  'attraction',
  'viewpoint',
  'hidden_gem',
  'photo_op',
  'hotel',
};

/// Non-place event types a user can add by hand.
const List<({String type, String label, IconData icon, int defaultMins})>
    kManualEventTypes = [
  (type: 'breakfast', label: 'Breakfast', icon: Icons.free_breakfast_rounded, defaultMins: 60),
  (type: 'lunch', label: 'Lunch', icon: Icons.lunch_dining_rounded, defaultMins: 60),
  (type: 'dinner', label: 'Dinner', icon: Icons.dinner_dining_rounded, defaultMins: 90),
  (type: 'snack', label: 'Snack / Café', icon: Icons.local_cafe_rounded, defaultMins: 30),
  (type: 'rest_break', label: 'Free time', icon: Icons.self_improvement_rounded, defaultMins: 60),
  (type: 'fuel', label: 'Fuel stop', icon: Icons.local_gas_station_rounded, defaultMins: 15),
  (type: 'hotel', label: 'Hotel / Stay', icon: Icons.hotel_rounded, defaultMins: 0),
];

/// Whether a type is a meal (for budget bucketing).
bool isMealEvent(String type) =>
    type == 'breakfast' ||
    type == 'lunch' ||
    type == 'dinner' ||
    type == 'snack';
