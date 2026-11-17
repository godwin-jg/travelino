import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';
import 'package:url_launcher/url_launcher.dart';

class PlaceDetailSheet extends ConsumerStatefulWidget {
  const PlaceDetailSheet({super.key, required this.place});

  final DiscoveredPlace place;

  @override
  ConsumerState<PlaceDetailSheet> createState() => _PlaceDetailSheetState();
}

class _PlaceDetailSheetState extends ConsumerState<PlaceDetailSheet> {
  Map<String, dynamic>? _details;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadDetails();
  }

  /// What this sheet renders from Place Details: Basic fields plus the
  /// Contact tier (hours, website, phone are one SKU). Rating/reviews come
  /// from the Nearby Search result already in hand, so no Atmosphere fields.
  static const _detailFields =
      '${PlaceFields.withHours},website,formatted_phone_number';

  Future<void> _loadDetails() async {
    // OSM places (description, Wikipedia, Commons photo already in hand) and
    // the user's own stops without a Google id are never looked up on
    // Google: render what is in hand instead of a billed request.
    if (widget.place.isOsm ||
        !PlacesService.isGooglePlaceId(widget.place.placeId)) {
      setState(() {
        _details = const <String, dynamic>{};
        _loading = false;
        _error = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = ref.read(placesServiceProvider);
      final result = await service.getPlaceDetails(
        placeId: widget.place.placeId,
        fields: _detailFields,
      );
      if (mounted) {
        setState(() {
          _details = result;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final maxHeight = MediaQuery.of(context).size.height * 0.85;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHandle(colorScheme),
            Flexible(
              child: _loading
                  ? _buildLoading(colorScheme)
                  : _error != null
                      ? _buildError(theme, colorScheme)
                      : _buildContent(theme, colorScheme),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHandle(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Container(
        width: 40,
        height: 4,
        decoration: BoxDecoration(
          color: colorScheme.outlineVariant.withAlpha(180),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }

  Widget _buildLoading(ColorScheme colorScheme) {
    return SizedBox(
      height: 220,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 32,
              height: 32,
              child: CircularProgressIndicator(strokeWidth: 2.5, color: colorScheme.primary),
            ),
            const SizedBox(height: 12),
            Text(
              'Loading details…',
              style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildError(ThemeData theme, ColorScheme colorScheme) {
    return SizedBox(
      height: 220,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_rounded, size: 40, color: colorScheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text(
                'Couldn\'t load details',
                style: theme.textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              TextButton.icon(
                onPressed: _loadDetails,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Gallery photos (max 4) as canonical URLs, so they reuse the cached
  /// Discover card download and the Landmark Q&A header (each distinct URL
  /// would be a separately billed Place Photo request). An OSM place shows
  /// its Commons photo (free) and is never sent to Place Photo.
  List<String> _photoUrls() {
    final place = widget.place;
    final direct = place.imageUrl;
    if (direct != null && direct.isNotEmpty) return [direct];
    final d = _details ?? const <String, dynamic>{};
    final placesService = ref.read(placesServiceProvider);
    final photos = (d['photos'] as List?)?.whereType<Map>() ?? const <Map>[];
    final photoUrls = photos
        .map((p) => p['photo_reference'])
        .whereType<String>()
        .take(4)
        .map((photoRef) => placesService.getPlacePhotoUrl(
              photoReference: photoRef,
              maxWidth: PlacePhotoUrls.small,
            ))
        .toList();
    if (photoUrls.isEmpty && place.photoReference != null) {
      photoUrls.add(placesService.getPlacePhotoUrl(
        photoReference: place.photoReference!,
        maxWidth: PlacePhotoUrls.small,
      ));
    }
    return photoUrls;
  }

  /// Opening hours from Details, else whatever the place already carries
  /// (e.g. an existing stop's stored weekday text).
  Map<String, dynamic>? _openingHours() {
    final fromDetails = _details?['opening_hours'];
    if (fromDetails is Map) {
      return fromDetails.map((k, v) => MapEntry(k.toString(), v));
    }
    final inHand = widget.place.openingHoursText;
    if (inHand != null && inHand.isNotEmpty) {
      return {'weekday_text': inHand};
    }
    return null;
  }

  Widget _buildContent(ThemeData theme, ColorScheme colorScheme) {
    final place = widget.place;
    final d = _details!;
    final photoUrls = _photoUrls();

    final address = d['formatted_address'] as String?;
    final openingHours = _openingHours();
    final website = d['website'] as String?;
    final phone = d['formatted_phone_number'] as String?;
    // A plain Maps URL (free) unless Details gave the place's own Maps link.
    final mapsUrl = d['url'] as String? ??
        OsmLinks.googleMapsUri(lat: place.lat, lng: place.lng).toString();
    final credit = place.photoCredit;
    final description = place.description;

    final bottomPadding = MediaQuery.of(context).padding.bottom + 16;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 8, 20, bottomPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeader(theme, colorScheme, place),
          const SizedBox(height: 16),
          if (photoUrls.isNotEmpty) ...[
            _buildPhotoGallery(theme, colorScheme, photoUrls),
            if (credit != null)
              Padding(
                padding: const EdgeInsets.only(left: 4, top: 4),
                child: PhotoCreditLabel(credit: credit, maxLines: 2),
              ),
            const SizedBox(height: 16),
          ],
          if (description != null && description.isNotEmpty) ...[
            Text(
              _capitalized(description),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurface,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (address != null && address.isNotEmpty)
            _infoRow(theme, colorScheme, Icons.location_on_outlined, address, maxLines: 2),
          if (openingHours != null) ...[
            const SizedBox(height: 10),
            _buildOpeningHours(theme, colorScheme, openingHours),
          ],
          if (website != null && website.isNotEmpty) ...[
            const SizedBox(height: 10),
            _linkRow(theme, colorScheme, Icons.language_rounded, 'Website', website),
          ],
          if (phone != null && phone.isNotEmpty) ...[
            const SizedBox(height: 10),
            _linkRow(theme, colorScheme, Icons.phone_outlined, 'Call', 'tel:$phone'),
          ],
          const SizedBox(height: 16),
          _buildActionRow(theme, colorScheme, place.name, mapsUrl),
          // Shows OSM-derived data: ODbL credit.
          if (place.isOsm)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: OsmAttribution(),
            ),
        ],
      ),
    );
  }

  /// Wikidata descriptions are lower-case ("palace in Mysore, India").
  static String _capitalized(String text) =>
      text.isEmpty ? text : '${text[0].toUpperCase()}${text.substring(1)}';

  Widget _buildHeader(ThemeData theme, ColorScheme colorScheme, DiscoveredPlace place) {
    final localName = place.localName;
    final kindLabel = place.isOsm ? OsmCategories.kindLabel(place.kind) : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    place.name,
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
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
                ],
              ),
            ),
            if (place.isMustVisit)
              Container(
                margin: const EdgeInsets.only(left: 8, top: 2),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: colorScheme.tertiaryContainer.withAlpha(200),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'MUST VISIT',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: colorScheme.onTertiaryContainer,
                    fontSize: 10,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 6,
          children: [
            if (place.category != null)
              Chip(
                label: Text(kindLabel == null
                    ? place.displayCategory
                    : '$kindLabel · ${place.displayCategory}'),
                avatar: Icon(Icons.category_rounded, size: 14, color: colorScheme.primary),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            if (place.rating != null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.star_rounded, size: 16, color: colorScheme.tertiary),
                  const SizedBox(width: 2),
                  Text(
                    place.rating!.toStringAsFixed(1),
                    style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  if (place.userRatingsTotal != null) ...[
                    const SizedBox(width: 4),
                    Text(
                      '(${place.userRatingsTotal} reviews)',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant.withAlpha(180),
                      ),
                    ),
                  ],
                ],
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '${place.distanceFromRouteKm.toStringAsFixed(1)} km from route',
          style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _buildPhotoGallery(ThemeData theme, ColorScheme colorScheme, List<String> urls) {
    return SizedBox(
      height: 200,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        itemCount: urls.length,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: (context, index) {
          return SizedBox(
            width: 280,
            child: Hero(
              tag: index == 0 ? 'place_photo_${widget.place.placeId}' : 'photo_${widget.place.placeId}_$index',
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: CachedNetworkImage(
                imageUrl: urls[index],
                fit: BoxFit.cover,
                // Width only: both would squash the photo to 560x400.
                memCacheWidth: 560,
                placeholder: (_, __) => Container(
                  color: colorScheme.surfaceContainerHighest,
                  child: Center(
                    child: SizedBox(
                      width: 28,
                      height: 28,
                      child: CircularProgressIndicator(strokeWidth: 2, color: colorScheme.primary),
                    ),
                  ),
                ),
                errorWidget: (_, __, ___) => Container(
                  color: colorScheme.surfaceContainerHighest,
                  child: Icon(Icons.image_not_supported_rounded, size: 36, color: colorScheme.onSurfaceVariant),
                ),
              ),
            ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildOpeningHours(ThemeData theme, ColorScheme colorScheme, Map<String, dynamic> hours) {
    final openNow = hours['open_now'] as bool?;
    final weekdayText = hours['weekday_text'] as List?;
    String line1 = openNow != null ? (openNow ? 'Open now' : 'Closed') : '';
    String? line2;
    if (weekdayText != null && weekdayText.isNotEmpty) {
      final first = weekdayText.first.toString().trim();
      if (first.isNotEmpty) line2 = first;
    }
    final text = line2 != null ? (line1.isEmpty ? line2 : '$line1 · $line2') : (line1.isEmpty ? 'Hours not listed' : line1);
    return _infoRow(theme, colorScheme, Icons.schedule_rounded, text, maxLines: 2);
  }

  Widget _infoRow(ThemeData theme, ColorScheme colorScheme, IconData icon, String text, {int maxLines = 1}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: colorScheme.onSurfaceVariant),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  Widget _linkRow(ThemeData theme, ColorScheme colorScheme, IconData icon, String label, String url) {
    return InkWell(
      onTap: () => _openUrl(url),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(icon, size: 18, color: colorScheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Icon(Icons.open_in_new_rounded, size: 16, color: colorScheme.primary),
          ],
        ),
      ),
    );
  }

  Widget _buildActionRow(ThemeData theme, ColorScheme colorScheme, String placeName, String? mapsUrl) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          onPressed: () => _openDetails(),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          icon: const Icon(Icons.auto_awesome_rounded, size: 18),
          label: const Text('Details'),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                // An OSM place links its own article; others search for it.
                onPressed: () {
                  final article =
                      OsmLinks.wikipediaUri(widget.place.wikipedia);
                  if (article != null) {
                    _openUrl(article.toString());
                  } else {
                    _openWikipedia(placeName);
                  }
                },
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.menu_book_outlined, size: 18),
                label: const Text('Wikipedia'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: mapsUrl != null && mapsUrl.isNotEmpty
                    ? () => _openUrl(mapsUrl)
                    : null,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.map_rounded, size: 18),
                label: const Text('Google Maps'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  void _openDetails() {
    final place = widget.place;
    // Same URLs the gallery already downloaded — Landmark Q&A only shows the
    // first one as a small header thumbnail.
    final photoUrls = _photoUrls();

    final now = DateTime.now();
    final stop = Stop(
      id: place.placeId,
      tripId: '',
      // Google ids and `osm:` ids are real place ids (PlacesService never
      // sends the latter to Google); local stop keys are not.
      placeId: place.isOsm || PlacesService.isGooglePlaceId(place.placeId)
          ? place.placeId
          : null,
      name: place.name,
      lat: place.lat,
      lng: place.lng,
      category: place.category,
      entryFee: 0,
      vibeTags: const [],
      isHiddenGem: false,
      isSelected: false,
      orderIndex: 0,
      reviewCount: place.userRatingsTotal,
      averageRating: place.rating,
      openingHours: _openingHours(),
      photoUrls: photoUrls,
      createdAt: now,
      updatedAt: now,
    );

    Navigator.of(context).pop();
    context.push('/landmark-qa', extra: {'stop': stop});
  }

  Future<void> _openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri != null) {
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
              const SnackBar(content: Text('Could not open the link.')),
            );
          }
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('An error occurred while opening the link.')),
            );
          }
        }
      }
    }
  }

  Future<void> _openWikipedia(String placeName) async {
    final uri = Uri.https('en.wikipedia.org', '/w/index.php', {'search': placeName});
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
            const SnackBar(content: Text('Could not open Wikipedia.')),
          );
        }
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('An error occurred while opening Wikipedia.')),
          );
        }
      }
    }
  }
}
