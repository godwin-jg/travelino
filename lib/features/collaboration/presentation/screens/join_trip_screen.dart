import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/features/auth/presentation/providers/auth_providers.dart';
import 'package:travelino/features/collaboration/data/collaboration_repository.dart';
import 'package:travelino/features/collaboration/presentation/providers/collaboration_providers.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';

class JoinTripScreen extends ConsumerStatefulWidget {
  const JoinTripScreen({super.key, required this.shareCode});

  final String shareCode;

  @override
  ConsumerState<JoinTripScreen> createState() => _JoinTripScreenState();
}

class _JoinTripScreenState extends ConsumerState<JoinTripScreen> {
  bool _joining = false;
  bool _alreadyMember = false;
  String? _error;

  /// The code as typed or linked may carry capitals or display dashes.
  String get _code => CollaborationRepository.normalizeShareCode(widget.shareCode);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkMembership());
  }

  Future<void> _checkMembership() async {
    final user = ref.read(currentUserProvider);
    if (user == null) return;

    final TripInvitePreview? tripAsync;
    try {
      tripAsync = await ref.read(tripByShareCodeProvider(_code).future);
    } catch (_) {
      return; // The build shows the load error.
    }
    if (tripAsync == null || !mounted) return;
    if (tripAsync.ownerId == user.id) {
      setState(() => _alreadyMember = true);
      return;
    }

    var isMember = false;
    try {
      final collaborators = await ref
          .read(collaborationRepositoryProvider)
          .getCollaborators(tripAsync.id);
      isMember = collaborators.any((c) => c.userId == user.id);
    } catch (_) {
      isMember = false;
    }

    if (mounted && isMember) {
      setState(() => _alreadyMember = true);
    }
  }

  Future<void> _joinTrip(TripInvitePreview trip) async {
    setState(() {
      _joining = true;
      _error = null;
    });
    try {
      final collaborator = await ref
          .read(collaborationNotifierProvider.notifier)
          .joinTripByShareCode(_code);
      if (mounted) {
        context.showSuccessToast('You joined the trip!');
        context.go('/trip/${collaborator?.tripId ?? trip.id}');
      }
    } catch (e) {
      debugPrint('Failed to join trip ${trip.id}: $e');
      if (mounted) {
        final message = e.toString();
        setState(() {
          _error = message.contains('invalid_share_code')
              ? 'This invite code is no longer valid. Ask the trip owner '
                  'for a new one.'
              : message.contains('trip_owner_cannot_join')
                  ? 'You own this trip.'
                  : 'Could not join this trip. Please try again.';
          _joining = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentUser = ref.watch(currentUserProvider);

    // Signed out: fetch nothing (the preview RPC is for signed-in users).
    if (currentUser == null) {
      return BackToFallback(
        fallback: '/home',
        child: Scaffold(
          appBar: AppBar(
            leading: Navigator.of(context).canPop()
                ? null
                : IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => context.go('/home'),
                  ),
          ),
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.lock_outline,
                    size: 48,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Sign in to join this trip',
                    style: theme.textTheme.titleLarge,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'You need to be logged in to join a shared trip.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: () => context.go(
                      '/login?returnTo=${Uri.encodeComponent('/trip/join/${widget.shareCode}')}',
                    ),
                    child: const Text('Sign In'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final tripAsync = ref.watch(tripByShareCodeProvider(_code));

    return BackToFallback(
      fallback: '/home',
      child: Scaffold(
        appBar: AppBar(
          leading: Navigator.of(context).canPop()
              ? null
              : IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => context.go('/home'),
                ),
        ),
        body: tripAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => const _ErrorBody(
            message:
                'Could not load this invite. Please check your connection '
                'and try again.',
          ),
          data: (trip) {
            if (trip == null) {
              return const _ErrorBody(
                message:
                    'This invite code is invalid or has been reset. Ask the '
                    'trip owner for a new one.',
              );
            }
            return _TripPreview(
              trip: trip,
              alreadyMember: _alreadyMember,
              joining: _joining,
              error: _error,
              onJoin: () => _joinTrip(trip),
              onGoToTrip: () => context.go('/trip/${trip.id}'),
            );
          },
        ),
      ),
    );
  }
}

class _TripPreview extends StatelessWidget {
  const _TripPreview({
    required this.trip,
    required this.alreadyMember,
    required this.joining,
    this.error,
    required this.onJoin,
    required this.onGoToTrip,
  });

  final TripInvitePreview trip;
  final bool alreadyMember;
  final bool joining;
  final String? error;
  final VoidCallback onJoin;
  final VoidCallback onGoToTrip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer.withValues(
                  alpha: 0.3,
                ),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.flight_takeoff,
                size: 48,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 24),
            Text(
              "You've been invited to join a trip!",
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            Card(
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    if (trip.title != null) ...[
                      Text(
                        trip.title!,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (trip.startLocationName != null)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.location_on_outlined,
                            size: 16,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              trip.startLocationName!,
                              style: theme.textTheme.bodyMedium,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    if (trip.startLocationName != null &&
                        trip.endLocationName != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Icon(
                          Icons.arrow_downward,
                          size: 16,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    if (trip.endLocationName != null)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.flag_outlined,
                            size: 16,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              trip.endLocationName!,
                              style: theme.textTheme.bodyMedium,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (trip.status != null && trip.status!.isNotEmpty)
                          _InfoChip(
                            icon: Icons.calendar_today,
                            label: _formatStatus(trip.status!),
                          ),
                        if (trip.vibeTags.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          _InfoChip(
                            icon: Icons.style,
                            label: trip.vibeTags.first,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            if (error != null) ...[
              Text(
                error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
            ],
            if (alreadyMember) ...[
              Text(
                "You're already part of this trip",
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: onGoToTrip,
                child: const Text('Go to Trip'),
              ),
            ] else
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: joining ? null : onJoin,
                  icon: joining
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.group_add),
                  label: Text(joining ? 'Joining...' : 'Join Trip'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _formatStatus(String status) {
    return status[0].toUpperCase() + status.substring(1);
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 4),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBody extends StatelessWidget {
  const _ErrorBody({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 48, color: theme.colorScheme.error),
            const SizedBox(height: 16),
            Text(
              message,
              style: theme.textTheme.bodyLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            OutlinedButton(
              onPressed: () {
                if (Navigator.of(context).canPop()) {
                  context.pop();
                } else {
                  context.go('/home');
                }
              },
              child: const Text('Go Back'),
            ),
          ],
        ),
      ),
    );
  }
}
