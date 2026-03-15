import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/shared/models/trip.dart';

final recentTripsProvider = FutureProvider<List<Trip>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.getRecentTrips(limit: 20);
});
