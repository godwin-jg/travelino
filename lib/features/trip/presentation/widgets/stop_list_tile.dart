import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:travelino/shared/models/stop.dart';

class StopListTile extends StatelessWidget {
  const StopListTile({
    super.key,
    required this.stop,
    this.estimatedArrival,
    this.needsFuelStop = false,
    required this.onToggleSelection,
    required this.onDelete,
  });

  final Stop stop;
  final DateTime? estimatedArrival;
  final bool needsFuelStop;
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

  static const _categoryColors = <String, Color>{
    'temple': Colors.orange,
    'mountain': Colors.brown,
    'beach': Colors.cyan,
    'waterfall': Colors.blue,
    'museum': Colors.purple,
    'restaurant': Colors.red,
    'hotel': Colors.indigo,
    'petrol_station': Colors.amber,
    'viewpoint': Colors.teal,
    'park': Colors.green,
    'market': Colors.pink,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final icon = _categoryIcons[stop.category] ?? Icons.place;
    final iconColor = _categoryColors[stop.category] ?? colorScheme.primary;
    final opacity = stop.isSelected ? 1.0 : 0.45;

    return Dismissible(
      key: ValueKey(stop.id),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        color: Colors.red,
        child: const Icon(Icons.delete_outline, color: Colors.white),
      ),
      confirmDismiss: (_) async {
        onDelete();
        return false;
      },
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
              if (stop.entryFee > 0) ...[
                Text(
                  '₹${stop.entryFee.toStringAsFixed(0)}',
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
            index: stop.orderIndex,
            child: Icon(
              Icons.drag_handle,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
