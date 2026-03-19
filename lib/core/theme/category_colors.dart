import 'package:flutter/material.dart';
import 'package:travelino/core/theme/app_theme.dart';

/// Single source of truth for category-to-color mapping.
Color categoryColor(String? category) {
  return switch (category) {
    'temple' => AppTheme.dangerRed,
    'mountain' => const Color(0xFF4CAF50),
    'beach' => AppTheme.limeGreen,
    'waterfall' => AppTheme.forestGreen,
    'museum' => const Color(0xFF9B7DB8),
    'restaurant' => AppTheme.dangerRed,
    'hotel' => AppTheme.limeGreen,
    'petrol_station' => const Color(0xFF78909C),
    'viewpoint' => AppTheme.softGreen,
    'park' => const Color(0xFF66BB6A),
    'cafe' => const Color(0xFF795548),
    'ev_station' => const Color(0xFF4CAF50),
    'parking' => AppTheme.darkGreen,
    'market' => AppTheme.dangerRed,
    _ => const Color(0xFF9CA3AF),
  };
}

/// Single source of truth for trip status colors.
Color tripStatusColor(String status) {
  return switch (status) {
    'active' => AppTheme.limeGreen,
    'planned' => const Color(0xFF3B82F6),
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
