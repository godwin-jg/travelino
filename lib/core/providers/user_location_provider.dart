import 'dart:async';

import 'package:flutter/widgets.dart';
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
/// the provider is disposed and the GPS stream closes cleanly. Anything that
/// watches it must therefore be autoDispose too, or GPS never turns off.
///
/// If the stream couldn't start or ended (location services off, permission
/// denied), it restarts by itself when the user comes back to the app (e.g.
/// from system settings) or switches location services back on.
final userPositionStreamProvider =
    StreamProvider.autoDispose<Position>((ref) {
  final service = ref.watch(locationServiceProvider);

  // True once the stream ended or its last event was an error (permission
  // denied, location services switched off mid-trip).
  var broken = false;
  var disposed = false;
  ref.onDispose(() => disposed = true);
  // Restart only once location actually works again, so a restart never
  // re-prompts for a permission the user just denied.
  Future<void> restartIfBroken() async {
    if (!broken) return;
    if (await service.checkLocationPermission() && !disposed) {
      ref.invalidateSelf();
    }
  }

  final lifecycle = AppLifecycleListener(onResume: restartIfBroken);
  ref.onDispose(lifecycle.dispose);

  StreamSubscription<ServiceStatus>? serviceSub;
  try {
    serviceSub = Geolocator.getServiceStatusStream().listen(
      (status) {
        if (status == ServiceStatus.enabled) restartIfBroken();
      },
      onError: (Object _) {},
    );
  } catch (_) {
    // Not supported on this platform; resume still restarts the stream.
  }
  ref.onDispose(() => serviceSub?.cancel());

  Stream<Position> track() async* {
    try {
      yield* service.getLocationStream().transform(
            StreamTransformer<Position, Position>.fromHandlers(
              handleData: (position, sink) {
                broken = false;
                sink.add(position);
              },
              handleError: (error, stackTrace, sink) {
                broken = true;
                sink.addError(error, stackTrace);
              },
            ),
          );
    } finally {
      broken = true;
    }
  }

  return track();
});

/// Convenience view over [userPositionStreamProvider] that exposes the
/// current position as a [LatLng] for map callers, or null while loading /
/// on error. Most UI code wants this shape rather than the raw Position.
final userLocationProvider = Provider.autoDispose<LatLng?>((ref) {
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
