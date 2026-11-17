import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:travelino/core/services/app_image_cache.dart';
import 'package:travelino/shared/widgets/osm_attribution.dart';

/// Opens a full-screen, swipeable photo viewer for a single stop.
Future<void> showStopPhotoGallery(
  BuildContext context, {
  required String title,
  required List<String> imageUrls,
}) {
  if (imageUrls.isEmpty) return Future.value();
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black,
    builder: (_) => _StopPhotoGallery(title: title, imageUrls: imageUrls),
  );
}

class _StopPhotoGallery extends StatefulWidget {
  const _StopPhotoGallery({required this.title, required this.imageUrls});

  final String title;
  final List<String> imageUrls;

  @override
  State<_StopPhotoGallery> createState() => _StopPhotoGalleryState();
}

class _StopPhotoGalleryState extends State<_StopPhotoGallery> {
  final _controller = PageController();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.imageUrls.length;
    // A Wikimedia Commons photo (a stop made from an OSM place) shows its
    // licence credit, linking to the file page.
    final credit = PhotoCreditLabel.forImageUrl(
      widget.imageUrls[_index.clamp(0, count - 1)],
      onPhoto: true,
    );
    return Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: Stack(
        children: [
          // Swipeable, pinch-zoomable photos.
          PageView.builder(
            controller: _controller,
            itemCount: count,
            onPageChanged: (i) => setState(() => _index = i),
            itemBuilder: (context, i) => InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: Center(
                child: CachedNetworkImage(
                  // Stored URLs may be legacy (keyed, other widths): the
                  // canonical form shares the cached download.
                  imageUrl: PlacePhotoUrls.canonicalize(widget.imageUrls[i]),
                  fit: BoxFit.contain,
                  placeholder: (_, __) => const Center(
                    child: CircularProgressIndicator(color: Colors.white24),
                  ),
                  errorWidget: (_, __, ___) => const Icon(
                    Icons.broken_image_outlined,
                    color: Colors.white38,
                    size: 48,
                  ),
                ),
              ),
            ),
          ),
          // Top gradient + title + close.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Container(
              padding: EdgeInsets.only(
                top: MediaQuery.of(context).padding.top + 4,
                left: 8,
                right: 8,
                bottom: 12,
              ),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.6),
                    Colors.transparent,
                  ],
                ),
              ),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  if (count > 1)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Text(
                        '${_index + 1}/$count',
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (credit != null)
            Positioned(
              left: 12,
              bottom: MediaQuery.of(context).padding.bottom +
                  (count > 1 ? 40 : 20),
              child: credit,
            ),
          // Page dots.
          if (count > 1)
            Positioned(
              bottom: MediaQuery.of(context).padding.bottom + 20,
              left: 0,
              right: 0,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < count; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: i == _index ? 18 : 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: i == _index ? Colors.white : Colors.white38,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
