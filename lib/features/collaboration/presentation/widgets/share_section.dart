import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import 'package:travelino/features/collaboration/presentation/providers/collaboration_providers.dart';

class ShareSection extends ConsumerStatefulWidget {
  const ShareSection({
    super.key,
    required this.tripId,
    required this.shareCode,
  });

  final String tripId;
  final String? shareCode;

  @override
  ConsumerState<ShareSection> createState() => _ShareSectionState();
}

class _ShareSectionState extends ConsumerState<ShareSection> {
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

  String? get _shareUrl => _code == null ? null : 'travelino://trip/join/$_code';

  Future<void> _generateCode() async {
    setState(() => _generating = true);
    final code = await ref
        .read(collaborationNotifierProvider.notifier)
        .generateShareCode(widget.tripId);
    if (mounted) {
      setState(() {
        _code = code;
        _generating = false;
      });
    }
  }

  Future<void> _copyLink() async {
    final url = _shareUrl;
    if (url == null) return;
    await Clipboard.setData(ClipboardData(text: url));
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Future<void> _shareLink() async {
    final url = _shareUrl;
    if (url == null) return;
    await Share.share('Join my trip on Travelino! $url');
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
                Text(
                  'Share Trip',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_code != null) ...[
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
                      child: Text(
                        _shareUrl ?? '',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontFamily: 'monospace',
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: _copied
                          ? Icon(
                              Icons.check,
                              key: const ValueKey('check'),
                              color: Colors.green,
                              size: 20,
                            )
                          : InkWell(
                              key: const ValueKey('copy'),
                              onTap: _copyLink,
                              borderRadius: BorderRadius.circular(4),
                              child: Icon(
                                Icons.copy,
                                size: 20,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _shareLink,
                  icon: const Icon(Icons.share, size: 18),
                  label: const Text('Share via...'),
                ),
              ),
            ] else ...[
              Text(
                'Generate a share link so friends can join your trip.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: _generating ? null : _generateCode,
                  icon: _generating
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add_link, size: 18),
                  label: Text(_generating ? 'Generating...' : 'Generate Link'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
