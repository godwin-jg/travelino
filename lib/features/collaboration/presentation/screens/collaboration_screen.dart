import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';


import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/collaboration/presentation/providers/collaboration_providers.dart';
import 'package:travelino/features/collaboration/presentation/widgets/collaborator_tile.dart';
import 'package:travelino/features/collaboration/presentation/widgets/share_section.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/profile.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/trip_collaborator.dart';

class CollaborationScreen extends ConsumerStatefulWidget {
  const CollaborationScreen({super.key, required this.tripId});

  final String tripId;

  @override
  ConsumerState<CollaborationScreen> createState() =>
      _CollaborationScreenState();
}

class _CollaborationScreenState extends ConsumerState<CollaborationScreen> {
  StreamSubscription<List<Map<String, dynamic>>>? _realtimeSub;

  @override
  void initState() {
    super.initState();
    _subscribeRealtime();
  }

  void _subscribeRealtime() {
    final client = ref.read(supabaseClientProvider);
    _realtimeSub = client
        .from('trip_collaborators')
        .stream(primaryKey: ['id'])
        .eq('trip_id', widget.tripId)
        .listen((_) {
          ref.invalidate(collaboratorsProvider(widget.tripId));
          ref.invalidate(collaboratorProfilesProvider(widget.tripId));
        });
  }

  @override
  void dispose() {
    _realtimeSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tripAsync = ref.watch(tripDetailProvider(widget.tripId));
    final collaboratorsAsync =
        ref.watch(collaboratorsProvider(widget.tripId));
    final profilesAsync =
        ref.watch(collaboratorProfilesProvider(widget.tripId));
    final currentUser = ref.watch(currentUserProvider);
    final notifierState = ref.watch(collaborationNotifierProvider);

    ref.listen<AsyncValue<void>>(collaborationNotifierProvider, (prev, next) {
      if (next is AsyncError) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: ${next.error}'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    });

    return Scaffold(
      appBar: AppBar(
        title: const Text('Collaborators'),
        centerTitle: true,
      ),
      body: tripAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Failed to load trip: $e')),
        data: (trip) {
          if (trip == null) {
            return const Center(child: Text('Trip not found'));
          }
          final isTripOwner = currentUser?.id == trip.userId;

          return RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(collaboratorsProvider(widget.tripId));
              ref.invalidate(collaboratorProfilesProvider(widget.tripId));
            },
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (trip.title != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      trip.title!,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ShareSection(
                  tripId: widget.tripId,
                  shareCode: trip.shareCode,
                ),
                const SizedBox(height: 24),
                Text(
                  'Collaborators',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                _buildCollaboratorList(
                  collaboratorsAsync,
                  profilesAsync,
                  trip,
                  isTripOwner,
                  notifierState,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildCollaboratorList(
    AsyncValue<List<TripCollaborator>> collaboratorsAsync,
    AsyncValue<Map<String, Profile>> profilesAsync,
    Trip trip,
    bool isTripOwner,
    AsyncValue<void> notifierState,
  ) {
    return collaboratorsAsync.when(
      loading: () => const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (e, _) => Padding(
        padding: const EdgeInsets.all(16),
        child: Text('Failed to load collaborators: $e'),
      ),
      data: (collaborators) {
        if (collaborators.isEmpty) {
          return _EmptyState();
        }

        final profiles = profilesAsync.valueOrNull ?? {};
        final sorted = List<TripCollaborator>.from(collaborators)
          ..sort((a, b) {
            if (a.userId == trip.userId) return -1;
            if (b.userId == trip.userId) return 1;
            return a.createdAt.compareTo(b.createdAt);
          });

        return Card(
          elevation: 0,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < sorted.length; i++) ...[
                CollaboratorTile(
                  collaborator: sorted[i],
                  profile: profiles[sorted[i].userId],
                  isOwner: sorted[i].userId == trip.userId,
                  isTripOwner: isTripOwner,
                ),
                if (i < sorted.length - 1) const Divider(height: 1),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _EmptyState extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(
        children: [
          Icon(
            Icons.people_outline,
            size: 48,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 16),
          Text(
            'No collaborators yet',
            style: theme.textTheme.titleMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Share the link to invite friends.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }
}
