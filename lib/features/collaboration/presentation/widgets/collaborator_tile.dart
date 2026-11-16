import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/features/collaboration/presentation/providers/collaboration_providers.dart';
import 'package:travelino/shared/models/profile.dart';
import 'package:travelino/shared/models/trip_collaborator.dart';

class CollaboratorTile extends ConsumerWidget {
  const CollaboratorTile({
    super.key,
    required this.collaborator,
    required this.profile,
    required this.isOwner,
    required this.isTripOwner,
  });

  final TripCollaborator collaborator;
  final Profile? profile;
  final bool isOwner;
  final bool isTripOwner;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final displayName = profile?.displayName ?? 'Unknown';
    final initial = displayName.isNotEmpty ? displayName[0].toUpperCase() : '?';

    return ListTile(
      leading: CircleAvatar(
        backgroundColor: isOwner
            ? Colors.amber.shade100
            : theme.colorScheme.primaryContainer,
        child: isOwner
            ? Icon(Icons.workspace_premium, color: Colors.amber.shade800)
            : Text(
                initial,
                style: TextStyle(
                  color: theme.colorScheme.onPrimaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              displayName,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyLarge?.copyWith(
                fontWeight: isOwner ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
          if (isOwner) ...[
            const SizedBox(width: 8),
            Text(
              'Owner',
              style: theme.textTheme.labelSmall?.copyWith(
                color: Colors.amber.shade800,
              ),
            ),
          ],
        ],
      ),
      subtitle: isOwner ? null : _RoleBadge(role: collaborator.role),
      trailing: isTripOwner && !isOwner
          ? _OwnerActions(
              collaborator: collaborator,
              ref: ref,
            )
          : null,
    );
  }
}

class _RoleBadge extends StatelessWidget {
  const _RoleBadge({required this.role});

  final String role;

  @override
  Widget build(BuildContext context) {
    final isEditor = role == 'editor';
    return Chip(
      label: Text(isEditor ? 'Editor' : 'Viewer'),
      labelStyle: TextStyle(
        fontSize: 11,
        color: isEditor ? Colors.white : Colors.grey.shade700,
      ),
      backgroundColor: isEditor ? Colors.blue : Colors.grey.shade200,
      padding: EdgeInsets.zero,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
    );
  }
}

class _OwnerActions extends StatelessWidget {
  const _OwnerActions({
    required this.collaborator,
    required this.ref,
  });

  final TripCollaborator collaborator;
  final WidgetRef ref;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PopupMenuButton<String>(
          tooltip: 'Change role',
          onSelected: (role) {
            ref.read(collaborationNotifierProvider.notifier).updateRole(
                  collaborator.id,
                  role,
                  collaborator.tripId,
                );
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'editor', child: Text('Editor')),
            const PopupMenuItem(value: 'viewer', child: Text('Viewer')),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Icon(
              Icons.swap_horiz,
              size: 20,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ),
        IconButton(
          icon: const Icon(Icons.remove_circle_outline, size: 20),
          color: Theme.of(context).colorScheme.error,
          tooltip: 'Remove',
          onPressed: () async {
            final confirmed = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Remove collaborator'),
                content: const Text(
                  'They will lose access to this trip. The invite code will '
                  'also be reset so they can\'t rejoin with it; share the new '
                  'code with anyone else you still want to invite.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(false),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.of(ctx).pop(true),
                    child: const Text('Remove'),
                  ),
                ],
              ),
            );
            if (confirmed == true) {
              ref
                  .read(collaborationNotifierProvider.notifier)
                  .removeCollaborator(
                    collaborator.id,
                    collaborator.tripId,
                  );
            }
          },
        ),
      ],
    );
  }
}
