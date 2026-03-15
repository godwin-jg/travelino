import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/features/map/data/predictive_service.dart';

final crowdLevelProvider =
    Provider.family<CrowdLevel, ({String placeId, DateTime time, String? category, Map<String, dynamic>? openingHours})>(
        (ref, params) {
  final service = ref.watch(predictiveServiceProvider);
  return service.estimateCrowdLevel(
    params.placeId,
    params.time,
    category: params.category,
    openingHours: params.openingHours,
  );
});

final queueTimeProvider =
    Provider.family<Duration, ({String placeId, DateTime time, String? category, Map<String, dynamic>? openingHours})>(
        (ref, params) {
  final service = ref.watch(predictiveServiceProvider);
  return service.estimateQueueTime(
    params.placeId,
    params.time,
    category: params.category,
    openingHours: params.openingHours,
  );
});

final bestTimeProvider =
    Provider.family<TimeOfDay, ({String placeId, String? category})>(
        (ref, params) {
  final service = ref.watch(predictiveServiceProvider);
  return service.getBestTimeToVisit(
    params.placeId,
    category: params.category,
  );
});

final selectedVisitTimeProvider = StateProvider<DateTime>((ref) {
  return DateTime.now();
});
