import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/shared/models/journal_entry.dart';
import 'package:travelino/shared/models/trip.dart';

class MemoriesScreen extends ConsumerWidget {
  const MemoriesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final memoriesAsync = ref.watch(memoriesByTripProvider);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      backgroundColor: colorScheme.surface,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            pinned: true,
            title: const Text('Memories'),
            titleTextStyle: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          memoriesAsync.when(
            loading: () => const SliverFillRemaining(
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (e, _) => SliverFillRemaining(
              child: Center(
                child: Text('Could not load memories',
                    style: TextStyle(color: colorScheme.error)),
              ),
            ),
            data: (groups) {
              if (groups.isEmpty) {
                return const SliverFillRemaining(child: _EmptyState());
              }
              return SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                sliver: SliverList.separated(
                  separatorBuilder: (_, __) => Divider(
                    height: 32,
                    color: colorScheme.outlineVariant.withAlpha(80),
                  ),
                  itemCount: groups.length,
                  itemBuilder: (ctx, i) =>
                      _TripMemoryGroup(tripMemories: groups[i]),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Per-trip group
// ---------------------------------------------------------------------------

class _TripMemoryGroup extends StatelessWidget {
  const _TripMemoryGroup({required this.tripMemories});

  final TripMemories tripMemories;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final trip = tripMemories.trip;
    final entries = tripMemories.entries;

    final photos =
        entries.where((e) => e.entryType == 'photo' && e.photoUrl != null).toList();
    final notes = entries
        .where((e) =>
            (e.entryType == 'note' || e.entryType == 'milestone' ||
                e.entryType == 'visit') &&
            e.content != null &&
            e.content!.isNotEmpty)
        .take(3)
        .toList();

    final title =
        trip.title ?? '${trip.startLocationName} → ${trip.endLocationName}';
    final dateStr = _tripDateRange(trip);
    final memoryCount = entries.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header row
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$dateStr  •  $memoryCount ${memoryCount == 1 ? "memory" : "memories"}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // Story button (only when photo entries exist)
            if (photos.isNotEmpty)
              _ActionChip(
                icon: Icons.auto_stories_rounded,
                label: 'Story',
                onTap: () => context.push(
                  '/trip/${trip.id}/reel',
                  extra: {'trip': trip},
                ),
              ),
            const SizedBox(width: 6),
            _ActionChip(
              icon: Icons.book_outlined,
              label: 'Journal',
              filled: true,
              onTap: () => context.push('/trip/${trip.id}/journal'),
            ),
          ],
        ),

        // Photo strip
        if (photos.isNotEmpty) ...[
          const SizedBox(height: 12),
          SizedBox(
            height: 108,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: photos.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (ctx, i) => _PhotoThumb(entry: photos[i]),
            ),
          ),
        ],

        // Note chips
        if (notes.isNotEmpty) ...[
          const SizedBox(height: 10),
          ...notes.map((e) => _NoteChip(entry: e)),
        ],
      ],
    );
  }

  String _tripDateRange(Trip trip) {
    final fmt = DateFormat('MMM d');
    final start = trip.startedAt ?? trip.createdAt;
    final end = trip.completedAt;
    if (end != null && end.day != start.day) {
      return '${fmt.format(start)} – ${fmt.format(end)}';
    }
    return fmt.format(start);
  }
}

// ---------------------------------------------------------------------------
// Photo thumbnail
// ---------------------------------------------------------------------------

class _PhotoThumb extends StatelessWidget {
  const _PhotoThumb({required this.entry});

  final JournalEntry entry;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Stack(
        children: [
          CachedNetworkImage(
            imageUrl: entry.photoUrl!,
            width: 108,
            height: 108,
            fit: BoxFit.cover,
            placeholder: (_, __) => Container(
              width: 108,
              height: 108,
              color: colorScheme.surfaceContainerHighest,
            ),
            errorWidget: (_, __, ___) => Container(
              width: 108,
              height: 108,
              color: colorScheme.surfaceContainerHighest,
              child: Icon(Icons.broken_image_rounded,
                  color: colorScheme.onSurfaceVariant),
            ),
          ),
          // Subtle timestamp badge
          Positioned(
            bottom: 6,
            right: 6,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                DateFormat('h:mm a').format(entry.recordedAt),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 9,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Note / milestone / visit chip
// ---------------------------------------------------------------------------

class _NoteChip extends StatelessWidget {
  const _NoteChip({required this.entry});

  final JournalEntry entry;

  static const _icons = {
    'note': Icons.edit_note_rounded,
    'milestone': Icons.emoji_events_rounded,
    'visit': Icons.location_on_rounded,
  };

  static const _colors = {
    'note': Color(0xFFFF9800),
    'milestone': Color(0xFFFFD700),
    'visit': Color(0xFF4CAF50),
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final color = _colors[entry.entryType] ?? colorScheme.primary;
    final icon = _icons[entry.entryType] ?? Icons.circle;

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: color.withAlpha(20),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 14, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.content!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontStyle: entry.entryType == 'note'
                        ? FontStyle.italic
                        : FontStyle.normal,
                    color: colorScheme.onSurface,
                    height: 1.4,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 1),
                Text(
                  DateFormat('MMM d, h:mm a').format(entry.recordedAt),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontSize: 10,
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

// ---------------------------------------------------------------------------
// Small action button chip
// ---------------------------------------------------------------------------

class _ActionChip extends StatelessWidget {
  const _ActionChip({
    required this.icon,
    required this.label,
    required this.onTap,
    this.filled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: filled
              ? colorScheme.primaryContainer
              : colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: filled
                  ? colorScheme.onPrimaryContainer
                  : colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: filled
                    ? colorScheme.onPrimaryContainer
                    : colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Empty state
// ---------------------------------------------------------------------------

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.auto_stories_outlined,
              size: 72,
              color: colorScheme.primary.withAlpha(60),
            ),
            const SizedBox(height: 20),
            Text(
              'No memories yet',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Notes and photos you add to your trip journals\nwill appear here.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
