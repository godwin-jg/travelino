import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final themeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.light);

class AppTheme {
  AppTheme._();

  // Brand palette — muted and warm
  static const teal = Color(0xFF138A7D);
  static const mustard = Color(0xFFE8B730);
  static const terraCotta = Color(0xFFD9705B);
  static const ink = Color(0xFF1A1A1A);
  static const inkLight = Color(0xFF6B6B6B);

  // Neutrals
  static const _surfaceLight = Color(0xFFFAFAF8);
  static const _cardLight = Colors.white;
  static const _borderLight = Color(0xFFECECE8);
  static const _surfaceDark = Color(0xFF121212);
  static const _cardDark = Color(0xFF1E1E1E);
  static const _borderDark = Color(0xFF2C2C2C);

  static const _lightColorScheme = ColorScheme(
    brightness: Brightness.light,
    primary: teal,
    onPrimary: Colors.white,
    primaryContainer: Color(0xFFE0F2F0),
    onPrimaryContainer: Color(0xFF0A3D37),
    secondary: mustard,
    onSecondary: Color(0xFF322A00),
    secondaryContainer: Color(0xFFFFF3D0),
    onSecondaryContainer: Color(0xFF322A00),
    tertiary: terraCotta,
    onTertiary: Colors.white,
    tertiaryContainer: Color(0xFFFFE0D8),
    onTertiaryContainer: Color(0xFF5C1F0E),
    error: Color(0xFFD32F2F),
    onError: Colors.white,
    errorContainer: Color(0xFFFFE0E0),
    onErrorContainer: Color(0xFF690005),
    surface: _surfaceLight,
    onSurface: ink,
    onSurfaceVariant: inkLight,
    outline: Color(0xFFBBBBB5),
    outlineVariant: _borderLight,
    surfaceContainerLow: _cardLight,
    surfaceContainerHighest: Color(0xFFF2F2EE),
    inverseSurface: Color(0xFF2E2E2E),
    onInverseSurface: Color(0xFFF5F5F2),
    shadow: Colors.black,
    scrim: Colors.black,
  );

  static const _darkColorScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFF4DB6AC),
    onPrimary: Color(0xFF003731),
    primaryContainer: Color(0xFF0A3D37),
    onPrimaryContainer: Color(0xFFB2DFDB),
    secondary: Color(0xFFFFD54F),
    onSecondary: Color(0xFF322A00),
    secondaryContainer: Color(0xFF4D4000),
    onSecondaryContainer: Color(0xFFFFE680),
    tertiary: Color(0xFFFFAB91),
    onTertiary: Color(0xFF5C1F0E),
    tertiaryContainer: Color(0xFF7A3522),
    onTertiaryContainer: Color(0xFFFFD0C2),
    error: Color(0xFFEF9A9A),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF93000A),
    onErrorContainer: Color(0xFFFFDAD6),
    surface: _surfaceDark,
    onSurface: Color(0xFFE8E8E4),
    onSurfaceVariant: Color(0xFFA0A09A),
    outline: Color(0xFF6B6B65),
    outlineVariant: _borderDark,
    surfaceContainerLow: _cardDark,
    surfaceContainerHighest: Color(0xFF2A2A28),
    inverseSurface: Color(0xFFE8E8E4),
    onInverseSurface: Color(0xFF2E2E2E),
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
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: borderColor),
        ),
        clipBehavior: Clip.antiAlias,
        color: cardColor,
      ),

      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? cs.surfaceContainerHighest.withAlpha(60) : cs.surfaceContainerHighest.withAlpha(80),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: borderColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cs.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cs.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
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
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          elevation: 0,
        ),
      ),

      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          foregroundColor: cs.onPrimary,
          backgroundColor: cs.primary,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          elevation: 0,
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),

      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: cs.primary,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          side: BorderSide(color: cs.primary.withAlpha(100)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),

      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: cs.primary,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),

      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: cs.primary,
        foregroundColor: cs.onPrimary,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        extendedTextStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),

      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        side: BorderSide(color: borderColor),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        selectedColor: cs.primary.withAlpha(30),
        labelStyle: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: cs.onSurface,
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
        indicatorColor: cs.primary.withAlpha(30),
        elevation: 0,
      ),

      dividerTheme: DividerThemeData(
        color: borderColor,
        thickness: 0.5,
      ),

      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        backgroundColor: isDark ? const Color(0xFF2A2A28) : ink,
      ),

      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        backgroundColor: cardColor,
      ),

      bottomSheetTheme: BottomSheetThemeData(
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        backgroundColor: cardColor,
      ),

      textTheme: const TextTheme(
        displayLarge: TextStyle(fontWeight: FontWeight.w700, letterSpacing: -1),
        displayMedium: TextStyle(fontWeight: FontWeight.w600, letterSpacing: -0.5),
        displaySmall: TextStyle(fontWeight: FontWeight.w600),
        headlineLarge: TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.5),
        headlineMedium: TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.3),
        headlineSmall: TextStyle(fontWeight: FontWeight.w600),
        titleLarge: TextStyle(fontWeight: FontWeight.w600, letterSpacing: -0.2),
        titleMedium: TextStyle(fontWeight: FontWeight.w600),
        titleSmall: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        bodyLarge: TextStyle(fontWeight: FontWeight.w400, height: 1.5),
        bodyMedium: TextStyle(fontWeight: FontWeight.w400, height: 1.4),
        bodySmall: TextStyle(fontWeight: FontWeight.w400, height: 1.3, fontSize: 12),
        labelLarge: TextStyle(fontWeight: FontWeight.w600),
        labelMedium: TextStyle(fontWeight: FontWeight.w500),
        labelSmall: TextStyle(fontWeight: FontWeight.w500, fontSize: 11),
      ),
    );
  }
}
