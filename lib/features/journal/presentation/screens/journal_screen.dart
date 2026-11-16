import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/collaboration/presentation/providers/collaboration_providers.dart';
import 'package:travelino/features/journal/data/journal_ai_reports.dart';
import 'package:travelino/features/journal/data/journal_repository.dart';
import 'package:travelino/features/journal/presentation/providers/journal_providers.dart';
import 'package:travelino/features/journal/presentation/widgets/report_ai_text.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/journal_entry.dart';
import 'package:travelino/features/journal/presentation/widgets/journal_entry_tile.dart';
import 'package:travelino/features/journal/presentation/widgets/photo_capture_button.dart';
import 'package:travelino/features/map/data/stop_repository.dart';

class JournalScreen extends ConsumerStatefulWidget {
  const JournalScreen({super.key, required this.tripId, this.focusStopId});

  final String tripId;

  /// When set, the journal opens filtered to a single stop's entries — used by
  /// the "View my notes & photos" action on a plan stop.
  final String? focusStopId;

  @override
  ConsumerState<JournalScreen> createState() => _JournalScreenState();
}

class _JournalScreenState extends ConsumerState<JournalScreen> {
  Timer? _proximityTimer;

  /// Entries with an AI summary request in flight, so repeated taps don't
  /// fire parallel Gemini calls.
  final Set<String> _summarizing = {};

  @override
  void initState() {
    super.initState();
    _startProximityChecks();
  }

  @override
  void dispose() {
    _proximityTimer?.cancel();
    super.dispose();
  }

  void _startProximityChecks() {
    _proximityTimer = Timer.periodic(
      const Duration(minutes: 5),
      (_) {
        ref
            .read(journalNotifierProvider.notifier)
            .checkProximityAndLog(tripId: widget.tripId);
      },
    );
  }

  Future<void> _addNote() async {
    final controller = TextEditingController();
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
              'Add a Note',
              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
            const SizedBox(height: 16),
            TextField(
              onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
              controller: controller,
              autofocus: true,
              maxLines: 4,
              decoration: InputDecoration(
                hintText: 'What\'s happening on your trip?',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                if (controller.text.trim().isNotEmpty) {
                  Navigator.pop(ctx, controller.text.trim());
                }
              },
              child: const Text('Save Note'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();

    if (result != null && result.isNotEmpty) {
      final nearbyStopIdFuture = _findNearbyStopId();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Note added to journal'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      try {
        await ref.read(journalNotifierProvider.notifier).addNote(
              tripId: widget.tripId,
              content: result,
              stopIdFuture: nearbyStopIdFuture,
            );
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Could not save note: $e'),
              behavior: SnackBarBehavior.floating,
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
          );
        }
      }
    }
  }

  Future<void> _editNote(JournalEntry entry) async {
    final controller = TextEditingController(text: entry.content ?? '');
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
              'Edit Note',
              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
            const SizedBox(height: 16),
            TextField(
              onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
              controller: controller,
              autofocus: true,
              maxLines: 4,
              decoration: InputDecoration(
                hintText: 'What\'s happening on your trip?',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                if (controller.text.trim().isNotEmpty) {
                  Navigator.pop(ctx, controller.text.trim());
                }
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();

    if (result != null && result.isNotEmpty) {
      try {
        await ref.read(journalNotifierProvider.notifier).editNote(
              tripId: widget.tripId,
              entry: entry,
              newContent: result,
            );
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Could not update note: $e'),
              behavior: SnackBarBehavior.floating,
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
          );
        }
      }
    }
  }

  Future<void> _editSummary(JournalEntry entry) async {
    final controller = TextEditingController(text: entry.aiSummary ?? '');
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
              'Edit Summary',
              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
            const SizedBox(height: 16),
            TextField(
              onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
              controller: controller,
              autofocus: true,
              maxLines: 4,
              decoration: InputDecoration(
                hintText: 'Summarize what happened...',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                if (controller.text.trim().isNotEmpty) {
                  Navigator.pop(ctx, controller.text.trim());
                }
              },
              child: const Text('Save Summary'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();

    if (result != null && result.isNotEmpty) {
      try {
        await ref.read(journalNotifierProvider.notifier).updateEntrySummary(
              tripId: widget.tripId,
              entry: entry,
              summary: result,
            );
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Could not update summary: $e'),
              behavior: SnackBarBehavior.floating,
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
          );
        }
      }
    }
  }

  Future<void> _deleteEntry(JournalEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete entry?'),
        content: const Text('This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        await ref.read(journalNotifierProvider.notifier).deleteEntry(
              tripId: widget.tripId,
              entryId: entry.id,
            );
      } catch (e) {
        if (mounted) {
          final message = e is JournalEntryNotDeletedException ||
                  e is JournalPhotoNotRemovedException
              ? e.toString()
              : 'Could not delete entry. Please try again.';
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(message),
              behavior: SnackBarBehavior.floating,
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
          );
        }
      }
    }
  }

  Future<void> _generateSummary(JournalEntry entry) async {
    if (!_summarizing.add(entry.id)) return;
    setState(() {});
    try {
      await ref.read(journalNotifierProvider.notifier).generateSummaryForEntry(
            tripId: widget.tripId,
            entry: entry,
          );
    } catch (e) {
      debugPrint('AI summary failed for entry ${entry.id}: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Could not generate a summary. Please try again.'),
            behavior: SnackBarBehavior.floating,
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    } finally {
      _summarizing.remove(entry.id);
      if (mounted) setState(() {});
    }
  }

  Future<String?> _findNearbyStopId() async {
    try {
      final location = ref.read(locationServiceProvider);
      final position = await location.getCurrentLocation();
      final stops = await ref
          .read(stopRepositoryProvider)
          .getStopsForTrip(widget.tripId);

      for (final stop in stops) {
        final distance = location.calculateDistance(
          position.latitude,
          position.longitude,
          stop.lat,
          stop.lng,
        );
        if (distance <= 0.2) return stop.id;
      }
    } catch (e) {
      debugPrint('Could not resolve nearby journal stop: $e');
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final entriesAsync = ref.watch(journalEntriesProvider(widget.tripId));
    final journalState = ref.watch(journalNotifierProvider);
    final currentUserId = ref.watch(currentUserProvider.select((u) => u?.id));
    final tripOwnerId = ref.watch(
      tripDetailProvider(widget.tripId).select((t) => t.valueOrNull?.userId),
    );
    final isTripOwner = currentUserId != null && tripOwnerId == currentUserId;
    // The user's collaborator role (null for the owner, or while loading).
    final myRole = isTripOwner || currentUserId == null
        ? null
        : ref.watch(
            collaboratorsProvider(widget.tripId).select(
              (c) => c.valueOrNull
                  ?.where((m) => m.userId == currentUserId)
                  .firstOrNull
                  ?.role,
            ),
          );
    final theme = Theme.of(context);
    final isFiltered = widget.focusStopId != null;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.menu_book_rounded, size: 20, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Text(isFiltered ? 'Notes & Photos' : 'Trip Journal'),
          ],
        ),
        actions: [
          if (isFiltered)
            TextButton(
              onPressed: () =>
                  context.go('/trip/${widget.tripId}/journal'),
              child: const Text('Show all'),
            ),
          PhotoCaptureButton(tripId: widget.tripId),
          const SizedBox(width: 8),
        ],
      ),
      body: entriesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline,
                  size: 48, color: theme.colorScheme.error),
              const SizedBox(height: 12),
              Text('Failed to load journal',
                  style: theme.textTheme.bodyLarge),
              const SizedBox(height: 8),
              FilledButton.tonal(
                onPressed: () => ref
                    .read(journalEntriesProvider(widget.tripId).notifier)
                    .refresh(),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
        data: (allEntries) {
          final entries = isFiltered
              ? allEntries
                  .where((e) => e.stopId == widget.focusStopId)
                  .toList()
              : allEntries;
          if (entries.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.auto_stories_outlined,
                    size: 64,
                    color: theme.colorScheme.primary.withValues(alpha: 0.4),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    isFiltered ? 'Nothing logged here yet' : 'Your journey awaits',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isFiltered
                        ? 'Notes and photos you log for this place will appear here.'
                        : 'Journal entries will appear here as you travel.\n'
                            'Add a note or take a photo to get started!',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: () =>
                ref.read(journalEntriesProvider(widget.tripId).notifier).refresh(),
            child: Stack(
              children: [
                ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 80),
                  itemCount: entries.length,
                  itemBuilder: (ctx, index) {
                    final entry = entries[index];
                    final stopsAsync = ref.watch(tripStopsProvider(widget.tripId));
                    final stopName = entry.stopId == null
                        ? null
                        : stopsAsync.valueOrNull
                            ?.where((s) => s.id == entry.stopId)
                            .firstOrNull
                            ?.name;

                    // Still saving: no server row to act on yet.
                    final saved = !isUnsavedJournalEntry(entry);
                    // Authors can delete their entries; the trip owner can
                    // also moderate collaborators' entries.
                    final isAuthor = currentUserId != null &&
                        entry.userId == currentUserId;
                    final canDelete = saved && (isAuthor || isTripOwner);
                    // Mirrors journal_member_update (migration 024): the
                    // owner edits any entry, editors only their own. Viewers
                    // can't edit, so don't offer it (an AI summary would be
                    // paid for, then rejected). Role unknown yet: let authors
                    // try; the server still decides.
                    final canEdit = saved &&
                        (isTripOwner ||
                            (isAuthor && (myRole == null || myRole == 'editor')));
                    final summarizing = _summarizing.contains(entry.id);

                    return JournalEntryTile(
                      entry: entry,
                      stopName: stopName,
                      isLast: index == entries.length - 1,
                      generatingSummary: summarizing,
                      onGenerateSummary:
                          canEdit && entry.aiSummary == null && !summarizing
                              ? () => _generateSummary(entry)
                              : null,
                      onEditSummary: canEdit ? () => _editSummary(entry) : null,
                      onEdit: canEdit && entry.entryType == 'note'
                          ? () => _editNote(entry)
                          : null,
                      onDelete: canDelete ? () => _deleteEntry(entry) : null,
                      onReportSummary: saved &&
                              (entry.aiSummary?.trim().isNotEmpty ?? false)
                          ? () => reportJournalAiText(
                                context,
                                ref,
                                kind: JournalAiText.entrySummary,
                                tripId: widget.tripId,
                                entryId: entry.id,
                                text: entry.aiSummary!,
                              )
                          : null,
                    );
                  },
                ),
                if (journalState is AsyncLoading)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: LinearProgressIndicator(
                      backgroundColor: Colors.transparent,
                      color: theme.colorScheme.primary,
                    ),
                  ),
              ],
            ),
          );
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addNote,
        icon: const Icon(Icons.edit_note),
        label: const Text('Add Note'),
      ),
    );
  }
}
