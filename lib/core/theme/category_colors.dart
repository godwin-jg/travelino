import 'package:flutter/material.dart';
import 'package:travelino/core/theme/app_theme.dart';

/// Single source of truth for category-to-color mapping.
Color categoryColor(String? category) {
  return switch (category) {
    'temple' => AppTheme.terraCotta,
    'mountain' => const Color(0xFF4CAF50),
    'beach' => AppTheme.teal,
    'waterfall' => const Color(0xFF5BA4CF),
    'museum' => const Color(0xFF9B7DB8),
    'restaurant' => AppTheme.terraCotta,
    'hotel' => AppTheme.teal,
    'petrol_station' => const Color(0xFF78909C),
    'viewpoint' => AppTheme.mustard,
    'park' => const Color(0xFF66BB6A),
    'cafe' => const Color(0xFF795548),
    'ev_station' => const Color(0xFF4CAF50),
    'parking' => const Color(0xFF5BA4CF),
    'market' => AppTheme.terraCotta,
    _ => const Color(0xFF9CA3AF),
  };
}

/// Single source of truth for trip status colors.
Color tripStatusColor(String status) {
  return switch (status) {
    'active' => AppTheme.teal,
    'planned' => const Color(0xFF3B82F6),
    'completed' => AppTheme.terraCotta,
    _ => const Color(0xFF9CA3AF),
  };
}
