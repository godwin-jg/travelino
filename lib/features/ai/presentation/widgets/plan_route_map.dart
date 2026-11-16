import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/ui/ui.dart';

/// A geo point on the plan, used to render markers on the preview map.
class PlanMapPoint {
  const PlanMapPoint({
    required this.lat,
    required this.lng,
    this.isHiddenGem = false,
  });

  final double lat;
  final double lng;
  final bool isHiddenGem;
}

/// A compact, non-interactive map preview of a plan's stops. Fits all points
/// in view and forwards taps to [onTap] (typically: open the full map screen).
///
/// Gestures are disabled so it sits cleanly inside a scroll view; the whole
/// surface is a tap target. Renders nothing when there are no points.
class PlanRouteMap extends StatefulWidget {
  const PlanRouteMap({
    super.key,
    required this.points,
    this.onTap,
    this.height = 160,
  });

  final List<PlanMapPoint> points;
  final VoidCallback? onTap;
  final double height;

  @override
  State<PlanRouteMap> createState() => _PlanRouteMapState();
}

class _PlanRouteMapState extends State<PlanRouteMap> {
  // Nullable (not a Completer) because the GoogleMap leaves the tree when
  // the points become empty and a fresh one is created when they return.
  GoogleMapController? _controller;
  int _fitGeneration = 0;

  @override
  void didUpdateWidget(covariant PlanRouteMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.points.isEmpty) {
      // The map is removed from the tree; its controller dies with it.
      _controller = null;
      return;
    }
    if (!_samePoints(oldWidget.points, widget.points)) _fit();
  }

  static bool _samePoints(List<PlanMapPoint> a, List<PlanMapPoint> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].lat != b[i].lat || a[i].lng != b[i].lng) return false;
    }
    return true;
  }

  LatLngBounds _bounds() {
    var minLat = widget.points.first.lat;
    var maxLat = widget.points.first.lat;
    var minLng = widget.points.first.lng;
    var maxLng = widget.points.first.lng;
    for (final p in widget.points) {
      minLat = p.lat < minLat ? p.lat : minLat;
      maxLat = p.lat > maxLat ? p.lat : maxLat;
      minLng = p.lng < minLng ? p.lng : minLng;
      maxLng = p.lng > maxLng ? p.lng : maxLng;
    }
    // Pad degenerate (single-point) bounds so the camera doesn't over-zoom.
    if ((maxLat - minLat).abs() < 0.01) {
      minLat -= 0.01;
      maxLat += 0.01;
    }
    if ((maxLng - minLng).abs() < 0.01) {
      minLng -= 0.01;
      maxLng += 0.01;
    }
    return LatLngBounds(
      southwest: LatLng(minLat, minLng),
      northeast: LatLng(maxLat, maxLng),
    );
  }

  Set<Marker> _markers() {
    final markers = <Marker>{};
    for (var i = 0; i < widget.points.length; i++) {
      final p = widget.points[i];
      markers.add(
        Marker(
          markerId: MarkerId('plan_pt_$i'),
          position: LatLng(p.lat, p.lng),
          icon: BitmapDescriptor.defaultMarkerWithHue(
            p.isHiddenGem
                ? BitmapDescriptor.hueViolet
                : BitmapDescriptor.hueRed,
          ),
        ),
      );
    }
    return markers;
  }

  /// Frames all current points. Called when the map is created and whenever
  /// the parent passes a different set of points (e.g. after a replan).
  Future<void> _fit() async {
    final controller = _controller;
    if (controller == null) return;
    final generation = ++_fitGeneration;
    // A short delay lets the map lay out before we fit bounds, avoiding a
    // "padding too large" no-op on first frame.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (!mounted ||
        generation != _fitGeneration ||
        !identical(controller, _controller) ||
        widget.points.isEmpty) {
      return;
    }
    try {
      await controller.moveCamera(CameraUpdate.newLatLngBounds(_bounds(), 40));
    } catch (e) {
      // The map can be torn down between the check and the call.
      debugPrint('[PlanRouteMap] fit failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.points.isEmpty) return const SizedBox.shrink();
    final colorScheme = Theme.of(context).colorScheme;
    final liteMode = Platform.isAndroid;

    return ClipRRect(
      borderRadius: AppRadii.brLg,
      child: SizedBox(
        height: widget.height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            GoogleMap(
              initialCameraPosition: CameraPosition(
                target: LatLng(
                  widget.points.first.lat,
                  widget.points.first.lng,
                ),
                zoom: 11,
              ),
              markers: _markers(),
              liteModeEnabled: liteMode,
              zoomControlsEnabled: false,
              myLocationButtonEnabled: false,
              compassEnabled: false,
              mapToolbarEnabled: false,
              // Disable all gestures so the preview never steals scroll.
              zoomGesturesEnabled: false,
              scrollGesturesEnabled: false,
              tiltGesturesEnabled: false,
              rotateGesturesEnabled: false,
              onMapCreated: (c) {
                _controller = c;
                _fit();
              },
            ),
            // Full-surface tap target.
            Positioned.fill(
              child: Material(
                color: Colors.transparent,
                child: InkWell(onTap: widget.onTap),
              ),
            ),
            // "Open map" affordance — only when there's somewhere to go.
            if (widget.onTap != null)
              Positioned(
              right: 10,
              bottom: 10,
              child: IgnorePointer(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: colorScheme.surface.withValues(alpha: 0.92),
                    borderRadius: AppRadii.brPill,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.12),
                        blurRadius: 6,
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.map_rounded,
                          size: 14, color: colorScheme.primary),
                      const SizedBox(width: 5),
                      Text(
                        'Open map',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
