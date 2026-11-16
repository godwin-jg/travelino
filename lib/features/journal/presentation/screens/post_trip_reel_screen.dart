import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/rendering.dart';
import 'package:path_provider/path_provider.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:travelino/features/journal/data/journal_ai_reports.dart';
import 'package:travelino/features/journal/presentation/providers/journal_providers.dart';
import 'package:travelino/features/journal/presentation/widgets/report_ai_text.dart';
import 'package:travelino/features/journal/presentation/widgets/trip_story_card.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/shared/models/journal_entry.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/shared/models/trip.dart';

class PostTripReelScreen extends ConsumerStatefulWidget {
  const PostTripReelScreen({
    super.key,
    required this.trip,
  });

  final Trip trip;

  @override
  ConsumerState<PostTripReelScreen> createState() =>
      _PostTripReelScreenState();
}

class _PostTripReelScreenState extends ConsumerState<PostTripReelScreen> {
  final _storyCardKey = GlobalKey();

  /// A requested AI story is being written.
  bool _generatingStory = false;

  String _durationFor(Trip trip) {
    final start = trip.startedAt ?? trip.createdAt;
    final end = trip.completedAt ?? DateTime.now();
    final diff = end.difference(start);
    if (diff.inDays > 0) {
      return '${diff.inDays} days, ${diff.inHours % 24} hours';
    }
    return '${diff.inHours} hours, ${diff.inMinutes % 60} minutes';
  }

  double _totalDistance(List<JournalEntry> entries) {
    if (entries.length < 2) return 0;
    double total = 0;
    for (int i = 1; i < entries.length; i++) {
      final prev = entries[i - 1];
      final curr = entries[i];
      if (prev.lat != null &&
          prev.lng != null &&
          curr.lat != null &&
          curr.lng != null) {
        total += _haversine(prev.lat!, prev.lng!, curr.lat!, curr.lng!);
      }
    }
    return total;
  }

  double _haversine(double lat1, double lng1, double lat2, double lng2) {
    const r = 6371.0;
    final dLat = _toRad(lat2 - lat1);
    final dLng = _toRad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_toRad(lat1)) *
            math.cos(_toRad(lat2)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  double _toRad(double deg) => deg * math.pi / 180;

  Future<void> _shareStory(
    Trip trip,
    String narrative, {
    required double spent,
  }) async {
    final dateFormat = DateFormat('MMM d, yyyy');
    final text = StringBuffer()
      ..writeln('${trip.title ?? "My Trip"} — Travel Story')
      ..writeln()
      ..writeln('${trip.startLocationName} -> ${trip.endLocationName}')
      ..writeln(
          '${dateFormat.format(trip.startedAt ?? trip.createdAt)} – ${dateFormat.format(trip.completedAt ?? DateTime.now())}')
      ..writeln('Duration: ${_durationFor(trip)}')
      ..writeln('Spent: ${formatPrice(spent, currencyCode: trip.currency ?? 'USD')}')
      ..writeln()
      ..writeln(narrative)
      ..writeln()
      ..writeln('— Shared via Travelino');

    XFile? imageFile;
    try {
      final boundary = _storyCardKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary != null) {
        final image = await boundary.toImage(pixelRatio: 3.0);
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        final Uint8List pngBytes = byteData!.buffer.asUint8List();
        final dir = await getTemporaryDirectory();
        final file = File('${dir.path}/trip_story.png');
        await file.writeAsBytes(pngBytes);
        imageFile = XFile(file.path);
      }
    } catch (_) {}

    if (imageFile != null) {
      await Share.shareXFiles([imageFile], text: text.toString());
    } else {
      await Share.share(text.toString());
    }
  }

  Future<void> _editNarrative(String currentNarrative) async {
    final controller = TextEditingController(text: currentNarrative);
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Edit Trip Narrative',
              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 16),
            TextField(
              onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
              controller: controller,
              autofocus: true,
              maxLines: 6,
              decoration: InputDecoration(
                hintText: 'Describe your journey in your own words...',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx, controller.text.trim());
              },
              child: const Text('Save Narrative'),
            ),
          ],
        ),
      ),
    );

    if (result != null && mounted) {
      try {
        // Saving an empty story removes it, so the AI one shows again.
        await ref
            .read(tripDetailRepositoryProvider)
            .updateCustomNarrative(widget.trip.id, result.isEmpty ? null : result);
      } catch (e) {
        debugPrint('Failed to save narrative for trip ${widget.trip.id}: $e');
        _showError('Could not save your story. Please try again.');
        return;
      }
      if (!mounted) return;
      ref.invalidate(tripDetailProvider(widget.trip.id));
      ref.invalidate(tripSummaryProvider(widget.trip.id));
    }
  }

  Future<void> _regenerateNarrative({required bool hasCustom}) async {
    final entries =
        ref.read(journalEntriesProvider(widget.trip.id)).valueOrNull ?? const [];
    if (entries.isEmpty) {
      _showError('Add some notes or photos to your journal to generate a story.');
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Regenerate with AI?'),
        content: Text(
          hasCustom
              ? 'This will overwrite your manual edits and generate a new narrative from your notes and photos.'
              : 'This will replace the current story with a new one written from your notes and photos.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Regenerate'),
          ),
        ],
      ),
    );

    if (confirm == true && mounted) await _generateStory();
  }

  /// Writes (and saves) a new AI story; the card shows progress meanwhile.
  /// Tracked here because the provider's loading state keeps the previous
  /// story, which the narrative card shows during ordinary reloads.
  Future<void> _generateStory() async {
    if (_generatingStory) return;
    setState(() => _generatingStory = true);
    try {
      await ref.read(tripSummaryProvider(widget.trip.id).notifier).regenerate();
    } catch (e) {
      debugPrint('Failed to generate story for trip ${widget.trip.id}: $e');
      _showError('Could not write your story. Please try again.');
    } finally {
      if (mounted) setState(() => _generatingStory = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        backgroundColor: Theme.of(context).colorScheme.error,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tripAsync = ref.watch(tripDetailProvider(widget.trip.id));
    final currentTrip = tripAsync.valueOrNull ?? widget.trip;

    final entriesAsync = ref.watch(journalEntriesProvider(currentTrip.id));
    final narrativeAsync = ref.watch(tripSummaryProvider(currentTrip.id));
    // "Spent" is derived from the selected stops' entry fees; the stored
    // trips.budget_spent is only a fallback until the stops load.
    final stops = ref.watch(tripStopsProvider(currentTrip.id)).valueOrNull;
    final spent =
        stops == null ? currentTrip.budgetSpent : selectedEntryFees(stops);
    final theme = Theme.of(context);
    final storyLoadingCard = Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            const CircularProgressIndicator(strokeWidth: 2),
            const SizedBox(height: 12),
            Text(
              'AI is crafting your travel story...',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 120,
            pinned: true,
            flexibleSpace: FlexibleSpaceBar(
              title: Text(
                'Travel Story',
                style: TextStyle(
                  color: theme.colorScheme.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
              background: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      theme.colorScheme.primaryContainer,
                      theme.colorScheme.surface,
                    ],
                  ),
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                entriesAsync.when(
                  loading: () => const SizedBox(
                    height: 300,
                    child: Center(child: CircularProgressIndicator()),
                  ),
                  error: (err, _) => Card(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text('Failed to load entries: $err'),
                    ),
                  ),
                  data: (entries) {
                    final stopsVisited = entries
                        .where((e) => e.entryType == 'visit')
                        .map((e) => e.stopId)
                        .whereType<String>()
                        .toSet()
                        .length;
                    final distance = _totalDistance(entries);
                    final narrative = narrativeAsync.valueOrNull;

                    return RepaintBoundary(
                      key: _storyCardKey,
                      child: TripStoryCard(
                        trip: currentTrip,
                        entries: entries,
                        stopsVisited: stopsVisited,
                        totalDistanceKm: distance,
                        spent: spent,
                        narrative: narrative,
                      ),
                    );
                  },
                ),
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const _SectionHeader(title: 'Trip Narrative'),
                    narrativeAsync.maybeWhen(
                      skipLoadingOnReload: true,
                      data: (narrative) {
                        if (narrative.isEmpty) return const SizedBox.shrink();
                        final hasCustom = currentTrip.aiItinerary?['custom_narrative'] != null;
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.edit_outlined, size: 20),
                              onPressed: _generatingStory
                                  ? null
                                  : () => _editNarrative(narrative),
                              tooltip: 'Edit Narrative',
                              style: IconButton.styleFrom(
                                foregroundColor: theme.colorScheme.primary,
                                padding: const EdgeInsets.all(8),
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.auto_awesome_outlined, size: 20),
                              onPressed: _generatingStory
                                  ? null
                                  : () => _regenerateNarrative(
                                        hasCustom: hasCustom,
                                      ),
                              tooltip: hasCustom
                                  ? 'Reset & Regenerate with AI'
                                  : 'Regenerate with AI',
                              style: IconButton.styleFrom(
                                foregroundColor: theme.colorScheme.secondary,
                                padding: const EdgeInsets.all(8),
                              ),
                            ),
                            // The shown story is AI-written unless the user
                            // wrote their own.
                            if (!hasCustom)
                              IconButton(
                                icon: const Icon(Icons.flag_outlined, size: 20),
                                onPressed: _generatingStory
                                    ? null
                                    : () => reportJournalAiText(
                                          context,
                                          ref,
                                          kind: JournalAiText.tripStory,
                                          tripId: currentTrip.id,
                                          text: narrative,
                                        ),
                                tooltip: 'Report AI content',
                                style: IconButton.styleFrom(
                                  foregroundColor:
                                      theme.colorScheme.onSurfaceVariant,
                                  padding: const EdgeInsets.all(8),
                                ),
                              ),
                          ],
                        );
                      },
                      orElse: () => const SizedBox.shrink(),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (_generatingStory)
                  storyLoadingCard
                else narrativeAsync.when(
                  // A dependency refresh re-reads the saved story; keep
                  // showing the current one meanwhile.
                  skipLoadingOnReload: true,
                  loading: () => storyLoadingCard,
                  error: (err, _) => GestureDetector(
                    onTap: () => ref.invalidate(tripSummaryProvider(currentTrip.id)),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          'Could not generate narrative. Tap to retry.',
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    ),
                  ),
                  data: (narrative) {
                    if (narrative.isEmpty) {
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            children: [
                              Icon(
                                Icons.menu_book_rounded,
                                size: 48,
                                color: theme.colorScheme.primary.withValues(alpha: 0.6),
                              ),
                              const SizedBox(height: 16),
                              Text(
                                'Your travel story is waiting to be written',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Write down your memories manually or add notes and photos to generate an AI summary.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 20),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  OutlinedButton.icon(
                                    onPressed: () => _editNarrative(''),
                                    icon: const Icon(Icons.edit_outlined, size: 16),
                                    label: const Text('Write Story'),
                                  ),
                                  const SizedBox(width: 12),
                                  FilledButton.icon(
                                    onPressed: () {
                                      final entries = entriesAsync.valueOrNull ?? [];
                                      if (entries.isEmpty) {
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          const SnackBar(
                                            content: Text('Please add some notes or photos in your journal to generate a story.'),
                                          ),
                                        );
                                      } else {
                                        _generateStory();
                                      }
                                    },
                                    icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                                    label: const Text('Generate with AI'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    }
                    return Card(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(
                          narrative,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.7,
                            fontFamily: 'Georgia',
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 24),
                const _SectionHeader(title: 'Photo Memories'),
                const SizedBox(height: 8),
                entriesAsync.when(
                  loading: () => const SizedBox.shrink(),
                  error: (e, st) => const SizedBox.shrink(),
                  data: (entries) {
                    final photos = entries
                        .where(
                            (e) => e.entryType == 'photo' && e.photoUrl != null)
                        .toList();

                    if (photos.isEmpty) {
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Center(
                            child: Text(
                              'No photos captured during this trip',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      );
                    }

                    return GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 3,
                        crossAxisSpacing: 6,
                        mainAxisSpacing: 6,
                      ),
                      itemCount: photos.length,
                      itemBuilder: (ctx, index) {
                        final photo = photos[index];
                        return ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: CachedNetworkImage(
                            imageUrl: photo.photoUrl!,
                            fit: BoxFit.cover,
                            placeholder: (context, url) =>
                                Container(color: Colors.grey.shade200),
                            errorWidget: (context, url, error) => Container(
                              color: Colors.grey.shade200,
                              child: const Icon(Icons.broken_image, size: 20),
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
                const SizedBox(height: 32),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () {
                          final narrative = narrativeAsync.valueOrNull ?? '';
                          _shareStory(currentTrip, narrative, spent: spent);
                        },
                        icon: const Icon(Icons.share),
                        label: const Text('Share Story'),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 32),

              ]),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      title,
      style: theme.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w700,
      ),
    );
  }
}
