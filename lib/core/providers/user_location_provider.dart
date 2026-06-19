import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/location_service.dart';

/// Live stream of the user's position. Backed by a single Geolocator
/// subscription — all features (map, meal notifications, replan, emergency
/// stops) share this one provider instead of each spinning up their own
/// subscription and fighting for the GPS.
///
/// The stream emits on every 10-metre movement (the LocationService
/// default) and Riverpod keeps the subscription alive for as long as at
/// least one consumer is listening. When the last consumer disappears,
/// the provider is disposed and the GPS stream closes cleanly.
final userPositionStreamProvider = StreamProvider<Position>((ref) {
  final service = ref.watch(locationServiceProvider);
  return service.getLocationStream();
});

/// Convenience view over [userPositionStreamProvider] that exposes the
/// current position as a [LatLng] for map callers, or null while loading /
/// on error. Most UI code wants this shape rather than the raw Position.
final userLocationProvider = Provider<LatLng?>((ref) {
  final positionAsync = ref.watch(userPositionStreamProvider);
  return positionAsync.whenOrNull(
    data: (position) => LatLng(position.latitude, position.longitude),
  );
});

/// Checks if location permission has been granted, distinct from whether GPS has locked yet.
final locationPermissionProvider = FutureProvider<bool>((ref) async {
  final service = ref.watch(locationServiceProvider);
  return service.checkLocationPermission();
});
