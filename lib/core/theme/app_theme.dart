import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final themeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.light);

class AppTheme {
  AppTheme._();

  static const mustard = Color(0xFFFFCF36);
  static const teal = Color(0xFF138A7D);
  static const cream = Color(0xFFFFF5C5);
  static const terraCotta = Color(0xFFE27D60);
  static const ink = Color(0xFF1D1B16);
  static const inkLight = Color(0xFF48473E);
  static const cardBorder = Color(0xFFE5E2D0);
  static const warmWhite = Color(0xFFFFFDF5);

  static const _lightColorScheme = ColorScheme(
    brightness: Brightness.light,
    primary: mustard,
    onPrimary: Color(0xFF322A00),
    primaryContainer: Color(0xFFFFE680),
    onPrimaryContainer: Color(0xFF322A00),
    secondary: teal,
    onSecondary: Colors.white,
    secondaryContainer: Color(0xFFB2DFDB),
    onSecondaryContainer: Color(0xFF0A3D37),
    tertiary: terraCotta,
    onTertiary: Colors.white,
    tertiaryContainer: Color(0xFFFFD0C2),
    onTertiaryContainer: Color(0xFF5C1F0E),
    error: Color(0xFFBA1A1A),
    onError: Colors.white,
    errorContainer: Color(0xFFFFDAD6),
    onErrorContainer: Color(0xFF410002),
    surface: cream,
    onSurface: ink,
    onSurfaceVariant: inkLight,
    outline: Color(0xFF7A7768),
    outlineVariant: cardBorder,
    surfaceContainerLow: warmWhite,
    surfaceContainerHighest: Color(0xFFF0EDD8),
    inverseSurface: Color(0xFF32302A),
    onInverseSurface: Color(0xFFF5F0E7),
    shadow: Colors.black,
    scrim: Colors.black,
  );

  static const _darkColorScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: mustard,
    onPrimary: Color(0xFF322A00),
    primaryContainer: Color(0xFF4D4000),
    onPrimaryContainer: Color(0xFFFFE680),
    secondary: Color(0xFF80CBC4),
    onSecondary: Color(0xFF003731),
    secondaryContainer: Color(0xFF0A3D37),
    onSecondaryContainer: Color(0xFFB2DFDB),
    tertiary: Color(0xFFFFB4A0),
    onTertiary: Color(0xFF5C1F0E),
    tertiaryContainer: Color(0xFF7A3522),
    onTertiaryContainer: Color(0xFFFFD0C2),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF93000A),
    onErrorContainer: Color(0xFFFFDAD6),
    surface: Color(0xFF16150F),
    onSurface: Color(0xFFE9E5D8),
    onSurfaceVariant: Color(0xFFCBC7B7),
    outline: Color(0xFF959283),
    outlineVariant: Color(0xFF48473E),
    surfaceContainerLow: Color(0xFF1E1D17),
    surfaceContainerHighest: Color(0xFF36342C),
    inverseSurface: Color(0xFFE9E5D8),
    onInverseSurface: Color(0xFF32302A),
    shadow: Colors.black,
    scrim: Colors.black,
  );

  static ThemeData get light => _buildTheme(_lightColorScheme);
  static ThemeData get dark => _buildTheme(_darkColorScheme);

  static ThemeData _buildTheme(ColorScheme colorScheme) {
    final isDark = colorScheme.brightness == Brightness.dark;

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      brightness: colorScheme.brightness,
      scaffoldBackgroundColor: colorScheme.surface,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: colorScheme.surface,
        foregroundColor: colorScheme.onSurface,
        titleTextStyle: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w800,
          color: colorScheme.onSurface,
          letterSpacing: -0.5,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(
            color: isDark ? colorScheme.outlineVariant : cardBorder,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        color: isDark ? colorScheme.surfaceContainerLow : warmWhite,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark
            ? colorScheme.surfaceContainerHighest.withAlpha(60)
            : Colors.white.withAlpha(200),
        contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: isDark ? colorScheme.outlineVariant : cardBorder,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: teal, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colorScheme.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colorScheme.error, width: 2),
        ),
        labelStyle: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 14),
        hintStyle: TextStyle(
          color: colorScheme.onSurfaceVariant.withAlpha(120),
          fontSize: 14,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: teal,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, letterSpacing: 0.3),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          foregroundColor: const Color(0xFF322A00),
          backgroundColor: mustard,
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          elevation: 0,
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: teal,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          side: BorderSide(color: isDark ? colorScheme.outlineVariant : teal.withAlpha(80)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: teal,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: mustard,
        foregroundColor: const Color(0xFF322A00),
        elevation: 6,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        extendedTextStyle: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: 0.3),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        side: BorderSide(color: isDark ? colorScheme.outlineVariant : cardBorder),
        padding: const EdgeInsets.symmetric(horizontal: 6),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: colorScheme.surface,
        selectedItemColor: teal,
        unselectedItemColor: colorScheme.onSurfaceVariant,
        type: BottomNavigationBarType.fixed,
        elevation: 0,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colorScheme.surface,
        indicatorColor: mustard.withAlpha(60),
        elevation: 0,
      ),
      dividerTheme: DividerThemeData(
        color: isDark ? colorScheme.outlineVariant : cardBorder,
        thickness: 0.5,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        backgroundColor: ink,
      ),
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        backgroundColor: isDark ? colorScheme.surfaceContainerLow : warmWhite,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        backgroundColor: isDark ? colorScheme.surfaceContainerLow : warmWhite,
      ),
      textTheme: const TextTheme(
        displayLarge: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -1.5),
        displayMedium: TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.5),
        displaySmall: TextStyle(fontWeight: FontWeight.w700),
        headlineLarge: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.5),
        headlineMedium: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.3),
        headlineSmall: TextStyle(fontWeight: FontWeight.w700),
        titleLarge: TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.3),
        titleMedium: TextStyle(fontWeight: FontWeight.w600, letterSpacing: -0.1),
        titleSmall: TextStyle(fontWeight: FontWeight.w600),
        bodyLarge: TextStyle(fontWeight: FontWeight.w400, letterSpacing: 0.15, height: 1.5),
        bodyMedium: TextStyle(fontWeight: FontWeight.w400, letterSpacing: 0.1, height: 1.4),
        bodySmall: TextStyle(fontWeight: FontWeight.w400, letterSpacing: 0.2, height: 1.3),
        labelLarge: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 0.5),
        labelMedium: TextStyle(fontWeight: FontWeight.w600, letterSpacing: 0.3),
        labelSmall: TextStyle(fontWeight: FontWeight.w600, letterSpacing: 0.3),
      ),
    );
  }
}
