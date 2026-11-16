import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import 'package:travelino/features/collaboration/data/collaboration_repository.dart';
import 'package:travelino/features/collaboration/presentation/providers/collaboration_providers.dart';

class ShareSection extends ConsumerStatefulWidget {
  const ShareSection({
    super.key,
    required this.tripId,
    required this.shareCode,
    required this.isOwner,
    this.tripTitle,
  });

  final String tripId;
  final String? shareCode;

  /// Only the owner can create or reset the invite code.
  final bool isOwner;
  final String? tripTitle;

  @override
  ConsumerState<ShareSection> createState() => _ShareSectionState();
}

class _ShareSectionState extends ConsumerState<ShareSection> {
  static const _playStoreUrl =
      'https://play.google.com/store/apps/details?id=com.travelino.travelino';

  String? _code;
  bool _copied = false;
  bool _generating = false;

  @override
  void initState() {
    super.initState();
    _code = widget.shareCode;
  }

  @override
  void didUpdateWidget(covariant ShareSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.shareCode != oldWidget.shareCode) {
      _code = widget.shareCode;
    }
  }

  String? get _displayCode =>
      _code == null ? null : CollaborationRepository.formatShareCode(_code!);

  /// Chat apps (WhatsApp, SMS, Gmail) only make http(s) links tappable, so
  /// the message leads with the code and how to enter it; the app link is a
  /// bonus for apps that do open it.
  String _inviteMessage(String code) {
    final title = widget.tripTitle?.trim();
    final trip = title == null || title.isEmpty ? 'my trip' : 'my trip "$title"';
    return 'Join $trip on Travelino!\n'
        '\n'
        'Invite code: ${CollaborationRepository.formatShareCode(code)}\n'
        '\n'
        'To join, open Travelino, go to Profile > Join a trip with a code, '
        'and enter the code.\n'
        '\n'
        "Don't have Travelino yet? Get it here: $_playStoreUrl\n"
        '\n'
        'Already have it? This link may open the trip directly: '
        'travelino://trip/join/$code';
  }

  Future<void> _rotateCode() async {
    setState(() => _generating = true);
    final code = await ref
        .read(collaborationNotifierProvider.notifier)
        .rotateShareCode(widget.tripId);
    if (!mounted) return;
    setState(() {
      // On failure keep the current code; the screen shows the error.
      if (code != null) _code = code;
      _generating = false;
    });
  }

  Future<void> _confirmReset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset invite code?'),
        content: const Text(
          'The current code will stop working. People who already joined '
          'keep their access.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _rotateCode();
  }

  Future<void> _copyCode() async {
    final code = _displayCode;
    if (code == null) return;
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Future<void> _shareInvite() async {
    final code = _code;
    if (code == null) return;
    await Share.share(_inviteMessage(code));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      elevation: 0,
      color: theme.colorScheme.primaryContainer.withValues(alpha: 0.3),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.link,
                  color: theme.colorScheme.primary,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Share Trip',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (_code != null && widget.isOwner)
                  TextButton.icon(
                    onPressed: _generating ? null : _confirmReset,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Reset code'),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            if (_code != null) ...[
              Text(
                'Invite code',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: theme.colorScheme.outlineVariant,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        _displayCode ?? '',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: _copied
                          ? const Icon(
                              Icons.check,
                              key: ValueKey('check'),
                              color: Colors.green,
                              size: 20,
                            )
                          : IconButton(
                              key: const ValueKey('copy'),
                              tooltip: 'Copy code',
                              onPressed: _copyCode,
                              visualDensity: VisualDensity.compact,
                              icon: Icon(
                                Icons.copy,
                                size: 20,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Friends enter this code in Profile > Join a trip with a code.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _generating ? null : _shareInvite,
                  icon: const Icon(Icons.share, size: 18),
                  label: const Text('Share invite'),
                ),
              ),
            ] else if (widget.isOwner) ...[
              Text(
                'Create an invite code so friends can join your trip.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: _generating ? null : _rotateCode,
                  icon: _generating
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add_link, size: 18),
                  label: Text(
                    _generating ? 'Creating...' : 'Create invite code',
                  ),
                ),
              ),
            ] else
              Text(
                'Only the trip owner can create an invite code.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
