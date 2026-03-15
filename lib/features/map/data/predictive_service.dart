import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum CrowdLevel { low, moderate, busy, veryBusy }

class PredictiveService {
  CrowdLevel estimateCrowdLevel(String placeId, DateTime visitTime,
      {String? category, Map<String, dynamic>? openingHours}) {
    final hour = visitTime.hour;
    final weekday = visitTime.weekday;
    final isWeekend = weekday == DateTime.saturday || weekday == DateTime.sunday;

    double score = 0;

    if (isWeekend) {
      score += 1.5;
    }

    final cat = category?.toLowerCase() ?? '';
    if (_isTempleOrMuseum(cat)) {
      if (hour >= 10 && hour <= 14) {
        score += 2.0;
      } else if (hour >= 8 && hour <= 10) {
        score += 1.0;
      } else if (hour >= 14 && hour <= 17) {
        score += 1.2;
      }
    } else if (_isRestaurant(cat)) {
      if (hour >= 12 && hour <= 14) {
        score += 2.5;
      } else if (hour >= 19 && hour <= 21) {
        score += 2.0;
      } else if (hour >= 11 && hour <= 12) {
        score += 1.0;
      }
    } else if (_isBeach(cat)) {
      if (hour >= 10 && hour <= 16) {
        score += 1.8;
      }
      if (isWeekend) {
        score += 1.0;
      }
    } else if (_isMarket(cat)) {
      if (hour >= 9 && hour <= 13) {
        score += 1.5;
      }
      if (isWeekend) {
        score += 1.2;
      }
    } else if (_isPark(cat)) {
      if ((hour >= 6 && hour <= 9) || (hour >= 16 && hour <= 19)) {
        score += 1.5;
      }
      if (isWeekend) {
        score += 1.0;
      }
    } else {
      if (hour >= 10 && hour <= 16) {
        score += 1.2;
      }
    }

    if (openingHours != null) {
      final isOpen = _checkIfOpen(openingHours, visitTime);
      if (!isOpen) return CrowdLevel.low;
    }

    if (score < 1.5) return CrowdLevel.low;
    if (score < 2.5) return CrowdLevel.moderate;
    if (score < 3.5) return CrowdLevel.busy;
    return CrowdLevel.veryBusy;
  }

  Duration estimateQueueTime(String placeId, DateTime visitTime,
      {String? category, Map<String, dynamic>? openingHours}) {
    final crowd = estimateCrowdLevel(
      placeId,
      visitTime,
      category: category,
      openingHours: openingHours,
    );

    int baseMinutes;
    switch (crowd) {
      case CrowdLevel.low:
        baseMinutes = 0;
      case CrowdLevel.moderate:
        baseMinutes = 10;
      case CrowdLevel.busy:
        baseMinutes = 25;
      case CrowdLevel.veryBusy:
        baseMinutes = 45;
    }

    final cat = category?.toLowerCase() ?? '';
    if (_isTempleOrMuseum(cat)) {
      baseMinutes = (baseMinutes * 1.4).round();
    } else if (_isRestaurant(cat)) {
      baseMinutes = (baseMinutes * 0.8).round();
    }

    return Duration(minutes: baseMinutes);
  }

  TimeOfDay getBestTimeToVisit(String placeId, {String? category}) {
    final cat = category?.toLowerCase() ?? '';

    if (_isTempleOrMuseum(cat)) {
      return const TimeOfDay(hour: 7, minute: 30);
    }
    if (_isBeach(cat)) {
      return const TimeOfDay(hour: 6, minute: 30);
    }
    if (_isRestaurant(cat)) {
      return const TimeOfDay(hour: 11, minute: 0);
    }
    if (_isMarket(cat)) {
      return const TimeOfDay(hour: 7, minute: 0);
    }
    if (_isPark(cat)) {
      return const TimeOfDay(hour: 6, minute: 0);
    }
    if (_isViewpoint(cat)) {
      return const TimeOfDay(hour: 16, minute: 30);
    }
    return const TimeOfDay(hour: 9, minute: 0);
  }

  String getWeekdayRecommendation({String? category}) {
    final cat = category?.toLowerCase() ?? '';

    if (_isTempleOrMuseum(cat)) {
      return 'Tuesdays and Wednesdays are least crowded for museums and temples';
    }
    if (_isBeach(cat)) {
      return 'Weekday mornings are ideal for a peaceful beach visit';
    }
    if (_isRestaurant(cat)) {
      return 'Mondays and Tuesdays tend to have shorter waits at restaurants';
    }
    if (_isMarket(cat)) {
      return 'Weekday mornings offer the freshest selection with fewer crowds';
    }
    if (_isPark(cat)) {
      return 'Parks are most peaceful on weekday mornings';
    }
    return 'Weekdays generally have fewer visitors than weekends';
  }

  Map<int, CrowdLevel> getHourlyCrowdLevels(
    String placeId, {
    String? category,
    Map<String, dynamic>? openingHours,
    DateTime? date,
  }) {
    final baseDate = date ?? DateTime.now();
    final levels = <int, CrowdLevel>{};
    for (var hour = 6; hour <= 22; hour++) {
      final time =
          DateTime(baseDate.year, baseDate.month, baseDate.day, hour);
      levels[hour] = estimateCrowdLevel(
        placeId,
        time,
        category: category,
        openingHours: openingHours,
      );
    }
    return levels;
  }

  bool _isTempleOrMuseum(String cat) =>
      cat.contains('temple') ||
      cat.contains('museum') ||
      cat.contains('place_of_worship') ||
      cat.contains('hindu_temple');

  bool _isRestaurant(String cat) =>
      cat.contains('restaurant') ||
      cat.contains('food') ||
      cat.contains('cafe');

  bool _isBeach(String cat) => cat.contains('beach');

  bool _isMarket(String cat) =>
      cat.contains('market') || cat.contains('shopping');

  bool _isPark(String cat) =>
      cat.contains('park') || cat.contains('garden');

  bool _isViewpoint(String cat) => cat.contains('viewpoint');

  bool _checkIfOpen(Map<String, dynamic> openingHours, DateTime time) {
    final periods = openingHours['periods'] as List?;
    if (periods == null || periods.isEmpty) return true;

    final weekday = time.weekday % 7;

    for (final period in periods) {
      final open = period['open'] as Map?;
      if (open == null) continue;
      final day = open['day'] as int?;
      if (day == weekday) return true;
    }
    return false;
  }
}

final predictiveServiceProvider = Provider<PredictiveService>((ref) {
  return PredictiveService();
});
