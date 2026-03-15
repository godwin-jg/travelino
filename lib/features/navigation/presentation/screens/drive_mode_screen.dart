import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/constants/map_styles.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/features/navigation/presentation/providers/navigation_providers.dart';
import 'package:travelino/features/navigation/presentation/widgets/drive_next_stop_card.dart';
import 'package:travelino/features/navigation/presentation/widgets/drive_progress_bar.dart';
import 'package:travelino/features/navigation/presentation/widgets/quick_add_button.dart';
import 'package:travelino/features/navigation/presentation/widgets/reroute_card.dart';

class DriveModeScreen extends ConsumerStatefulWidget {
  const DriveModeScreen({super.key, required this.tripId});

  final String tripId;

  @override
  ConsumerState<DriveModeScreen> createState() => _DriveModeScreenState();
}

class _DriveModeScreenState extends ConsumerState<DriveModeScreen> {
  GoogleMapController? _mapController;
  bool _locationPermissionGranted = false;
  bool _checkingPermission = true;
  Set<Polyline> _polylines = {};

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _checkPermissionAndInit();
  }

  Future<void> _checkPermissionAndInit() async {
    final locationService = ref.read(locationServiceProvider);
    final granted = await locationService.checkLocationPermission();
    if (!mounted) return;
    if (!granted) {
      final requested = await locationService.requestLocationPermission();
      if (!mounted) return;
      setState(() {
        _locationPermissionGranted = requested;
        _checkingPermission = false;
      });
    } else {
      setState(() {
        _locationPermissionGranted = true;
        _checkingPermission = false;
      });
    }

    if (_locationPermissionGranted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(activeTripIdProvider.notifier).state = widget.tripId;
      });
    }
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _mapController?.dispose();
    super.dispose();
  }

  void _updateCamera(Position position) {
    _mapController?.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: LatLng(position.latitude, position.longitude),
          zoom: 16,
          tilt: 45,
          bearing: position.heading,
        ),
      ),
    );
  }

  void _buildRoute(Position position) {
    final nextStop = ref.read(nextStopProvider).valueOrNull;
    if (nextStop == null) return;

    final eta = ref.read(etaProvider).valueOrNull;
    if (eta != null && eta.polylinePoints.isNotEmpty) {
      setState(() {
        _polylines = {
          Polyline(
            polylineId: const PolylineId('nav_route'),
            points: eta.polylinePoints,
            color: const Color(0xFFE8B730),
            width: 5,
            patterns: [],
          ),
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_checkingPermission) {
      return _buildDarkScaffold(
        child: const Center(
          child: CircularProgressIndicator(color: Color(0xFFE8B730)),
        ),
      );
    }

    if (!_locationPermissionGranted) {
      return _buildDarkScaffold(
        child: _buildPermissionDenied(),
      );
    }

    final positionAsync = ref.watch(currentPositionProvider);
    final nextStop = ref.watch(nextStopProvider).valueOrNull;
    final distanceKm = ref.watch(distanceToNextStopProvider);
    final speed = ref.watch(speedProvider);
    final reroute = ref.watch(rerouteProvider);

    ref.listen(currentPositionProvider, (prev, next) {
      next.whenData((pos) {
        _updateCamera(pos);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _buildRoute(pos);
        });
      });
    });

    final isNearStop = distanceKm != null && distanceKm <= 0.5;

    return _buildDarkScaffold(
      child: Stack(
        children: [
          positionAsync.when(
            data: (position) => GoogleMap(
              initialCameraPosition: CameraPosition(
                target: LatLng(position.latitude, position.longitude),
                zoom: 16,
                tilt: 45,
                bearing: position.heading,
              ),
              myLocationEnabled: true,
              myLocationButtonEnabled: false,
              zoomControlsEnabled: false,
              mapToolbarEnabled: false,
              compassEnabled: false,
              style: MapStyles.retroDark,
              polylines: _polylines,
              markers: nextStop != null
                  ? {
                      Marker(
                        markerId: const MarkerId('next_stop'),
                        position: LatLng(nextStop.lat, nextStop.lng),
                        infoWindow: InfoWindow(title: nextStop.name),
                      ),
                    }
                  : {},
              onMapCreated: (controller) {
                _mapController = controller;
              },
            ),
            loading: () => const Center(
              child: CircularProgressIndicator(color: Color(0xFFE8B730)),
            ),
            error: (e, _) => Center(
              child: Text(
                'Location error: $e',
                style: const TextStyle(color: Colors.white70, fontSize: 16),
              ),
            ),
          ),

          Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.center,
                colors: [
                  Colors.black.withValues(alpha: 0.7),
                  Colors.transparent,
                ],
              ),
            ),
            height: 120,
          ),

          Container(
            alignment: Alignment.bottomCenter,
            child: Container(
              height: MediaQuery.of(context).size.height * 0.45,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.95),
                    Colors.black.withValues(alpha: 0.7),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),

          SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  _DriveIconButton(
                    icon: Icons.arrow_back_rounded,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const Spacer(),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: BackdropFilter(
                      filter: ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.15),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.speed_rounded,
                              color: Colors.white70,
                              size: 18,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '${speed.round()} km/h',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.3,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _DriveIconButton(
                    icon: Icons.mic_rounded,
                    onTap: () {
                      HapticFeedback.mediumImpact();
                    },
                  ),
                ],
              ),
            ),
          ),

          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const DriveProgressBar(),
                  const SizedBox(height: 12),
                  const DriveNextStopCard(),
                  const SizedBox(height: 20),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        const QuickAddButton(
                          category: 'gas_station',
                          icon: Icons.local_gas_station_rounded,
                          label: 'Petrol',
                        ),
                        const QuickAddButton(
                          category: 'restaurant',
                          icon: Icons.restaurant_rounded,
                          label: 'Food',
                        ),
                        _ActionButton(
                          label: 'Reroute',
                          icon: Icons.alt_route_rounded,
                          color: const Color(0xFFE27D60),
                          onTap: () => _showRerouteDialog(context, ref),
                        ),
                        if (isNearStop)
                          _ActionButton(
                            label: 'Arrived',
                            icon: Icons.check_circle_rounded,
                            color: const Color(0xFF66BB6A),
                            onTap: () {
                              HapticFeedback.heavyImpact();
                              ref
                                  .read(navigationNotifierProvider.notifier)
                                  .markCurrentStopArrived();
                            },
                          )
                        else
                          _ActionButton(
                            label: 'Skip',
                            icon: Icons.skip_next_rounded,
                            color: Colors.white38,
                            onTap: () {
                              HapticFeedback.mediumImpact();
                              ref
                                  .read(navigationNotifierProvider.notifier)
                                  .skipCurrentStop();
                            },
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),

          if (reroute.suggestion != null && !reroute.dismissed)
            const Positioned(
              left: 0,
              right: 0,
              bottom: 200,
              child: RerouteCard(),
            ),
        ],
      ),
    );
  }

  void _showRerouteDialog(BuildContext context, WidgetRef ref) {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1D17),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Text(
          'Request Reroute',
          style: TextStyle(color: Colors.white),
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            hintText: 'e.g., Road closed, want scenic route...',
            hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.4)),
            filled: true,
            fillColor: Colors.white.withValues(alpha: 0.08),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: Colors.white70)),
          ),
          FilledButton(
            onPressed: () {
              final reason = controller.text.trim();
              Navigator.pop(ctx);
              if (reason.isNotEmpty) {
                ref.read(navigationNotifierProvider.notifier).requestReroute(reason);
              }
            },
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFE27D60),
            ),
            child: const Text('Get Suggestion'),
          ),
        ],
      ),
    );
  }

  Widget _buildDarkScaffold({required Widget child}) {
    return Theme(
      data: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF16150F),
      ),
      child: Scaffold(
        backgroundColor: const Color(0xFF16150F),
        body: child,
      ),
    );
  }

  Widget _buildPermissionDenied() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.location_off_rounded,
              color: Color(0xFFE27D60),
              size: 64,
            ),
            const SizedBox(height: 24),
            const Text(
              'Location Access Required',
              style: TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Drive Mode needs location access to navigate your trip. Please enable it in settings.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70, fontSize: 16),
            ),
            const SizedBox(height: 32),
            FilledButton(
              onPressed: () => Geolocator.openLocationSettings(),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFE8B730),
                padding: const EdgeInsets.symmetric(
                  horizontal: 32,
                  vertical: 16,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: const Text(
                'Open Settings',
                style: TextStyle(
                  color: Color(0xFF1D1B16),
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(height: 16),
            TextButton(
              onPressed: () => _checkPermissionAndInit(),
              child: const Text(
                'Retry',
                style: TextStyle(color: Colors.white70, fontSize: 16),
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text(
                'Go Back',
                style: TextStyle(color: Colors.white70, fontSize: 16),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DriveIconButton extends StatelessWidget {
  const _DriveIconButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: ClipOval(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10),
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.1),
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.15),
              ),
            ),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: onTap,
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              shape: BoxShape.circle,
              border: Border.all(color: color.withValues(alpha: 0.4), width: 2),
              boxShadow: [
                BoxShadow(
                  color: color.withValues(alpha: 0.2),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Icon(icon, color: color, size: 32),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

// Retro dark map style is now in MapStyles.retroDark
