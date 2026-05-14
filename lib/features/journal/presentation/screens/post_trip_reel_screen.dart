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
import 'package:travelino/features/journal/presentation/providers/journal_providers.dart';
import 'package:travelino/features/journal/presentation/widgets/trip_story_card.dart';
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

  Trip get _trip => widget.trip;

  String get _duration {
    final start = _trip.startedAt ?? _trip.createdAt;
    final end = _trip.completedAt ?? DateTime.now();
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

  Future<void> _shareStory(String narrative) async {
    final dateFormat = DateFormat('MMM d, yyyy');
    final text = StringBuffer()
      ..writeln('${_trip.title ?? "My Trip"} — Travel Story')
      ..writeln()
      ..writeln('${_trip.startLocationName} -> ${_trip.endLocationName}')
      ..writeln(
          '${dateFormat.format(_trip.startedAt ?? _trip.createdAt)} – ${dateFormat.format(_trip.completedAt ?? DateTime.now())}')
      ..writeln('Duration: $_duration')
      ..writeln('Spent: ${formatPrice(_trip.budgetSpent, currencyCode: _trip.currency ?? 'INR')}')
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

  @override
  Widget build(BuildContext context) {
    final entriesAsync = ref.watch(journalEntriesProvider(_trip.id));
    final narrativeAsync = ref.watch(tripSummaryProvider(_trip.id));
    final theme = Theme.of(context);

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
                        trip: _trip,
                        entries: entries,
                        stopsVisited: stopsVisited,
                        totalDistanceKm: distance,
                        narrative: narrative,
                      ),
                    );
                  },
                ),
                const SizedBox(height: 24),
                const _SectionHeader(title: 'Trip Narrative'),
                const SizedBox(height: 8),
                narrativeAsync.when(
                  loading: () => Card(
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
                  ),
                  error: (err, _) => GestureDetector(
                    onTap: () => ref.invalidate(tripSummaryProvider(_trip.id)),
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
                  data: (narrative) => Card(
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
                  ),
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
                          _shareStory(narrative);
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
