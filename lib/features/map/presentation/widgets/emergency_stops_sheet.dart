import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/theme/app_theme.dart';

/// Emergency type descriptor.
class _EmergencyCategory {
  const _EmergencyCategory({
    required this.id,
    required this.label,
    required this.icon,
    required this.color,
    required this.placesTypes,
  });

  final String id;
  final String label;
  final IconData icon;
  final Color color;

  /// Places API (New) `includedTypes` values to search.
  final List<String> placesTypes;
}

const _categories = [
  _EmergencyCategory(
    id: 'fuel',
    label: 'Fuel',
    icon: Icons.local_gas_station_rounded,
    color: Color(0xFFE65100),
    placesTypes: ['gas_station', 'electric_vehicle_charging_station'],
  ),
  _EmergencyCategory(
    id: 'hospital',
    label: 'Hospital',
    icon: Icons.local_hospital_rounded,
    color: Color(0xFFB71C1C),
    placesTypes: ['hospital', 'medical_lab', 'doctor'],
  ),
  _EmergencyCategory(
    id: 'mechanic',
    label: 'Mechanic',
    icon: Icons.build_rounded,
    color: Color(0xFF1A237E),
    placesTypes: ['car_repair', 'auto_parts_store'],
  ),
  _EmergencyCategory(
    id: 'pharmacy',
    label: 'Pharmacy',
    icon: Icons.medication_rounded,
    color: Color(0xFF1B5E20),
    placesTypes: ['pharmacy', 'drugstore'],
  ),
];

/// Provider that fetches emergency places for a given category near a location.
final _emergencyPlacesProvider = FutureProvider.autoDispose
    .family<List<_EmergencyPlace>, ({double lat, double lng, String categoryId})>(
        (ref, args) async {
  final cat = _categories.firstWhere((c) => c.id == args.categoryId);
  final places = ref.watch(placesServiceProvider);
  final locationService = ref.watch(locationServiceProvider);

  final results = await places.searchNearby(
    lat: args.lat,
    lng: args.lng,
    radius: 10000, // 10 km
    types: cat.placesTypes,
  );

  return results.map((p) {
    final geom = p['geometry'] as Map<String, dynamic>?;
    final loc = geom?['location'] as Map<String, dynamic>?;
    final lat = (loc?['lat'] as num?)?.toDouble() ?? args.lat;
    final lng = (loc?['lng'] as num?)?.toDouble() ?? args.lng;
    final distKm = locationService.calculateDistance(
      args.lat, args.lng, lat, lng,
    );
    return _EmergencyPlace(
      placeId: p['place_id'] as String? ?? '',
      name: p['name'] as String? ?? 'Unknown',
      lat: lat,
      lng: lng,
      distanceKm: distKm,
      raw: p,
    );
  }).toList()
    ..sort((a, b) => a.distanceKm.compareTo(b.distanceKm));
});

class _EmergencyPlace {
  const _EmergencyPlace({
    required this.placeId,
    required this.name,
    required this.lat,
    required this.lng,
    required this.distanceKm,
    required this.raw,
  });

  final String placeId;
  final String name;
  final double lat;
  final double lng;
  final double distanceKm;
  final Map<String, dynamic> raw;
}

/// Full-screen bottom sheet that lets the user quickly find the nearest
/// emergency service: fuel, hospital, mechanic, or pharmacy.
///
/// [userLat] / [userLng] are the current GPS coordinates, used as the
/// search centre AND for distance calculation.
///
/// [onAddPlace] lets the caller add a found place as a trip stop, using
/// the same flow as the normal nearby-places sheet.
class EmergencyStopsSheet extends ConsumerStatefulWidget {
  const EmergencyStopsSheet({
    super.key,
    required this.userLat,
    required this.userLng,
    required this.onAddPlace,
    required this.onClose,
  });

  final double userLat;
  final double userLng;
  final void Function(Map<String, dynamic> place) onAddPlace;
  final VoidCallback onClose;

  @override
  ConsumerState<EmergencyStopsSheet> createState() =>
      _EmergencyStopsSheetState();
}

class _EmergencyStopsSheetState extends ConsumerState<EmergencyStopsSheet> {
  String _selectedCategoryId = 'fuel';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final selectedCat =
        _categories.firstWhere((c) => c.id == _selectedCategoryId);

    final placesAsync = ref.watch(_emergencyPlacesProvider((
      lat: widget.userLat,
      lng: widget.userLng,
      categoryId: _selectedCategoryId,
    )));

    return SafeArea(
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.max,
          children: [
            // Handle + header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 0),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: colorScheme.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: widget.onClose,
                    style: IconButton.styleFrom(
                      foregroundColor: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFB71C1C).withAlpha(20),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.sos_rounded,
                      color: Color(0xFFB71C1C),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Emergency Stops',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'Nearest services from your location',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Category chips
            SizedBox(
              height: 52,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: _categories.length,
                separatorBuilder: (context, i) => const SizedBox(width: 8),
                itemBuilder: (context, i) {
                  final cat = _categories[i];
                  final isSelected = cat.id == _selectedCategoryId;
                  return ChoiceChip(
                    selected: isSelected,
                    onSelected: (_) =>
                        setState(() => _selectedCategoryId = cat.id),
                    avatar: Icon(
                      cat.icon,
                      size: 16,
                      color: isSelected ? Colors.white : cat.color,
                    ),
                    label: Text(cat.label),
                    selectedColor: cat.color,
                    labelStyle: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: isSelected ? Colors.white : colorScheme.onSurface,
                    ),
                    side: BorderSide(
                      color: isSelected
                          ? cat.color
                          : colorScheme.outlineVariant,
                    ),
                    backgroundColor: colorScheme.surface,
                    showCheckmark: false,
                  );
                },
              ),
            ),

            const SizedBox(height: 12),
            const Divider(height: 1),

            // Results list
            Expanded(
              child: placesAsync.when(
                data: (places) {
                  if (places.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              selectedCat.icon,
                              size: 48,
                              color: colorScheme.outlineVariant,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'No ${selectedCat.label} found nearby',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  return ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                    itemCount: places.length,
                    itemBuilder: (context, i) {
                      final place = places[i];
                      return _EmergencyPlaceTile(
                        place: place,
                        categoryColor: selectedCat.color,
                        categoryIcon: selectedCat.icon,
                        onNavigate: () => _navigateTo(place),
                        onAdd: () {
                          widget.onAddPlace(place.raw);
                          widget.onClose();
                        },
                      );
                    },
                  );
                },
                loading: () => Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 32,
                        height: 32,
                        child: CircularProgressIndicator(
                          color: selectedCat.color,
                          strokeWidth: 3,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Finding nearest ${selectedCat.label.toLowerCase()}…',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                error: (e, _) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.wifi_off_rounded, size: 40),
                        const SizedBox(height: 12),
                        Text(
                          'Could not load results',
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 8),
                        FilledButton.tonal(
                          onPressed: () => ref.invalidate(
                            _emergencyPlacesProvider((
                              lat: widget.userLat,
                              lng: widget.userLng,
                              categoryId: _selectedCategoryId,
                            )),
                          ),
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _navigateTo(_EmergencyPlace place) async {
    final uri = Uri.https('www.google.com', '/maps/dir/', {
      'api': '1',
      'destination': '${place.lat},${place.lng}',
      'travelmode': 'driving',
    });
    bool launched = false;
    try {
      launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Ignored, will try fallback below
    }
    
    if (!launched) {
      try {
        final launchedFallback = await launchUrl(uri, mode: LaunchMode.platformDefault);
        if (!launchedFallback && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not open Google Maps')),
          );
        }
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not open Google Maps')),
          );
        }
      }
    }
  }
}

class _EmergencyPlaceTile extends StatelessWidget {
  const _EmergencyPlaceTile({
    required this.place,
    required this.categoryColor,
    required this.categoryIcon,
    required this.onNavigate,
    required this.onAdd,
  });

  final _EmergencyPlace place;
  final Color categoryColor;
  final IconData categoryIcon;
  final VoidCallback onNavigate;
  final VoidCallback onAdd;

  String _formatDist(double km) {
    if (km < 1) return '${(km * 1000).round()} m';
    if (km < 10) return '${km.toStringAsFixed(1)} km';
    return '${km.round()} km';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final rating = place.raw['rating'];
    final isOpenNow =
        (place.raw['opening_hours'] as Map?)?['open_now'] as bool?;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Material(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Icon badge
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: categoryColor.withAlpha(20),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(categoryIcon, size: 20, color: categoryColor),
              ),
              const SizedBox(width: 12),

              // Name + meta
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      place.name,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(
                          Icons.straighten_rounded,
                          size: 12,
                          color: colorScheme.primary,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          _formatDist(place.distanceKm),
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: colorScheme.primary,
                          ),
                        ),
                        if (rating != null) ...[
                          const SizedBox(width: 8),
                          Icon(Icons.star_rounded,
                              size: 12, color: AppTheme.limeGreen),
                          const SizedBox(width: 2),
                          Text(
                            rating.toStringAsFixed(1),
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if (isOpenNow != null) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: isOpenNow
                                  ? Colors.green.withAlpha(25)
                                  : Colors.red.withAlpha(25),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              isOpenNow ? 'Open' : 'Closed',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: isOpenNow ? Colors.green : Colors.red,
                                fontWeight: FontWeight.w700,
                                fontSize: 10,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: onNavigate,
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              side: BorderSide(color: categoryColor),
                              foregroundColor: categoryColor,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              textStyle: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            icon: const Icon(Icons.navigation_rounded, size: 14),
                            label: const Text('Navigate'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: onAdd,
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              backgroundColor: categoryColor,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              textStyle: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            icon: const Icon(Icons.add_rounded, size: 14),
                            label: const Text('Add to Route'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
