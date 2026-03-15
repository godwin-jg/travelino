import 'package:flutter_riverpod/flutter_riverpod.dart';

enum DiscoveryMode { tourist, local, all }

class HiddenGemService {
  static const _chainKeywords = [
    'mcdonald',
    'starbucks',
    'subway',
    'kfc',
    'burger king',
    'domino',
    'pizza hut',
    'dunkin',
    'wendy\'s',
    'taco bell',
    'chipotle',
    'marriott',
    'hilton',
    'hyatt',
    'holiday inn',
    'ibis',
    'novotel',
    'accor',
    'best western',
  ];

  List<Map<String, dynamic>> filterPlaces(
    List<Map<String, dynamic>> places,
    DiscoveryMode mode,
  ) {
    switch (mode) {
      case DiscoveryMode.tourist:
        return places.where((p) => _getReviewCount(p) > 500).toList();
      case DiscoveryMode.local:
        return places
            .where((p) =>
                _getReviewCount(p) < 200 && (_getRating(p) ?? 0) >= 4.0)
            .toList();
      case DiscoveryMode.all:
        return List.from(places);
    }
  }

  bool isHiddenGem(Map<String, dynamic> place) {
    final reviewCount = _getReviewCount(place);
    final rating = _getRating(place);
    if (rating == null || rating < 4.0) return false;
    if (reviewCount >= 200) return false;
    if (_isLikelyChain(place)) return false;
    return true;
  }

  double calculateGemScore(Map<String, dynamic> place) {
    final rating = _getRating(place) ?? 0.0;
    final reviewCount = _getReviewCount(place);
    final ratingFactor = rating / 5.0;
    final obscurityFactor = 1.0 - (reviewCount / 500.0).clamp(0.0, 1.0);
    return (ratingFactor * obscurityFactor).clamp(0.0, 1.0);
  }

  List<Map<String, dynamic>> sortByGemScore(List<Map<String, dynamic>> places) {
    final copy = List<Map<String, dynamic>>.from(places);
    copy.sort((a, b) => calculateGemScore(b).compareTo(calculateGemScore(a)));
    return copy;
  }

  bool _isLikelyChain(Map<String, dynamic> place) {
    final name = (place['name'] as String? ?? '').toLowerCase();
    return _chainKeywords.any((k) => name.contains(k));
  }

  int _getReviewCount(Map<String, dynamic> place) {
    final n = place['user_ratings_total'];
    if (n == null) return 0;
    if (n is int) return n;
    if (n is num) return n.toInt();
    return 0;
  }

  double? _getRating(Map<String, dynamic> place) {
    final r = place['rating'];
    if (r == null) return null;
    if (r is double) return r;
    if (r is num) return r.toDouble();
    return null;
  }
}

final hiddenGemServiceProvider = Provider<HiddenGemService>((ref) {
  return HiddenGemService();
});
