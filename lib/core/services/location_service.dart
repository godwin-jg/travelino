import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

class LocationService {
  /// One-shot fix. Never waits longer than [timeLimit] for a fresh fix (in a
  /// tunnel or basement there may be none): on timeout it falls back to the
  /// last known position, and only throws if there is none.
  Future<Position> getCurrentLocation({
    Duration timeLimit = const Duration(seconds: 10),
  }) async {
    final hasPermission = await checkLocationPermission();
    if (!hasPermission) {
      final granted = await requestLocationPermission();
      if (!granted) {
        throw LocationServiceException('Location permission denied');
      }
    }

    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: timeLimit,
        ),
      );
    } on TimeoutException {
      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null) return lastKnown;
      rethrow;
    }
  }

  Stream<Position> getLocationStream({
    int distanceFilter = 10,
  }) async* {
    // The stream must be self-sufficient: callers (map, navigation, meal
    // reminders) just listen and expect a fix to arrive. If permission hasn't
    // been granted yet we request it here. If it still can't run (services
    // off, permission denied) fail loudly instead of completing empty, so
    // listeners see an error rather than "Waiting for GPS fix…" forever.
    if (!await checkLocationPermission()) {
      if (!await requestLocationPermission()) {
        throw LocationServiceException(
          await Geolocator.isLocationServiceEnabled()
              ? 'Location permission denied'
              : 'Location services are disabled',
        );
      }
    }

    // Immediately yield last known position so listeners get *something*
    // instantly without waiting for a 10-meter movement or a fresh fix.
    try {
      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null) {
        yield lastKnown;
      }
    } catch (_) {}

    // Try for a fresh high-accuracy fix, but never let a slow/timed-out fix
    // abort the whole stream — fall through to the continuous stream below.
    try {
      final current = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 8),
        ),
      );
      yield current;
    } catch (_) {}

    yield* Geolocator.getPositionStream(
      locationSettings: LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilter,
      ),
    );
  }

  double calculateDistance(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const earthRadiusKm = 6371.0;
    final dLat = _degreesToRadians(lat2 - lat1);
    final dLng = _degreesToRadians(lng2 - lng1);

    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(_degreesToRadians(lat1)) *
            cos(_degreesToRadians(lat2)) *
            sin(dLng / 2) *
            sin(dLng / 2);
    final c = 2 * atan2(sqrt(a), sqrt(1 - a));

    return earthRadiusKm * c;
  }

  Future<bool> checkLocationPermission() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) return false;

    final permission = await Geolocator.checkPermission();
    return permission == LocationPermission.whileInUse ||
        permission == LocationPermission.always;
  }

  /// True when location can't be obtained no matter how long we wait — either
  /// the device's location services are off, or the user permanently denied
  /// the permission. The UI uses this to show an actionable "enable location"
  /// prompt instead of an endless "waiting for GPS fix…".
  Future<bool> isLocationBlocked() async {
    if (!await Geolocator.isLocationServiceEnabled()) return true;
    final permission = await Geolocator.checkPermission();
    return permission == LocationPermission.deniedForever;
  }

  /// Opens the OS app-settings page so the user can grant location access
  /// after a permanent denial. Returns false if it couldn't be opened.
  Future<bool> openAppSettings() => Geolocator.openAppSettings();

  Future<bool> requestLocationPermission() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) return false;

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.deniedForever) {
      return false;
    }

    return permission == LocationPermission.whileInUse ||
        permission == LocationPermission.always;
  }

  double _degreesToRadians(double degrees) => degrees * pi / 180;
}

class LocationServiceException implements Exception {
  LocationServiceException(this.message);
  final String message;

  @override
  String toString() => 'LocationServiceException: $message';
}

final locationServiceProvider = Provider<LocationService>((ref) {
  return LocationService();
});
