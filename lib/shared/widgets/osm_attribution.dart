import 'package:flutter/material.dart';
import 'package:travelino/shared/models/photo_credit.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens an attribution link (the OSM copyright page, a Commons file page)
/// in the browser; says so when it can't.
Future<void> openAttributionLink(BuildContext context, String url) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final uri = Uri.tryParse(url);
  var opened = false;
  if (uri != null && (uri.scheme == 'https' || uri.scheme == 'http')) {
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
  }
  if (!opened) {
    messenger?.showSnackBar(
      const SnackBar(content: Text('Could not open the link.')),
    );
  }
}

/// "© OpenStreetMap contributors", linking to the OSM copyright page.
///
/// The OSM places table is derived from OpenStreetMap (ODbL), which
/// requires this credit wherever its data is shown: put it under every list
/// or sheet that contains OSM places (`DiscoveredPlace.isOsm`,
/// `OsmPlaceMaps.isOsm`).
class OsmAttribution extends StatelessWidget {
  const OsmAttribution({
    super.key,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    this.alignment = Alignment.center,
    this.color,
  });

  static const text = '© OpenStreetMap contributors';
  static const copyrightUrl = 'https://www.openstreetmap.org/copyright';

  final EdgeInsetsGeometry padding;
  final AlignmentGeometry alignment;

  /// Defaults to the theme's `onSurfaceVariant`.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = color ?? theme.colorScheme.onSurfaceVariant;
    return Align(
      alignment: alignment,
      child: Semantics(
        link: true,
        label: 'Place data $text',
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => openAttributionLink(context, copyrightUrl),
          child: Padding(
            padding: padding,
            child: Text(
              text,
              style: theme.textTheme.labelSmall?.copyWith(
                color: c,
                decoration: TextDecoration.underline,
                decorationColor: c.withValues(alpha: 0.5),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A photo's licence credit, `Photo: <author>, <license> · Wikimedia Commons`;
/// tapping opens the Commons file page. Show it with every OSM place photo
/// large enough to read text on (cards, sheets, galleries).
class PhotoCreditLabel extends StatelessWidget {
  const PhotoCreditLabel({
    super.key,
    required this.credit,
    this.onPhoto = false,
    this.maxLines = 1,
    this.padding,
  });

  /// The credit for a stored photo URL (e.g. a stop's): null unless it is a
  /// Commons image. It links to the file page, which lists author and
  /// licence.
  static PhotoCreditLabel? forImageUrl(String? url, {bool onPhoto = false}) {
    final credit = PhotoCredit.forCommonsImage(url);
    return credit == null
        ? null
        : PhotoCreditLabel(credit: credit, onPhoto: onPhoto);
  }

  final PhotoCredit credit;

  /// Drawn over the photo (light text on a dark pill) rather than below it.
  final bool onPhoto;
  final int maxLines;

  /// Around the text; defaults depend on [onPhoto].
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final link = credit.linkUrl;
    final style = onPhoto
        ? const TextStyle(
            color: Colors.white,
            fontSize: 9.5,
            fontWeight: FontWeight.w600,
            height: 1.2,
          )
        : theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontSize: 10.5,
          );
    Widget label = Text(
      credit.text,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    label = Padding(
      padding: padding ??
          (onPhoto
              ? const EdgeInsets.symmetric(horizontal: 6, vertical: 2)
              : const EdgeInsets.symmetric(vertical: 4)),
      child: label,
    );
    if (onPhoto) {
      label = DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(6),
        ),
        child: label,
      );
    }
    if (link == null) return label;
    return Semantics(
      link: true,
      label: credit.text,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => openAttributionLink(context, link),
        child: label,
      ),
    );
  }
}
