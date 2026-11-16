import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:travelino/shared/models/journal_entry.dart';

class JournalEntryTile extends StatefulWidget {
  const JournalEntryTile({
    super.key,
    required this.entry,
    this.stopName,
    required this.isLast,
    this.generatingSummary = false,
    this.onGenerateSummary,
    this.onEditSummary,
    this.onEdit,
    this.onDelete,
    this.onReportSummary,
  });

  final JournalEntry entry;
  final String? stopName;
  final bool isLast;

  /// An AI summary for this entry is being generated.
  final bool generatingSummary;
  final VoidCallback? onGenerateSummary;
  final VoidCallback? onEditSummary;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  /// Reports the entry's AI summary (Play AI-generated content policy).
  /// Offered to everyone who can see the summary, not only editors.
  final VoidCallback? onReportSummary;

  @override
  State<JournalEntryTile> createState() => _JournalEntryTileState();
}

class _JournalEntryTileState extends State<JournalEntryTile> {
  bool _expanded = false;

  static const _typeColors = {
    'visit': Color(0xFF4CAF50),
    'photo': Color(0xFF2196F3),
    'note': Color(0xFFFF9800),
    'milestone': Color(0xFFFFD700),
  };

  static const _typeIcons = {
    'visit': Icons.location_on,
    'photo': Icons.camera_alt,
    'note': Icons.edit_note,
    'milestone': Icons.star,
  };

  Color get _color => _typeColors[widget.entry.entryType] ?? Colors.grey;
  IconData get _icon =>
      _typeIcons[widget.entry.entryType] ?? Icons.circle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final timeFormat = DateFormat('h:mm a');
    final dateFormat = DateFormat('MMM d');

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 40,
            child: Column(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: _color,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: _color.withValues(alpha: 0.4),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Icon(_icon, color: Colors.white, size: 16),
                ),
                if (!widget.isLast)
                  Expanded(
                    child: Container(
                      width: 2,
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      color: _color.withValues(alpha: 0.3),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: GestureDetector(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Card(
                margin: const EdgeInsets.only(bottom: 12),
                elevation: _expanded ? 3 : 1,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: _color.withValues(alpha: 0.2),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            dateFormat.format(widget.entry.recordedAt),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            timeFormat.format(widget.entry.recordedAt),
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: _color.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              widget.entry.entryType.toUpperCase(),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: _color,
                                fontWeight: FontWeight.w700,
                                fontSize: 10,
                              ),
                            ),
                          ),
                          if (widget.onEdit != null ||
                              widget.onEditSummary != null ||
                              widget.onDelete != null ||
                              widget.onReportSummary != null)
                            PopupMenuButton<String>(
                              iconSize: 16,
                              padding: EdgeInsets.zero,
                              onSelected: (value) {
                                if (value == 'edit') widget.onEdit?.call();
                                if (value == 'edit_summary') widget.onEditSummary?.call();
                                if (value == 'delete') widget.onDelete?.call();
                                if (value == 'report_summary') {
                                  widget.onReportSummary?.call();
                                }
                              },
                              itemBuilder: (_) => [
                                if (widget.onEdit != null)
                                  const PopupMenuItem(
                                    value: 'edit',
                                    child: Row(
                                      children: [
                                        Icon(Icons.edit_outlined, size: 16),
                                        SizedBox(width: 8),
                                        Text('Edit Content'),
                                      ],
                                    ),
                                  ),
                                if (widget.onEditSummary != null)
                                  const PopupMenuItem(
                                    value: 'edit_summary',
                                    child: Row(
                                      children: [
                                        Icon(Icons.notes, size: 16),
                                        SizedBox(width: 8),
                                        Text('Edit Summary'),
                                      ],
                                    ),
                                  ),
                                if (widget.onReportSummary != null)
                                  const PopupMenuItem(
                                    value: 'report_summary',
                                    child: Row(
                                      children: [
                                        Icon(Icons.flag_outlined, size: 16),
                                        SizedBox(width: 8),
                                        Text('Report AI summary'),
                                      ],
                                    ),
                                  ),
                                if (widget.onDelete != null)
                                  const PopupMenuItem(
                                    value: 'delete',
                                    child: Row(
                                      children: [
                                        Icon(Icons.delete_outline, size: 16, color: Colors.red),
                                        SizedBox(width: 8),
                                        Text('Delete', style: TextStyle(color: Colors.red)),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                        ],
                      ),
                      if (widget.stopName != null) ...[
                        const SizedBox(height: 4),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.place_rounded,
                              size: 14,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                widget.stopName!,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ] else if (widget.entry.lat != null && widget.entry.lng != null) ...[
                        const SizedBox(height: 4),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.location_on_outlined,
                              size: 14,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                '${widget.entry.lat!.toStringAsFixed(4)}, ${widget.entry.lng!.toStringAsFixed(4)}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 8),
                      _buildContent(theme),
                      if (widget.entry.aiSummary != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          widget.entry.aiSummary!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontStyle: FontStyle.italic,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          maxLines: _expanded ? null : 2,
                          overflow: _expanded ? null : TextOverflow.ellipsis,
                        ),
                      ],
                      if (widget.entry.aiSummary == null &&
                          (widget.onGenerateSummary != null ||
                              widget.generatingSummary ||
                              widget.onEditSummary != null)) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            if (widget.onGenerateSummary != null || widget.generatingSummary)
                              SizedBox(
                                height: 28,
                                child: TextButton.icon(
                                  onPressed: widget.onGenerateSummary,
                                  icon: widget.generatingSummary
                                      ? const SizedBox(
                                          width: 12,
                                          height: 12,
                                          child: CircularProgressIndicator(strokeWidth: 1.5),
                                        )
                                      : const Icon(Icons.auto_awesome, size: 14),
                                  label: Text(
                                    widget.generatingSummary
                                        ? 'Generating...'
                                        : 'Generate AI Summary',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 8),
                                  ),
                                ),
                              ),
                            if ((widget.onGenerateSummary != null || widget.generatingSummary) &&
                                widget.onEditSummary != null)
                              const SizedBox(width: 8),
                            if (widget.onEditSummary != null)
                              SizedBox(
                                height: 28,
                                child: OutlinedButton.icon(
                                  onPressed: widget.onEditSummary,
                                  icon: const Icon(Icons.edit, size: 14),
                                  label: const Text(
                                    'Write Summary',
                                    style: TextStyle(fontSize: 11),
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 8),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContent(ThemeData theme) {
    switch (widget.entry.entryType) {
      case 'visit':
        return Text(
          widget.entry.content ?? 'Visited a stop',
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w500,
          ),
          maxLines: _expanded ? null : 2,
          overflow: _expanded ? null : TextOverflow.ellipsis,
        );

      case 'photo':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.entry.photoUrl != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: CachedNetworkImage(
                  imageUrl: widget.entry.photoUrl!,
                  height: _expanded ? 200 : 80,
                  width: double.infinity,
                  fit: BoxFit.cover,
                  placeholder: (context, url) => Container(
                    height: _expanded ? 200 : 80,
                    color: Colors.grey.shade200,
                    child: const Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                  errorWidget: (context, url, error) => Container(
                    height: _expanded ? 200 : 80,
                    color: Colors.grey.shade200,
                    child: const Icon(Icons.broken_image),
                  ),
                ),
              ),
            if (widget.entry.content != null) ...[
              const SizedBox(height: 6),
              Text(
                widget.entry.content!,
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        );

      case 'note':
        return Text(
          widget.entry.content ?? '',
          style: theme.textTheme.bodyMedium,
          maxLines: _expanded ? null : 3,
          overflow: _expanded ? null : TextOverflow.ellipsis,
        );

      case 'milestone':
        return Row(
          children: [
            Icon(Icons.emoji_events, color: _typeColors['milestone'], size: 20),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                widget.entry.content ?? 'Milestone reached!',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );

      default:
        return Text(
          widget.entry.content ?? '',
          style: theme.textTheme.bodyMedium,
        );
    }
  }
}
