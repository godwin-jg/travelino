import 'package:flutter/material.dart';
import 'package:travelino/core/theme/app_theme.dart';

/// Single source of truth for category-to-color mapping.
Color categoryColor(String? category) {
  return switch (category) {
    'temple' => AppTheme.terracotta,
    'mountain' => const Color(0xFF5C6BC0),
    'beach' => AppTheme.limeGreen,
    'waterfall' => const Color(0xFF00ACC1),
    'museum' => const Color(0xFF9B7DB8),
    'restaurant' => const Color(0xFFEF6C00),
    'hotel' => const Color(0xFF5C6BC0),
    'petrol_station' => const Color(0xFF78909C),
    'viewpoint' => const Color(0xFF0288D1),
    'park' => AppTheme.forestGreen,
    'cafe' => const Color(0xFF795548),
    'ev_station' => const Color(0xFF26A69A),
    'parking' => AppTheme.darkGreen,
    'market' => AppTheme.terracotta,
    _ => const Color(0xFF9CA3AF),
  };
}

/// Single source of truth for trip status colors.
Color tripStatusColor(String status) {
  return switch (status) {
    'active' => AppTheme.limeGreen,
    'planned' => AppTheme.terracotta,
    'completed' => AppTheme.dangerRed,
    _ => const Color(0xFF9CA3AF),
  };
}

/// Single source of truth for human-friendly trip status labels.
String tripStatusLabel(String status) {
  return switch (status) {
    'draft' => 'Planning',
    'planned' => 'Ready to Go',
    'active' => 'On the Road',
    'completed' => 'Done',
    _ => status,
  };
}

/// Single source of truth for trip status icons.
IconData tripStatusIcon(String status) {
  return switch (status) {
    'active' => Icons.navigation_rounded,
    'completed' => Icons.check_circle_rounded,
    'planned' => Icons.event_available_rounded,
    _ => Icons.edit_note_rounded,
  };
}
