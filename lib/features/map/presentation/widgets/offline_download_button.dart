import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/offline_cache_service.dart';

class OfflineDownloadButton extends ConsumerStatefulWidget {
  const OfflineDownloadButton({
    super.key,
    required this.tripId,
  });

  final String tripId;

  @override
  ConsumerState<OfflineDownloadButton> createState() =>
      _OfflineDownloadButtonState();
}

class _OfflineDownloadButtonState extends ConsumerState<OfflineDownloadButton>
    with SingleTickerProviderStateMixin {
  _DownloadState _state = _DownloadState.idle;
  double _progress = 0.0;
  late AnimationController _checkController;
  late Animation<double> _checkAnimation;

  @override
  void initState() {
    super.initState();
    _checkController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _checkAnimation =
        CurvedAnimation(parent: _checkController, curve: Curves.easeOut);
  }

  @override
  void dispose() {
    _checkController.dispose();
    super.dispose();
  }

  bool _isCached() {
    return ref.read(offlineCacheServiceProvider).isOfflineCached(widget.tripId);
  }

  Future<void> _startDownload() async {
    final cacheService = ref.read(offlineCacheServiceProvider);

    if (_isCached()) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Re-download?'),
          content: const Text(
              'This trip is already saved offline. Download again to get the latest data?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Download'),
            ),
          ],
        ),
      );
      if (confirm != true) return;
    }

    setState(() {
      _state = _DownloadState.downloading;
      _progress = 0.0;
    });

    try {
      await cacheService.downloadTripForOffline(
        widget.tripId,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (mounted) {
        setState(() => _state = _DownloadState.done);
        _checkController.forward(from: 0);
        Future.delayed(const Duration(seconds: 2), () {
          if (mounted) setState(() => _state = _DownloadState.idle);
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _state = _DownloadState.idle);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Download failed: ${e.toString()}'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cached = _isCached();

    return switch (_state) {
      _DownloadState.downloading => SizedBox(
          width: 40,
          height: 40,
          child: Stack(
            alignment: Alignment.center,
            children: [
              CircularProgressIndicator(
                value: _progress > 0 ? _progress : null,
                strokeWidth: 3,
                color: theme.colorScheme.primary,
              ),
              Text(
                '${(_progress * 100).toInt()}%',
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  fontSize: 9,
                ),
              ),
            ],
          ),
        ),
      _DownloadState.done => ScaleTransition(
          scale: _checkAnimation,
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.check_rounded,
              color: theme.colorScheme.primary,
              size: 22,
            ),
          ),
        ),
      _DownloadState.idle => IconButton.filledTonal(
          onPressed: _startDownload,
          tooltip: cached ? 'Downloaded for offline' : 'Download for offline',
          icon: Icon(
            cached
                ? Icons.download_done_rounded
                : Icons.download_for_offline_rounded,
            size: 22,
          ),
        ),
    };
  }
}

enum _DownloadState { idle, downloading, done }
