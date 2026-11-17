import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/services/analytics.dart';
import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/explore/presentation/providers/explore_providers.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/photo_credit.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';

/// Opens the place detail sheet for a tapped Explore card. This replaces the
/// old "tap a place → immediately build a road trip" behaviour: browsing users
/// expect to see the place first and *then* choose what to do with it
/// (navigate, plan a day around it, or add it to a trip).
Future<void> showPlaceDetailSheet(
  BuildContext context,
  Map<String, dynamic> place,
) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => PlaceDetailSheet(place: place),
  );
}

class PlaceDetailSheet extends ConsumerWidget {
  const PlaceDetailSheet({super.key, required this.place});

  final Map<String, dynamic> place;

  ({double? lat, double? lng}) get _location {
    final geometry = place['geometry'] as Map<String, dynamic>?;
    final location = geometry?['location'] as Map<String, dynamic>?;
    return (
      lat: (location?['lat'] as num?)?.toDouble(),
      lng: (location?['lng'] as num?)?.toDouble(),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final placesService = ref.watch(placesServiceProvider);

    final name = place['name'] as String? ?? 'Unknown';
    // Places sends whole-number ratings (e.g. 5) as ints.
    final rating = (place['rating'] as num?)?.toDouble();
    final ratingsTotal = (place['user_ratings_total'] as num?)?.toInt();
    final photos = place['photos'] as List<dynamic>?;
    final types = (place['types'] as List<dynamic>? ?? const []).cast<String>();
    final address =
        place['vicinity'] as String? ?? place['formatted_address'] as String?;
    final openNow =
        (place['opening_hours'] as Map<String, dynamic>?)?['open_now'] as bool?;
    // An entry from the OSM places table: its own category, names,
    // description, Wikipedia article and Commons photo (no Google fetch).
    final isOsm = OsmPlaceMaps.isOsm(place);
    final category =
        isOsm ? OsmPlaceMaps.displayLabel(place) : _inferDisplayCategory(types);
    final localName = isOsm ? OsmPlaceMaps.localName(place) : null;
    final description = isOsm ? OsmPlaceMaps.description(place) : null;
    final wikipedia =
        isOsm ? OsmLinks.wikipediaUri(OsmPlaceMaps.wikipedia(place)) : null;

    String? photoUrl = isOsm ? OsmPlaceMaps.imageUrl(place) : null;
    final PhotoCredit? credit =
        photoUrl == null ? null : OsmPlaceMaps.imageCredit(place);
    if (photoUrl == null && photos != null && photos.isNotEmpty) {
      final photoRef =
          (photos.first as Map<String, dynamic>)['photo_reference'];
      if (photoRef is String && photoRef.isNotEmpty) {
        // Key-less, so it is also safe to store on a stop. The same
        // canonical URL as the Explore card, so it is already cached.
        photoUrl = placesService.getPlacePhotoUrl(
          photoReference: photoRef,
          maxWidth: PlacePhotoUrls.large,
        );
      }
    }

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.78,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Drag handle
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: colorScheme.onSurfaceVariant.withAlpha(100),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Hero photo
                  ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: photoUrl != null
                          ? CachedNetworkImage(
                              imageUrl: photoUrl,
                              fit: BoxFit.cover,
                              placeholder: (_, _) => ColoredBox(
                                color: colorScheme.surfaceContainerHighest,
                              ),
                              errorWidget: (_, __, ___) => Container(
                                color: colorScheme.surfaceContainerHighest,
                                child: Icon(
                                  Icons.landscape_rounded,
                                  color: colorScheme.onSurfaceVariant
                                      .withAlpha(80),
                                ),
                              ),
                            )
                          : Container(
                              color: colorScheme.surfaceContainerHighest,
                              child: Icon(
                                Icons.landscape_rounded,
                                color:
                                    colorScheme.onSurfaceVariant.withAlpha(80),
                              ),
                            ),
                    ),
                  ),
                  if (credit != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: PhotoCreditLabel(credit: credit, maxLines: 2),
                    ),
                  SizedBox(height: credit != null ? 8 : 16),
                  // Name
                  Text(
                    name,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  // The local-language name under the English one.
                  if (localName != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        localName,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  // Rating · category · open-now
                  Wrap(
                    spacing: 12,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (rating != null)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.star_rounded,
                              size: 18,
                              color: AppTheme.terracotta,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              rating.toStringAsFixed(1),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (ratingsTotal != null) ...[
                              const SizedBox(width: 3),
                              Text(
                                '(${_compactCount(ratingsTotal)})',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ],
                        ),
                      if (category != null)
                        _Pill(
                          label: category,
                          color: colorScheme.primary,
                          background:
                              colorScheme.primaryContainer.withAlpha(80),
                        ),
                      if (openNow != null)
                        _Pill(
                          label: openNow ? 'Open now' : 'Closed',
                          color: openNow
                              ? const Color(0xFF2E7D32)
                              : colorScheme.error,
                          background: (openNow
                                  ? const Color(0xFF2E7D32)
                                  : colorScheme.error)
                              .withAlpha(28),
                        ),
                    ],
                  ),
                  if (description != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      '${description[0].toUpperCase()}'
                      '${description.substring(1)}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        height: 1.4,
                      ),
                    ),
                  ],
                  if (address != null) ...[
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.place_outlined,
                          size: 16,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            address,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (isOsm) ...[
                    const SizedBox(height: 8),
                    if (wikipedia != null)
                      _LinkRow(
                        icon: Icons.menu_book_outlined,
                        label: 'Read on Wikipedia',
                        url: wikipedia.toString(),
                      ),
                    if (_location.lat != null && _location.lng != null)
                      _LinkRow(
                        icon: Icons.map_outlined,
                        label: 'Open in Google Maps',
                        url: OsmLinks.googleMapsUri(
                          lat: _location.lat!,
                          lng: _location.lng!,
                        ).toString(),
                      ),
                    // Shows OSM-derived data: ODbL credit.
                    const OsmAttribution(
                      alignment: Alignment.centerLeft,
                      padding: EdgeInsets.symmetric(vertical: 8),
                    ),
                  ],
                ],
              ),
            ),
          ),
          // Primary actions — Details, Directions, and More
          Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              16,
              20,
              MediaQuery.of(context).padding.bottom + 16,
            ),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _openDetails(
                      context,
                      name: name,
                      category: category,
                      rating: rating,
                      ratingsTotal: ratingsTotal,
                      photoUrl: photoUrl,
                    ),
                    icon: const Icon(Icons.menu_book_rounded, size: 20),
                    label: const Text('Details'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      side: BorderSide(
                        color: theme.colorScheme.outlineVariant,
                      ),
                      textStyle: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => _openDirections(context, name),
                    icon: const Icon(Icons.directions_rounded, size: 20),
                    label: const Text('Directions'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      textStyle: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert),
                  tooltip: 'More actions',
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  onSelected: (val) {
                    if (val == 'plan') _planDayHere(context, name);
                    if (val == 'add') {
                      _showAddToTrip(
                        context,
                        ref,
                        name: name,
                        category: category,
                        rating: rating,
                        ratingsTotal: ratingsTotal,
                        photoUrl: photoUrl,
                      );
                    }
                  },
                  itemBuilder: (ctx) => [
                    const PopupMenuItem(
                      value: 'add',
                      child: Row(
                        children: [
                          Icon(Icons.add_location_alt_outlined, size: 20),
                          SizedBox(width: 12),
                          Text('Add to a trip'),
                        ],
                      ),
                    ),
                    const PopupMenuItem(
                      value: 'plan',
                      child: Row(
                        children: [
                          Icon(Icons.auto_awesome_rounded, size: 20),
                          SizedBox(width: 12),
                          Text('Plan a day here'),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Actions
  // -------------------------------------------------------------------------

  Future<void> _openDirections(BuildContext context, String name) async {
    final loc = _location;
    final destination = (loc.lat != null && loc.lng != null)
        ? '${loc.lat},${loc.lng}'
        : name;
    // Omit origin so Google Maps routes from the user's current location.
    final uri = Uri.https('www.google.com', '/maps/dir/', {
      'api': '1',
      'destination': destination,
      'travelmode': 'driving',
    });
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final launched =
        await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not open Google Maps')),
      );
      return;
    }
    if (navigator.canPop()) navigator.pop();
  }

  void _openDetails(
    BuildContext context, {
    required String name,
    required String? category,
    required double? rating,
    required int? ratingsTotal,
    required String? photoUrl,
  }) {
    final loc = _location;
    final now = DateTime.now();
    final stop = Stop(
      id: place['place_id'] as String? ?? '',
      tripId: '',
      placeId: place['place_id'] as String?,
      name: name,
      lat: loc.lat ?? 0.0,
      lng: loc.lng ?? 0.0,
      category: _stopCategory(place, category),
      entryFee: 0,
      vibeTags: const [],
      isHiddenGem: false,
      isSelected: false,
      orderIndex: 0,
      reviewCount: ratingsTotal,
      averageRating: rating,
      photoUrls: photoUrl != null ? [photoUrl] : const [],
      createdAt: now,
      updatedAt: now,
    );
    final router = GoRouter.of(context);
    Navigator.of(context).pop();
    router.push('/landmark-qa', extra: {'stop': stop});
  }

  void _planDayHere(BuildContext context, String name) {
    final loc = _location;
    if (loc.lat == null || loc.lng == null) return;
    final teaser = PlanTeaser(
      title: 'A day around $name',
      emoji: '✨',
      summary: 'A hand-picked day of the best spots around $name.',
      vibeTags: const [],
      durationDays: 1,
      cityName: name,
      cityLat: loc.lat!,
      cityLng: loc.lng!,
      vibeCategory: 'culture',
      currency: currencyForCountry(null),
    );
    // Capture the router before popping — using the sheet's own context for
    // navigation after it's been popped looks up a deactivated widget.
    final router = GoRouter.of(context);
    Navigator.of(context).pop();
    router.push('/plans/teaser', extra: teaser);
  }

  Future<void> _showAddToTrip(
    BuildContext context,
    WidgetRef ref, {
    required String name,
    required String? category,
    required double? rating,
    required int? ratingsTotal,
    required String? photoUrl,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _AddToTripSheet(
        place: place,
        name: name,
        category: category,
        rating: rating,
        ratingsTotal: ratingsTotal,
        photoUrl: photoUrl,
        location: _location,
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Helpers
  // -------------------------------------------------------------------------

  static String _compactCount(int n) {
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
    return n.toString();
  }

  /// A `stops.category` the database accepts: an OSM entry's own category,
  /// else the display label ('Temple', 'Heritage', ...) mapped onto the
  /// stop categories. (The lower-cased label alone, e.g. 'heritage', fails
  /// the stops category check.)
  static String? _stopCategory(Map<String, dynamic> place, String? label) {
    if (OsmPlaceMaps.isOsm(place)) return OsmPlaceMaps.stopCategory(place);
    switch (label) {
      case null:
        return null;
      case 'Temple':
        return 'temple';
      case 'Museum':
        return 'museum';
      case 'Park':
        return 'park';
      case 'Food':
        return 'restaurant';
      case 'Nature':
      case 'Attraction':
        return 'viewpoint';
      default:
        return 'other';
    }
  }

  static String? _inferDisplayCategory(List<String> types) {
    if (types.any((t) => t.contains('temple') || t == 'place_of_worship')) {
      return 'Temple';
    }
    if (types.contains('museum') || types.contains('art_gallery')) {
      return 'Museum';
    }
    if (types.contains('park') || types.contains('national_park')) {
      return 'Park';
    }
    if (types.any(
      (t) => t.contains('landmark') || t == 'monument' || t == 'castle',
    )) {
      return 'Heritage';
    }
    if (types.any(
      (t) => t == 'beach' || t == 'scenic_spot' || t.contains('nature'),
    )) {
      return 'Nature';
    }
    if (types.contains('restaurant') || types.contains('cafe')) {
      return 'Food';
    }
    if (types.contains('tourist_attraction')) return 'Attraction';
    return null;
  }
}

// ---------------------------------------------------------------------------
// Add-to-trip picker
// ---------------------------------------------------------------------------

class _AddToTripSheet extends ConsumerStatefulWidget {
  const _AddToTripSheet({
    required this.place,
    required this.name,
    required this.category,
    required this.rating,
    required this.ratingsTotal,
    required this.photoUrl,
    required this.location,
  });

  final Map<String, dynamic> place;
  final String name;
  final String? category;
  final double? rating;
  final int? ratingsTotal;
  final String? photoUrl;
  final ({double? lat, double? lng}) location;

  @override
  ConsumerState<_AddToTripSheet> createState() => _AddToTripSheetState();
}

class _AddToTripSheetState extends ConsumerState<_AddToTripSheet> {
  String? _busyTripId;

  Future<void> _addToTrip(Trip trip) async {
    final loc = widget.location;
    if (loc.lat == null || loc.lng == null) return;
    setState(() => _busyTripId = trip.id);

    final repo = ref.read(stopRepositoryProvider);
    // Captured up front: the stop list must refresh even if the sheet is
    // dismissed while the write runs, and `ref` is unusable once unmounted.
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      final existing = await repo.getStopsForTrip(trip.id);
      final nextOrder = existing.isEmpty
          ? 0
          : existing.map((s) => s.orderIndex).reduce(math.max) + 1;
      final now = DateTime.now();
      await repo.addStop(
        Stop(
          id: '',
          tripId: trip.id,
          placeId: widget.place['place_id'] as String?,
          name: widget.name,
          lat: loc.lat!,
          lng: loc.lng!,
          category: PlaceDetailSheet._stopCategory(widget.place, widget.category),
          entryFee: 0,
          vibeTags: const [],
          isHiddenGem: false,
          isSelected: true,
          orderIndex: nextOrder,
          reviewCount: widget.ratingsTotal,
          averageRating: widget.rating,
          photoUrls: widget.photoUrl != null ? [widget.photoUrl!] : const [],
          createdAt: now,
          updatedAt: now,
        ),
      );
      Analytics.placeAdded(
        tripId: trip.id,
        source: 'explore',
        placeName: widget.name,
        category: PlaceDetailSheet._stopCategory(widget.place, widget.category),
      );
      container.invalidate(tripStopsProvider(trip.id));
      if (!mounted) return;
      navigator.pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Added ${widget.name} to ${trip.title ?? trip.endLocationName}',
          ),
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _busyTripId = null);
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not add to trip. Try again.')),
      );
    }
  }

  void _newTripHere() {
    final loc = widget.location;
    final searchLoc = ref.read(exploreSearchLocationProvider);
    final gps = ref.read(userLocationProvider);
    final startLat = searchLoc?.lat ?? gps?.latitude;
    final startLng = searchLoc?.lng ?? gps?.longitude;
    final startName = searchLoc?.label ?? 'Current Location';

    // Capture the router before popping both sheets — the context is
    // deactivated once popped and can't be used for navigation.
    final router = GoRouter.of(context);
    final navigator = Navigator.of(context);
    navigator.pop(); // add-to-trip sheet
    navigator.pop(); // detail sheet
    router.push('/trip/create', extra: {
      'startName': startName,
      if (startLat != null) 'startLat': startLat,
      if (startLng != null) 'startLng': startLng,
      'endName': widget.name,
      if (loc.lat != null) 'endLat': loc.lat,
      if (loc.lng != null) 'endLng': loc.lng,
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final tripsAsync = ref.watch(recentTripsProvider);
    final uid = ref.watch(currentUserProvider.select((u) => u?.id));

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.6,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: colorScheme.onSurfaceVariant.withAlpha(100),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
            child: Row(
              children: [
                Text(
                  'Add to a trip',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
          // New trip option
          ListTile(
            leading: CircleAvatar(
              backgroundColor: colorScheme.primaryContainer,
              child: Icon(Icons.add_rounded, color: colorScheme.primary),
            ),
            title: const Text('New road trip here'),
            subtitle: Text('Start a fresh trip to ${widget.name}'),
            onTap: _newTripHere,
          ),
          const Divider(height: 1),
          Flexible(
            child: tripsAsync.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (_, __) => const Padding(
                padding: EdgeInsets.all(24),
                child: Text('Could not load your trips.'),
              ),
              data: (trips) {
                // Only trips the user owns: the stops INSERT policy is
                // owner-only, so adding to a joined (collaborator) trip
                // would always fail.
                final active = trips
                    .where((t) => t.status != 'completed' && t.userId == uid)
                    .toList();
                if (active.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No existing trips yet — create one above.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  );
                }
                return ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 8),
                  itemCount: active.length,
                  itemBuilder: (context, i) {
                    final trip = active[i];
                    final busy = _busyTripId == trip.id;
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor:
                            colorScheme.surfaceContainerHighest,
                        child: Icon(
                          Icons.luggage_rounded,
                          color: colorScheme.onSurfaceVariant,
                          size: 20,
                        ),
                      ),
                      title: Text(
                        trip.title ?? trip.endLocationName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${trip.startLocationName} → ${trip.endLocationName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.add_rounded),
                      onTap: busy ? null : () => _addToTrip(trip),
                    );
                  },
                );
              },
            ),
          ),
          SizedBox(height: MediaQuery.of(context).padding.bottom + 8),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Small UI pieces
// ---------------------------------------------------------------------------

/// A tappable external link (Wikipedia, Google Maps): plain URLs, no API
/// call.
class _LinkRow extends StatelessWidget {
  const _LinkRow({required this.icon, required this.label, required this.url});

  final IconData icon;
  final String label;
  final String url;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.primary;
    return InkWell(
      onTap: () => openAttributionLink(context, url),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Icon(Icons.open_in_new_rounded, size: 16, color: color),
          ],
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.color,
    required this.background,
  });

  final String label;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
      ),
    );
  }
}
