import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/shared/models/journal_entry.dart';

class JournalMemoriesCarousel extends StatefulWidget {
  const JournalMemoriesCarousel({super.key, required this.memories});

  final List<JournalMemory> memories;

  @override
  State<JournalMemoriesCarousel> createState() =>
      _JournalMemoriesCarouselState();
}

class _JournalMemoriesCarouselState extends State<JournalMemoriesCarousel>
    with WidgetsBindingObserver {
  late final PageController _pageController;
  Timer? _autoScrollTimer;
  int _currentPage = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pageController = PageController(viewportFraction: 0.82);
    _startAutoScroll();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_autoScrollTimer == null) _startAutoScroll();
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _autoScrollTimer?.cancel();
      _autoScrollTimer = null;
    }
  }

  void _startAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted || widget.memories.isEmpty) return;
      _currentPage = (_currentPage + 1) % widget.memories.length;
      _pageController.animateToPage(
        _currentPage,
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autoScrollTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Section header + "See all" link
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              Icon(
                Icons.auto_stories_rounded,
                size: 16,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Text(
                'Your memories',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: colorScheme.onSurface,
                ),
              ),
              const Spacer(),
              GestureDetector(
                onTap: () => context.push('/memories'),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 4, vertical: 2),
                  child: Text(
                    'See all',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Carousel
        SizedBox(
          height: 180,
          child: Listener(
            onPointerDown: (_) {
              _autoScrollTimer?.cancel();
              _autoScrollTimer = null;
            },
            onPointerUp: (_) => Future.delayed(
              const Duration(seconds: 3),
              () {
                if (mounted && _autoScrollTimer == null) _startAutoScroll();
              },
            ),
            child: PageView.builder(
              controller: _pageController,
              onPageChanged: (i) => setState(() => _currentPage = i),
              itemCount: widget.memories.length,
              itemBuilder: (context, index) {
                final memory = widget.memories[index];
                return _MemoryCard(
                  animation: _pageController,
                  memory: memory,
                  index: index,
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 10),

        // Dot indicators
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: List.generate(
              widget.memories.length.clamp(0, 8),
              (i) {
                final isActive =
                    i == _currentPage % widget.memories.length.clamp(1, 8);
                return AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeOutCubic,
                  width: isActive ? 18 : 6,
                  height: 6,
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  decoration: BoxDecoration(
                    color: isActive
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant.withAlpha(50),
                    borderRadius: BorderRadius.circular(3),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Individual memory card — photo or note
// ---------------------------------------------------------------------------

class _MemoryCard extends StatelessWidget {
  const _MemoryCard({
    super.key,
    required this.animation,
    required this.memory,
    required this.index,
  });

  final PageController animation;
  final JournalMemory memory;
  final int index;

  @override
  Widget build(BuildContext context) {
    double scale = 1.0;
    if (animation.position.haveDimensions) {
      final page = animation.page ?? 0.0;
      scale = (1 - (page - index).abs() * 0.12).clamp(0.88, 1.0);
    }

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: scale, end: scale),
      duration: const Duration(milliseconds: 200),
      builder: (context, value, child) =>
          Transform.scale(scale: value, child: child),
      child: GestureDetector(
        onTap: () => context.push('/trip/${memory.tripId}/journal'),
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: Theme.of(context).colorScheme.shadow.withAlpha(30),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: memory.entry.entryType == 'photo' &&
                    memory.entry.photoUrl != null
                ? _PhotoCard(entry: memory.entry, tripTitle: memory.tripTitle)
                : _NoteCard(entry: memory.entry, tripTitle: memory.tripTitle),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Photo card — full-bleed image + gradient + trip chip
// ---------------------------------------------------------------------------

class _PhotoCard extends StatelessWidget {
  const _PhotoCard({required this.entry, required this.tripTitle});

  final JournalEntry entry;
  final String tripTitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dateStr = DateFormat('MMM d').format(entry.recordedAt);

    return Stack(
      fit: StackFit.expand,
      children: [
        CachedNetworkImage(
          imageUrl: entry.photoUrl!,
          fit: BoxFit.cover,
          placeholder: (_, __) => Container(
            color: colorScheme.surfaceContainerHighest,
          ),
          errorWidget: (_, __, ___) => Container(
            color: colorScheme.surfaceContainerHighest,
            child: Icon(Icons.image_not_supported_rounded,
                color: colorScheme.onSurfaceVariant),
          ),
        ),
        // Gradient scrim
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black54],
                stops: [0.45, 1.0],
              ),
            ),
          ),
        ),
        // Bottom row: trip chip + date
        Positioned(
          left: 12,
          right: 12,
          bottom: 12,
          child: Row(
            children: [
              Flexible(child: _TripChip(title: tripTitle, dark: true)),
              const Spacer(),
              Text(
                dateStr,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
        // Camera icon badge (top-right)
        const Positioned(
          top: 10,
          right: 12,
          child: Icon(Icons.camera_alt_rounded,
              color: Colors.white60, size: 16),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Note card — tinted background + italic quote
// ---------------------------------------------------------------------------

class _NoteCard extends StatelessWidget {
  const _NoteCard({required this.entry, required this.tripTitle});

  final JournalEntry entry;
  final String tripTitle;

  static const _milestoneColor = Color(0xFFFFD700);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dateStr = DateFormat('MMM d').format(entry.recordedAt);
    final isMilestone = entry.entryType == 'milestone';

    return Container(
      color: colorScheme.primaryContainer.withAlpha(80),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isMilestone
                    ? Icons.emoji_events_rounded
                    : Icons.format_quote_rounded,
                size: 22,
                color: isMilestone
                    ? _milestoneColor
                    : colorScheme.primary.withAlpha(100),
              ),
              const Spacer(),
              _TripChip(title: tripTitle, dark: false),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Text(
              entry.content ?? '',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontStyle:
                    isMilestone ? FontStyle.normal : FontStyle.italic,
                color: colorScheme.onSurface,
                height: 1.45,
                fontWeight:
                    isMilestone ? FontWeight.w600 : FontWeight.normal,
              ),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            dateStr,
            style: theme.textTheme.labelSmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontSize: 10,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared trip name pill
// ---------------------------------------------------------------------------

class _TripChip extends StatelessWidget {
  const _TripChip({required this.title, required this.dark});

  final String title;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      constraints: const BoxConstraints(maxWidth: 160),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: dark
            ? Colors.black38
            : colorScheme.surfaceContainerHighest.withAlpha(180),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: dark ? Colors.white : colorScheme.onSurfaceVariant,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}
