import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/presentation/widgets/place_detail_sheet.dart';
import 'package:travelino/features/map/data/hidden_gem_service.dart';
import 'package:travelino/features/map/presentation/providers/discovery_providers.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';

class NearbyPlacesSheet extends ConsumerStatefulWidget {
  const NearbyPlacesSheet({
    super.key,
    required this.lat,
    required this.lng,
    required this.onAddPlace,
    required this.userLat,
    required this.userLng,
    this.addedPlaceIds = const {},
    this.onClose,
  });

  /// Search centre. Pass a fixed point (not the live GPS fix): a new value
  /// starts a new search and resets the list.
  final double lat;
  final double lng;

  /// Saves the place; resolves to false if it failed (the caller reports the
  /// error), which reverts the row's "Added" state.
  final Future<bool> Function(Map<String, dynamic> place) onAddPlace;
  final double userLat;
  final double userLng;

  /// Place IDs already on the trip — rendered as "Added" so users don't
  /// re-add the same place.
  final Set<String> addedPlaceIds;
  final VoidCallback? onClose;

  @override
  ConsumerState<NearbyPlacesSheet> createState() => _NearbyPlacesSheetState();
}

class _NearbyPlacesSheetState extends ConsumerState<NearbyPlacesSheet> {
  String? _selectedCategory;
  final Set<String> _excludedCategories = {};
  final ValueNotifier<bool> _showScrollToTop = ValueNotifier<bool>(false);

  /// Places added during this session (in addition to [widget.addedPlaceIds]),
  /// so the row flips to "Added" immediately without waiting for a rebuild.
  final Set<String> _sessionAdded = {};

  @override
  void dispose() {
    _showScrollToTop.dispose();
    super.dispose();
  }

  bool _isAdded(String? placeId) =>
      placeId != null &&
      (_sessionAdded.contains(placeId) ||
          widget.addedPlaceIds.contains(placeId));

  Future<void> _handleAdd(Map<String, dynamic> place) async {
    HapticFeedback.mediumImpact();
    final id = place['place_id'] as String?;
    // Optimistic "Added" (also blocks a double tap), reverted on failure.
    if (id != null) setState(() => _sessionAdded.add(id));
    final saved = await widget.onAddPlace(place);
    if (!saved && id != null && mounted) {
      setState(() => _sessionAdded.remove(id));
    }
  }

  /// Builds a [DiscoveredPlace] from a raw Google Places result (or an OSM
  /// entry, see [OsmPlaceMaps]) so the rich [PlaceDetailSheet] (photos,
  /// hours, links) can preview it before adding.
  DiscoveredPlace _toDiscoveredPlace(Map<String, dynamic> place) {
    if (OsmPlaceMaps.isOsm(place)) return OsmPlaceMaps.toDiscoveredPlace(place);
    final loc = (place['geometry'] as Map?)?['location'] as Map?;
    final photos = place['photos'] as List?;
    final photoRef = (photos != null && photos.isNotEmpty)
        ? photos.first['photo_reference'] as String?
        : null;
    final hours = place['opening_hours'] as Map?;
    return DiscoveredPlace(
      placeId: place['place_id'] as String? ?? '',
      name: place['name'] as String? ?? 'Unknown',
      lat: (loc?['lat'] as num?)?.toDouble() ?? 0,
      lng: (loc?['lng'] as num?)?.toDouble() ?? 0,
      category: _categoryForPlace(place),
      rating: (place['rating'] as num?)?.toDouble(),
      userRatingsTotal: (place['user_ratings_total'] as num?)?.toInt(),
      photoReference: photoRef,
      onRouteIndices: const [],
      distanceFromRouteKm: 0,
      openNow: hours?['open_now'] as bool?,
      priceLevel: (place['price_level'] as num?)?.toInt(),
    );
  }

  void _openPreview(Map<String, dynamic> place) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PlaceDetailSheet(place: _toDiscoveredPlace(place)),
    );
  }

  double _distanceKm(Map<String, dynamic> place) {
    final loc = (place['geometry'] as Map?)?['location'] as Map?;
    final lat = (loc?['lat'] as num?)?.toDouble();
    final lng = (loc?['lng'] as num?)?.toDouble();
    if (lat == null || lng == null) return 0;
    const r = 6371.0;
    final dLat = (lat - widget.userLat) * math.pi / 180;
    final dLng = (lng - widget.userLng) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(widget.userLat * math.pi / 180) *
            math.cos(lat * math.pi / 180) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  static const _googleTypeToCategory = <String, String>{
    'place_of_worship': 'temple',
    'hindu_temple': 'temple',
    'natural_feature': 'mountain',
    'museum': 'museum',
    'restaurant': 'restaurant',
    'cafe': 'cafe',
    'lodging': 'hotel',
    'gas_station': 'petrol_station',
    'electric_vehicle_charging_station': 'ev_station',
    'parking': 'parking',
    'point_of_interest': 'viewpoint',
    'park': 'park',
    'store': 'market',
  };

  String? _categoryForPlace(Map<String, dynamic> place) {
    if (OsmPlaceMaps.isOsm(place)) return OsmPlaceMaps.stopCategory(place);
    final types = place['types'] as List?;
    if (types == null) return null;
    for (final t in types) {
      final cat = _googleTypeToCategory[t as String];
      if (cat != null) return cat;
    }
    return null;
  }

  List<Map<String, dynamic>> _applyExclusions(
      List<Map<String, dynamic>> places) {
    if (_excludedCategories.isEmpty || _selectedCategory != null) return places;
    return places
        .where((p) => !_excludedCategories.contains(_categoryForPlace(p)))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final query = nearbyQueryFor(
      lat: widget.lat,
      lng: widget.lng,
      category: _selectedCategory,
    );
    final placesAsync = ref.watch(filteredPlacesProvider(query));
    final hiddenGemService = ref.watch(hiddenGemServiceProvider);

    return DraggableScrollableSheet(
      initialChildSize: 0.45,
      minChildSize: 0.15,
      maxChildSize: 0.85,
      builder: (context, scrollController) {
        return Stack(
          children: [
            NotificationListener<ScrollUpdateNotification>(
              onNotification: (notification) {
                final show = scrollController.offset > 200;
                if (_showScrollToTop.value != show) {
                  _showScrollToTop.value = show;
                }
                return false;
              },
              child: Container(
                decoration: BoxDecoration(
                  color: colorScheme.surface,
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(20)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.15),
                      blurRadius: 20,
                      offset: const Offset(0, -4),
                    ),
                  ],
                ),
                child: Column(
                  children: [
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 6),
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Row(
                  children: [
                    Icon(Icons.explore_outlined,
                        color: colorScheme.primary, size: 22),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Nearby Places',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                    if (widget.onClose != null)
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: widget.onClose,
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                      ),
                  ],
                ),
              ),
              SizedBox(
                height: 40,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: AppConstants.categories.length + 1,
                  separatorBuilder: (context, index) => const SizedBox(width: 6),
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return FilterChip(
                        label: Text(
                          _excludedCategories.isEmpty
                              ? 'All'
                              : 'All (-${_excludedCategories.length})',
                        ),
                        selected: _selectedCategory == null,
                        onSelected: (_) =>
                            setState(() => _selectedCategory = null),
                        visualDensity: VisualDensity.compact,
                      );
                    }
                    final cat = AppConstants.categories[index - 1];
                    final isExcluded = _excludedCategories.contains(cat);
                    return GestureDetector(
                      onLongPress: () {
                        HapticFeedback.mediumImpact();
                        setState(() {
                          if (isExcluded) {
                            _excludedCategories.remove(cat);
                          } else {
                            _excludedCategories.add(cat);
                            if (_selectedCategory == cat) {
                              _selectedCategory = null;
                            }
                          }
                        });
                      },
                      child: FilterChip(
                        label: Text(
                          cat.replaceAll('_', ' '),
                          style: isExcluded
                              ? TextStyle(
                                  decoration: TextDecoration.lineThrough,
                                  color: colorScheme.onSurface
                                      .withValues(alpha: 0.4),
                                )
                              : null,
                        ),
                        avatar: isExcluded
                            ? Icon(Icons.block, size: 16,
                                color: colorScheme.error.withValues(alpha: 0.6))
                            : null,
                        selected: _selectedCategory == cat,
                        onSelected: isExcluded
                            ? null
                            : (_) => setState(() => _selectedCategory = cat),
                        visualDensity: VisualDensity.compact,
                        backgroundColor: isExcluded
                            ? colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.5)
                            : null,
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 4),
              Expanded(
                child: placesAsync.when(
                  data: (rawPlaces) {
                    final places = _applyExclusions(rawPlaces);
                    if (places.isEmpty) {
                      return Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.search_off,
                                size: 48,
                                color: colorScheme.onSurfaceVariant),
                            const SizedBox(height: 8),
                            Text('No places found nearby',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                    color: colorScheme.onSurfaceVariant)),
                          ],
                        ),
                      );
                    }
                    // OSM-derived places need the ODbL credit under the list.
                    final hasOsm = OsmPlaceMaps.containsOsm(places);
                    return ListView.builder(
                      controller: scrollController,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: places.length + (hasOsm ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index == places.length) {
                          return const Padding(
                            padding: EdgeInsets.only(bottom: 16),
                            child: OsmAttribution(),
                          );
                        }
                        final place = places[index];
                        final isHiddenGem = hiddenGemService.isHiddenGem(place);
                        final reviewCount = (place['user_ratings_total'] as num?)?.toInt() ?? 0;
                        final isPopular = reviewCount > 500 ||
                            (OsmPlaceMaps.isOsm(place) &&
                                OsmPlaceMaps.toDiscoveredPlace(place)
                                    .isMustVisit);
                        final gemScore = hiddenGemService.calculateGemScore(place);
                        return _NearbyPlaceItem(
                          place: place,
                          placesService: ref.read(placesServiceProvider),
                          onAdd: () => _handleAdd(place),
                          onTap: () => _openPreview(place),
                          isAdded: _isAdded(place['place_id'] as String?),
                          distanceKm: _distanceKm(place),
                          isHiddenGem: isHiddenGem,
                          isPopular: isPopular,
                          gemScore: gemScore,
                        );
                      },
                    );
                  },
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (e, st) => Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'Failed to load places: $e',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: colorScheme.error),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      Positioned(
        right: 16,
        bottom: 16,
        child: ValueListenableBuilder<bool>(
          valueListenable: _showScrollToTop,
          builder: (context, show, child) {
            return AnimatedOpacity(
              opacity: show ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 200),
              child: IgnorePointer(
                ignoring: !show,
                child: FloatingActionButton.small(
                  onPressed: () {
                    scrollController.animateTo(
                      0,
                      duration: const Duration(milliseconds: 400),
                      curve: Curves.easeOutCubic,
                    );
                  },
                  backgroundColor: colorScheme.primary,
                  foregroundColor: colorScheme.onPrimary,
                  elevation: 4,
                  child: const Icon(Icons.arrow_upward_rounded),
                ),
              ),
            );
          },
        ),
      ),
    ],
  );
},
);
  }
}

class _NearbyPlaceItem extends StatelessWidget {
  const _NearbyPlaceItem({
    required this.place,
    required this.placesService,
    required this.onAdd,
    required this.onTap,
    required this.isAdded,
    required this.distanceKm,
    this.isHiddenGem = false,
    this.isPopular = false,
    this.gemScore = 0.0,
  });

  final Map<String, dynamic> place;
  final PlacesService placesService;
  final VoidCallback onAdd;
  final VoidCallback onTap;
  final bool isAdded;
  final double distanceKm;
  final bool isHiddenGem;
  final bool isPopular;
  final double gemScore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    final name = place['name'] as String? ?? 'Unknown';
    final rating = (place['rating'] as num?)?.toDouble();
    final reviewCount = (place['user_ratings_total'] as num?)?.toInt();
    final isOsm = OsmPlaceMaps.isOsm(place);
    // OSM places have no address: their description stands in for it.
    final vicinity = place['vicinity'] as String? ??
        (isOsm ? OsmPlaceMaps.description(place) : null) ??
        '';
    final localName = isOsm ? OsmPlaceMaps.localName(place) : null;
    final openNow = (place['opening_hours'] as Map?)?['open_now'] as bool?;
    final photos = place['photos'] as List?;

    // An OSM place's Commons photo is used directly (no key, no Google
    // cost) and credited below; otherwise the Google photo, if any.
    String? photoUrl = isOsm ? OsmPlaceMaps.imageUrl(place) : null;
    final credit = photoUrl == null ? null : OsmPlaceMaps.imageCredit(place);
    if (photoUrl == null && photos != null && photos.isNotEmpty) {
      final ref = photos.first['photo_reference'] as String?;
      if (ref != null) {
        photoUrl = placesService.getPlacePhotoUrl(
          photoReference: ref,
          maxWidth: PlacePhotoUrls.large,
        );
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Material(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Hero image with overlaid badges + add button ──
              Stack(
                children: [
                  SizedBox(
                    height: 118,
                    width: double.infinity,
                    child: photoUrl != null
                        ? CachedNetworkImage(
                            imageUrl: photoUrl,
                            fit: BoxFit.cover,
                            memCacheWidth: 600,
                            placeholder: (_, __) =>
                                Container(color: cs.surfaceContainerHighest),
                            errorWidget: (_, __, ___) => Container(
                              color: cs.surfaceContainerHighest,
                              child: Icon(Icons.image_outlined,
                                  size: 28, color: cs.onSurfaceVariant),
                            ),
                          )
                        : Container(
                            color: cs.surfaceContainerHighest,
                            child: Icon(Icons.place_outlined,
                                size: 28, color: cs.onSurfaceVariant),
                          ),
                  ),
                  // Top-left signal badge
                  if (isHiddenGem || isPopular)
                    Positioned(
                      top: 10,
                      left: 10,
                      child: isHiddenGem
                          ? _ImageBadge(
                              icon: Icons.diamond_rounded,
                              label: gemScore > 0.5
                                  ? 'Hidden gem · ${(gemScore * 100).round()}'
                                  : 'Hidden gem',
                              bg: cs.tertiary,
                            )
                          : _ImageBadge(
                              icon: Icons.local_fire_department_rounded,
                              label: 'Popular',
                              bg: cs.secondary,
                            ),
                    ),
                  // Open / closed
                  if (openNow != null)
                    Positioned(
                      bottom: 10,
                      left: 10,
                      child: _ImageBadge(
                        icon: openNow
                            ? Icons.check_circle_rounded
                            : Icons.do_not_disturb_on_rounded,
                        label: openNow ? 'Open now' : 'Closed',
                        bg: openNow
                            ? const Color(0xFF2E7D32)
                            : const Color(0xFFC62828),
                      ),
                    ),
                  // Add / Added button
                  Positioned(
                    bottom: 10,
                    right: 10,
                    child: GestureDetector(
                      onTap: isAdded ? null : onAdd,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        height: 36,
                        alignment: Alignment.center,
                        padding: EdgeInsets.symmetric(
                            horizontal: isAdded ? 12 : 0),
                        constraints: const BoxConstraints(minWidth: 36),
                        decoration: BoxDecoration(
                          color: isAdded
                              ? cs.primary
                              : cs.surface.withValues(alpha: 0.95),
                          borderRadius: BorderRadius.circular(18),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.18),
                              blurRadius: 8,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: isAdded
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.check_rounded,
                                    size: 20,
                                    color: cs.onPrimary,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Added',
                                    style: theme.textTheme.labelMedium?.copyWith(
                                      color: cs.onPrimary,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              )
                            : Icon(
                                Icons.add_rounded,
                                size: 20,
                                color: cs.primary,
                              ),
                      ),
                    ),
                  ),
                ],
              ),
              // ── Content ──
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    if (localName != null) ...[
                      const SizedBox(height: 1),
                      Text(
                        localName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: cs.onSurfaceVariant),
                      ),
                    ],
                    const SizedBox(height: 5),
                    Row(
                      children: [
                        if (rating != null) ...[
                          Icon(Icons.star_rounded,
                              size: 14, color: Colors.amber.shade700),
                          const SizedBox(width: 2),
                          Text(
                            rating.toStringAsFixed(1),
                            style: theme.textTheme.bodySmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          if (reviewCount != null) ...[
                            const SizedBox(width: 3),
                            Text(
                              '($reviewCount)',
                              style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant),
                            ),
                          ],
                          const SizedBox(width: 10),
                        ],
                        if (distanceKm > 0) ...[
                          Icon(Icons.near_me_rounded,
                              size: 12,
                              color: cs.onSurfaceVariant.withAlpha(170)),
                          const SizedBox(width: 3),
                          Text(
                            distanceKm < 1
                                ? '${(distanceKm * 1000).round()} m'
                                : '${distanceKm.toStringAsFixed(1)} km',
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        ],
                      ],
                    ),
                    if (vicinity.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        vicinity,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: cs.onSurfaceVariant),
                      ),
                    ],
                    if (credit != null) PhotoCreditLabel(credit: credit),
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

/// Small pill badge overlaid on a place photo (signal / open-now).
class _ImageBadge extends StatelessWidget {
  const _ImageBadge({
    required this.icon,
    required this.label,
    required this.bg,
  });

  final IconData icon;
  final String label;
  final Color bg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: Colors.white),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}
