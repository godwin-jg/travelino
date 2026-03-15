import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/features/home/data/trip_repository.dart';
import 'package:travelino/shared/models/trip.dart';

final _rawRecentTripsProvider = FutureProvider<List<Trip>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.getRecentTrips(limit: 20);
});

final recentTripsProvider = FutureProvider<List<Trip>>((ref) async {
  final trips = await ref.watch(_rawRecentTripsProvider.future);
  final stayPref = ref.watch(stayPreferenceProvider);
  final maxBudget = ref.watch(budgetFilterProvider);

  var filtered = trips;

  if (stayPref != null) {
    filtered = filtered.where((t) => t.stayPreference == stayPref).toList();
  }
  if (maxBudget != null) {
    filtered = filtered
        .where((t) => t.budget != null && t.budget! <= maxBudget)
        .toList();
  }

  return filtered;
});

final allTripsProvider = FutureProvider<List<Trip>>((ref) {
  final repo = ref.watch(tripRepositoryProvider);
  return repo.getTrips();
});

final searchQueryProvider = StateProvider<String>((ref) => '');

final selectedCategoriesProvider = StateProvider<List<String>>((ref) => []);

final budgetFilterProvider = StateProvider<double?>((ref) => null);

final stayPreferenceProvider = StateProvider<String?>((ref) => null);
