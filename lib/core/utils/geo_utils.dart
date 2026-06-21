import 'dart:math';

/// Great-circle distance in km between two coordinates. Mirrors the haversine
/// used by the AI plan pipeline so manual and AI plans estimate distances the
/// same way.
double haversineKm(double lat1, double lng1, double lat2, double lng2) {
  const r = 6371.0;
  final dLat = (lat2 - lat1) * pi / 180;
  final dLng = (lng2 - lng1) * pi / 180;
  final sinLat = sin(dLat / 2);
  final sinLng = sin(dLng / 2);
  final a = sinLat * sinLat +
      cos(lat1 * pi / 180) * cos(lat2 * pi / 180) * sinLng * sinLng;
  return r * 2 * atan2(sqrt(a), sqrt(1 - a));
}

/// Rough driving minutes for a leg of [km], using a dense-city vs open-road
/// speed split (same heuristic as the AI plan's drive-gap filler).
int driveMinutes(double km) {
  final speed = km < 8 ? 25.0 : 45.0; // km/h
  return max(5, (km / speed * 60).round());
}
