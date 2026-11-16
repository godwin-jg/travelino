import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:travelino/core/theme/category_colors.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/shared/models/stop.dart';

class StopListTile extends StatelessWidget {
  const StopListTile({
    super.key,
    required this.stop,
    required this.listIndex,
    required this.currencyCode,
    required this.profileCurrencyCode,
    this.estimatedArrival,
    this.needsFuelStop = false,
    required this.onToggleSelection,
    required this.onDelete,
  });

  final Stop stop;
  final int listIndex;
  final DateTime? estimatedArrival;
  final bool needsFuelStop;
  final String currencyCode;
  final String profileCurrencyCode;
  final VoidCallback onToggleSelection;
  final VoidCallback onDelete;

  static const _categoryIcons = <String, IconData>{
    'temple': Icons.temple_hindu,
    'mountain': Icons.terrain,
    'beach': Icons.beach_access,
    'waterfall': Icons.water,
    'museum': Icons.museum,
    'restaurant': Icons.restaurant,
    'hotel': Icons.hotel,
    'petrol_station': Icons.local_gas_station,
    'viewpoint': Icons.panorama,
    'park': Icons.park,
    'market': Icons.storefront,
  };

  Future<bool> _confirmDelete(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove ${stop.name}?'),
        content: const Text(
          'The stop is deleted from this trip, along with whether you '
          'visited it. Untick it instead to just skip it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final icon = _categoryIcons[stop.category] ?? Icons.place;
    final iconColor = categoryColor(stop.category);
    final opacity = stop.isSelected ? 1.0 : 0.45;

    return Dismissible(
      key: ValueKey(stop.id),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.error.withAlpha(220),
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Icon(Icons.delete_outline_rounded, color: Colors.white, size: 22),
      ),
      // Deleting a stop also deletes its visit history and unlinks its
      // journal entries, and there's no undo, so confirm first.
      confirmDismiss: (_) => _confirmDelete(context),
      onDismissed: (_) => onDelete(),
      child: Material(
        type: MaterialType.transparency,
        child: Opacity(
          opacity: opacity,
          child: ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          leading: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 24,
                child: Checkbox(
                  value: stop.isSelected,
                  onChanged: (_) => onToggleSelection(),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: iconColor.withAlpha(30),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 18, color: iconColor),
              ),
            ],
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  stop.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (stop.isHiddenGem) ...[
                const SizedBox(width: 6),
                Icon(Icons.auto_awesome, size: 14, color: Colors.amber.shade700),
              ],
              if (needsFuelStop) ...[
                const SizedBox(width: 6),
                Icon(Icons.local_gas_station, size: 14, color: Colors.orange.shade700),
              ],
            ],
          ),
          subtitle: Row(
            children: [
              if (stop.category != null && stop.category!.isNotEmpty) ...[
                Text(
                  stop.category!.replaceAll('_', ' '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: iconColor,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (stop.entryFee > 0) ...[

                Text(
                  formatPrice(
                    stop.entryFee,
                    currencyCode: currencyCode,
                    profileCurrencyCode: profileCurrencyCode,
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (estimatedArrival != null)
                Text(
                  DateFormat.jm().format(estimatedArrival!),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              if (stop.estimatedDurationMinutes != null) ...[
                const SizedBox(width: 8),
                Icon(Icons.schedule, size: 12, color: colorScheme.onSurfaceVariant),
                const SizedBox(width: 2),
                Text(
                  '${stop.estimatedDurationMinutes}m',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
          trailing: ReorderableDragStartListener(
            index: listIndex,
            child: Icon(
              Icons.drag_handle,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        ),
      ),
    );
  }
}
