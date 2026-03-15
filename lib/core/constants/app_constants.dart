class AppConstants {
  AppConstants._();

  static const double defaultSearchRadius = 50000;

  static const List<String> categories = [
    'temple',
    'mountain',
    'beach',
    'waterfall',
    'museum',
    'restaurant',
    'cafe',
    'hotel',
    'petrol_station',
    'ev_station',
    'parking',
    'viewpoint',
    'park',
    'market',
    'other',
  ];

  /// Maps AI timeline event types to DB-allowed stop categories.
  static String mapCategoryForDb(String? type) {
    if (type == null || type.isEmpty) return 'other';
    const mapping = {
      'attraction': 'viewpoint',
      'viewpoint': 'viewpoint',
      'hidden_gem': 'other',
      'photo_op': 'viewpoint',
      'hotel': 'hotel',
      'museum': 'museum',
      'temple': 'temple',
      'restaurant': 'restaurant',
      'park': 'park',
      'beach': 'beach',
      'mountain': 'mountain',
      'waterfall': 'waterfall',
      'market': 'market',
    };
    return mapping[type] ?? 'other';
  }

  static const List<String> vehicleTypes = [
    'car',
    'bike',
    'suv',
    'van',
    'bus',
  ];
}
