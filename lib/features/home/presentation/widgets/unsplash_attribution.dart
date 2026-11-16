import 'package:flutter/material.dart';
import 'package:travelino/core/services/unsplash_service.dart';
import 'package:url_launcher/url_launcher.dart';

/// "Photo by `photographer` on Unsplash" credit with both parts linked, as
/// the Unsplash API guidelines require wherever an Unsplash photo is shown.
/// Sized for overlaying a photo (light text with a soft shadow by default).
class UnsplashAttribution extends StatelessWidget {
  const UnsplashAttribution({
    super.key,
    required this.photo,
    this.color = Colors.white,
  });

  final UnsplashPhoto photo;
  final Color color;

  static const _shadows = [Shadow(color: Colors.black54, blurRadius: 4)];

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context).textTheme.labelSmall?.copyWith(
          fontSize: 10,
          color: color.withValues(alpha: 0.85),
          shadows: _shadows,
        );
    final link = base?.copyWith(
      fontWeight: FontWeight.w700,
      decoration: TextDecoration.underline,
      decorationColor: color.withValues(alpha: 0.85),
    );

    Widget tappable(String text, String url) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _open(url),
          child: Padding(
            // Enlarges the tap target without changing the visual size.
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              text,
              style: link,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        );

    return Semantics(
      label: photo.attributionText,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Photo by ', style: base),
          Flexible(
            child: tappable(photo.photographerName, photo.photographerUrl),
          ),
          Text(' on ', style: base),
          tappable('Unsplash', photo.unsplashUrl),
        ],
      ),
    );
  }
}
