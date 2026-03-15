class AppConstants {
  AppConstants._();

  static const double defaultSearchRadius = 50000;
  static const int maxRoutesToShow = 3;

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

  static const List<String> vehicleTypes = [
    'car',
    'bike',
    'suv',
    'van',
    'bus',
  ];

  static const List<String> tripStatuses = [
    'draft',
    'planned',
    'active',
    'completed',
  ];
}
