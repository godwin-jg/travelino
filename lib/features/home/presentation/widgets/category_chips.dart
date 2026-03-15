import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';

class CategoryChips extends ConsumerWidget {
  const CategoryChips({super.key});

  static const _categoryIcons = <String, IconData>{
    'temple': Icons.temple_hindu,
    'mountain': Icons.terrain,
    'beach': Icons.beach_access,
    'waterfall': Icons.water,
    'museum': Icons.museum,
    'restaurant': Icons.restaurant,
    'cafe': Icons.local_cafe,
    'hotel': Icons.hotel,
    'petrol_station': Icons.local_gas_station,
    'ev_station': Icons.ev_station,
    'parking': Icons.local_parking,
    'viewpoint': Icons.panorama,
    'park': Icons.park,
    'market': Icons.store,
    'other': Icons.place,
  };

  String _formatLabel(String category) {
    return category
        .split('_')
        .map((w) => w[0].toUpperCase() + w.substring(1))
        .join(' ');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(selectedCategoriesProvider);
    final colorScheme = Theme.of(context).colorScheme;

    return SizedBox(
      height: 48,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: AppConstants.categories.length,
        separatorBuilder: (context, index) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final category = AppConstants.categories[index];
          final isSelected = selected.contains(category);
          final icon = _categoryIcons[category] ?? Icons.place;

          return FilterChip(
            selected: isSelected,
            showCheckmark: false,
            avatar: CircleAvatar(
              radius: 14,
              backgroundColor: isSelected
                  ? colorScheme.primary.withAlpha(40)
                  : colorScheme.surfaceContainerHighest,
              child: Icon(
                icon,
                size: 16,
                color: isSelected
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant,
              ),
            ),
            label: Text(_formatLabel(category)),
            selectedColor: colorScheme.primaryContainer,
            onSelected: (_) {
              final current = List<String>.from(selected);
              if (isSelected) {
                current.remove(category);
              } else {
                current.add(category);
              }
              ref.read(selectedCategoriesProvider.notifier).state = current;
            },
          );
        },
      ),
    );
  }
}
