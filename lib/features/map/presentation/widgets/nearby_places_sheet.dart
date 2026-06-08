import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/map/data/hidden_gem_service.dart';
import 'package:travelino/features/map/presentation/providers/discovery_providers.dart';

class NearbyPlacesSheet extends ConsumerStatefulWidget {
  const NearbyPlacesSheet({
    super.key,
    required this.lat,
    required this.lng,
    required this.onAddPlace,
    required this.userLat,
    required this.userLng,
    this.onClose,
  });

  final double lat;
  final double lng;
  final void Function(Map<String, dynamic> place) onAddPlace;
  final double userLat;
  final double userLng;
  final VoidCallback? onClose;

  @override
  ConsumerState<NearbyPlacesSheet> createState() => _NearbyPlacesSheetState();
}

class _NearbyPlacesSheetState extends ConsumerState<NearbyPlacesSheet> {
  String? _selectedCategory;
  final Set<String> _excludedCategories = {};
  final ValueNotifier<bool> _showScrollToTop = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _showScrollToTop.dispose();
    super.dispose();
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

    final query = (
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
                    return ListView.builder(
                      controller: scrollController,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: places.length,
                      itemBuilder: (context, index) {
                        final place = places[index];
                        final isHiddenGem = hiddenGemService.isHiddenGem(place);
                        final reviewCount = (place['user_ratings_total'] as num?)?.toInt() ?? 0;
                        final isPopular = reviewCount > 500;
                        final gemScore = hiddenGemService.calculateGemScore(place);
                        return _NearbyPlaceItem(
                          place: place,
                          placesService: ref.read(placesServiceProvider),
                          onAdd: () => widget.onAddPlace(place),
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
    this.isHiddenGem = false,
    this.isPopular = false,
    this.gemScore = 0.0,
  });

  final Map<String, dynamic> place;
  final PlacesService placesService;
  final VoidCallback onAdd;
  final bool isHiddenGem;
  final bool isPopular;
  final double gemScore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final name = place['name'] as String? ?? 'Unknown';
    final rating = (place['rating'] as num?)?.toDouble();
    final vicinity = place['vicinity'] as String? ?? '';
    final photos = place['photos'] as List?;

    String? photoUrl;
    if (photos != null && photos.isNotEmpty) {
      final ref = photos.first['photo_reference'] as String?;
      if (ref != null) {
        photoUrl = placesService.getPlacePhotoUrl(
            photoReference: ref, maxWidth: 100);
      }
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Card(
          margin: const EdgeInsets.symmetric(vertical: 4),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: ListTile(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 56,
            height: 56,
            child: photoUrl != null
                ? CachedNetworkImage(
                    imageUrl: photoUrl,
                    fit: BoxFit.cover,
                    placeholder: (context, url) => Container(
                        color: colorScheme.surfaceContainerHighest),
                    errorWidget: (context, url, error) => Container(
                      color: colorScheme.surfaceContainerHighest,
                      child: const Icon(Icons.image, size: 24),
                    ),
                  )
                : Container(
                    color: colorScheme.surfaceContainerHighest,
                    child: const Icon(Icons.place, size: 24),
                  ),
          ),
        ),
        title: Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyMedium
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (rating != null)
              Row(
                children: [
                  Icon(Icons.star_rounded,
                      size: 14, color: Colors.amber.shade700),
                  const SizedBox(width: 2),
                  Text(rating.toStringAsFixed(1),
                      style: theme.textTheme.bodySmall),
                ],
              ),
            if (vicinity.isNotEmpty)
              Text(
                vicinity,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant),
              ),
          ],
        ),
        trailing: IconButton.filled(
          onPressed: onAdd,
          icon: const Icon(Icons.add, size: 20),
          style: IconButton.styleFrom(
            backgroundColor: colorScheme.primaryContainer,
            foregroundColor: colorScheme.onPrimaryContainer,
            minimumSize: const Size(36, 36),
          ),
        ),
      ),
        ),
        if (isHiddenGem)
          Positioned(
            top: 8,
            right: 52,
            child: Material(
              color: colorScheme.tertiaryContainer,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.diamond, size: 14, color: colorScheme.onTertiaryContainer),
                    if (gemScore > 0.5) ...[
                      const SizedBox(width: 2),
                      Text(
                        (gemScore * 100).round().toString(),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onTertiaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        if (isPopular && !isHiddenGem)
          Positioned(
            top: 8,
            right: 52,
            child: Material(
              color: colorScheme.secondaryContainer,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.groups, size: 14, color: colorScheme.onSecondaryContainer),
                    const SizedBox(width: 2),
                    Text(
                      'Popular',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSecondaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
