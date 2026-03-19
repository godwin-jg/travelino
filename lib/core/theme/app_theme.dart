import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final themeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.light);

class AppTheme {
  AppTheme._();

  // Brand palette — Natural & Crisp
  static const limeGreen = Color(0xFFC0D92A); // Main vibrant action color
  static const darkGreen = Color(0xFF122816); // Main brand/text color
  static const forestGreen = Color(0xFF2E4D2E); // Secondary deep green for routes
  static const softGreen = Color(0xFFD3E4C6); // Light green for cards
  static const cream = Color(0xFFF4F1E1); // Overall background
  static const creamDarker = Color(0xFFE8E4D1); // For accents/borders
  static const terracotta = Color(0xFFD97B58); // New selection/accent color
  static const dangerRed = Color(0xFFD95B5B);

  // Neutrals
  static const _surfaceLight = cream;
  static const _cardLight = Colors.white;
  static const _borderLight = creamDarker;
  static const _surfaceDark = Color(0xFF0C140E);
  static const _cardDark = Color(0xFF16251A);
  static const _borderDark = Color(0xFF2A3D2F);

  static const _lightColorScheme = ColorScheme(
    brightness: Brightness.light,
    primary: limeGreen,
    onPrimary: darkGreen,
    primaryContainer: softGreen,
    onPrimaryContainer: darkGreen,
    secondary: darkGreen,
    onSecondary: Colors.white,
    secondaryContainer: Color(0xFF28402D),
    onSecondaryContainer: Colors.white,
    tertiary: Color(0xFF4A6B53),
    onTertiary: Colors.white,
    tertiaryContainer: Color(0xFFCBE0D1),
    onTertiaryContainer: darkGreen,
    error: dangerRed,
    onError: Colors.white,
    errorContainer: Color(0xFFFFDAD6),
    onErrorContainer: Color(0xFF410002),
    surface: _surfaceLight,
    onSurface: darkGreen,
    onSurfaceVariant: Color(0xFF4C5E50),
    outline: Color(0xFF9EAFA2),
    outlineVariant: _borderLight,
    surfaceContainerLow: _cardLight,
    surfaceContainerHighest: creamDarker,
    inverseSurface: darkGreen,
    onInverseSurface: cream,
    shadow: Colors.black,
    scrim: Colors.black,
  );

  static const _darkColorScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: limeGreen,
    onPrimary: darkGreen,
    primaryContainer: Color(0xFF4C5E20),
    onPrimaryContainer: limeGreen,
    secondary: Color(0xFF8FB399),
    onSecondary: darkGreen,
    secondaryContainer: darkGreen,
    onSecondaryContainer: Color(0xFFCBE0D1),
    tertiary: Color(0xFFA5CBB2),
    onTertiary: darkGreen,
    tertiaryContainer: Color(0xFF28402D),
    onTertiaryContainer: Color(0xFFCBE0D1),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF93000A),
    onErrorContainer: Color(0xFFFFDAD6),
    surface: _surfaceDark,
    onSurface: Color(0xFFE2E3DD),
    onSurfaceVariant: Color(0xFFBFC9C0),
    outline: Color(0xFF8A938C),
    outlineVariant: _borderDark,
    surfaceContainerLow: _cardDark,
    surfaceContainerHighest: Color(0xFF243628),
    inverseSurface: Color(0xFFE2E3DD),
    onInverseSurface: Color(0xFF2E312F),
    shadow: Colors.black,
    scrim: Colors.black,
  );

  static ThemeData get light => _buildTheme(_lightColorScheme);
  static ThemeData get dark => _buildTheme(_darkColorScheme);

  static ThemeData _buildTheme(ColorScheme cs) {
    final isDark = cs.brightness == Brightness.dark;
    final borderColor = isDark ? _borderDark : _borderLight;
    final cardColor = isDark ? _cardDark : _cardLight;

    return ThemeData(
      useMaterial3: true,
      colorScheme: cs,
      brightness: cs.brightness,
      scaffoldBackgroundColor: cs.surface,

      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: cs.surface,
        foregroundColor: cs.onSurface,
        titleTextStyle: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: cs.onSurface,
          letterSpacing: -0.3,
        ),
      ),

      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: borderColor),
        ),
        clipBehavior: Clip.antiAlias,
        color: cardColor,
      ),

      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? cs.surfaceContainerHighest.withAlpha(60) : _surfaceLight,
        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(20),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(20),
          borderSide: BorderSide(color: borderColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(20),
          borderSide: BorderSide(color: cs.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(20),
          borderSide: BorderSide(color: cs.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(20),
          borderSide: BorderSide(color: cs.error, width: 1.5),
        ),
        hintStyle: TextStyle(
          color: cs.onSurfaceVariant.withAlpha(140),
          fontSize: 15,
          fontWeight: FontWeight.w400,
        ),
      ),

      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: cs.primary,
          foregroundColor: cs.onPrimary,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          elevation: 0,
        ),
      ),

      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          foregroundColor: cs.onPrimary,
          backgroundColor: cs.primary,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
          elevation: 0,
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
      ),

      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: cs.onSurface,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
          side: BorderSide(color: borderColor, width: 1.5),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),

      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: cs.onSurface,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),

      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: cs.secondary,
        foregroundColor: cs.onSecondary,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        extendedTextStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),

      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
        side: BorderSide(color: borderColor),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        selectedColor: cs.primary,
        checkmarkColor: cs.onPrimary,
        labelStyle: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: cs.onSurface,
        ),
        secondaryLabelStyle: TextStyle(
          color: cs.onPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),

      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: cs.surface,
        selectedItemColor: cs.primary,
        unselectedItemColor: cs.onSurfaceVariant,
        type: BottomNavigationBarType.fixed,
        elevation: 0,
      ),

      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: cs.surface,
        indicatorColor: cs.primary.withAlpha(50),
        elevation: 0,
      ),

      dividerTheme: DividerThemeData(
        color: borderColor,
        thickness: 0.5,
      ),

      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        backgroundColor: isDark ? const Color(0xFF243628) : darkGreen,
        contentTextStyle: const TextStyle(color: Colors.white),
      ),

      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        backgroundColor: cardColor,
      ),

      bottomSheetTheme: BottomSheetThemeData(
        showDragHandle: true,
        dragHandleColor: borderColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        backgroundColor: cardColor,
      ),

      textTheme: TextTheme(
        displayLarge: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: -1.5),
        displayMedium: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: -1.0),
        displaySmall: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.5),
        headlineLarge: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.5),
        headlineMedium: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.3),
        headlineSmall: const TextStyle(fontWeight: FontWeight.w700),
        titleLarge: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.2),
        titleMedium: const TextStyle(fontWeight: FontWeight.w600),
        titleSmall: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        bodyLarge: const TextStyle(fontWeight: FontWeight.w500, height: 1.5),
        bodyMedium: const TextStyle(fontWeight: FontWeight.w500, height: 1.4),
        bodySmall: const TextStyle(fontWeight: FontWeight.w500, height: 1.3, fontSize: 12),
        labelLarge: const TextStyle(fontWeight: FontWeight.w700),
        labelMedium: const TextStyle(fontWeight: FontWeight.w600),
        labelSmall: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11),
      ),
    );
  }
}
