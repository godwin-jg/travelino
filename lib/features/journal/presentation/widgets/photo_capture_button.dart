import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:travelino/features/journal/presentation/providers/journal_providers.dart';

class PhotoCaptureButton extends ConsumerStatefulWidget {
  const PhotoCaptureButton({
    super.key,
    required this.tripId,
    this.stopId,
  });

  final String tripId;
  final String? stopId;

  @override
  ConsumerState<PhotoCaptureButton> createState() =>
      _PhotoCaptureButtonState();
}

class _PhotoCaptureButtonState extends ConsumerState<PhotoCaptureButton> {
  bool _uploading = false;

  Future<void> _capturePhoto() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt),
              title: const Text('Take Photo'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('Choose from Gallery'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );

    if (source == null) return;

    final picker = ImagePicker();
    final image = await picker.pickImage(
      source: source,
      maxWidth: 1920,
      maxHeight: 1920,
      imageQuality: 85,
    );

    if (image == null) return;

    setState(() => _uploading = true);

    try {
      final bytes = await image.readAsBytes();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final fileName = 'photo_$timestamp.jpg';

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Photo added to journal'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }

      await ref.read(journalNotifierProvider.notifier).addPhotoEntry(
            tripId: widget.tripId,
            bytes: bytes,
            fileName: fileName,
            stopId: widget.stopId,
          );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to upload photo: $e'),
            behavior: SnackBarBehavior.floating,
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return FilledButton.tonalIcon(
      onPressed: _uploading ? null : _capturePhoto,
      icon: _uploading
          ? SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: theme.colorScheme.onSecondaryContainer,
              ),
            )
          : const Icon(Icons.camera_alt, size: 18),
      label: Text(_uploading ? 'Uploading...' : 'Take Photo'),
    );
  }
}
