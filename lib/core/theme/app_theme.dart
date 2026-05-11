import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/ui/radii.dart';
import 'package:travelino/core/ui/spacing.dart';

final themeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.light);

class AppTheme {
  AppTheme._();

  // -------------------------------------------------------------------------
  // Brand palette.
  //
  // The app now leans into a Maps-inspired travel palette:
  // crisp blue for primary actions, deep slate for structure, soft sky
  // surfaces for emphasis, and a warm terracotta accent for travel energy.
  // -------------------------------------------------------------------------
  static const limeGreen = Color(0xFF1A73E8);
  static const darkGreen = Color(0xFF202124);
  static const forestGreen = Color(0xFF00897B);
  static const softGreen = Color(0xFFE8F0FE);
  static const cream = Color(0xFFF4F1E1);
  static const creamDarker = Color(0xFFE8E4D1);
  static const terracotta = Color(0xFFE37400);
  static const dangerRed = Color(0xFFD93025);

  // -------------------------------------------------------------------------
  // Google Maps-aligned neutrals.
  //
  // Light mode uses true white surfaces (instead of cream) for crispness and
  // visual alignment with the map canvas. Borders are a neutral grey that
  // mirrors Google Maps' own dividers. This is the most impactful change for
  // the "feels like Google Maps" goal without losing brand color.
  // -------------------------------------------------------------------------
  static const _lightSurface = Color(0xFFFFFFFF); // pure white
  static const _lightSurfaceDim = Color(0xFFF7F8F9); // subtle app background
  static const _lightCard = Color(0xFFFFFFFF);
  static const _lightBorder = Color(0xFFE3E5E8);
  static const _lightBorderSoft = Color(0xFFEEF0F2);
  static const _lightOnSurface = Color(0xFF1F2124);
  static const _lightOnSurfaceVariant = Color(0xFF5F6368);

  // Dark mode follows Google Maps' deep neutral greys.
  static const _darkSurface = Color(0xFF17191C);
  static const _darkSurfaceDim = Color(0xFF0F1114);
  static const _darkCard = Color(0xFF22262A);
  static const _darkBorder = Color(0xFF32363B);
  static const _darkBorderSoft = Color(0xFF272B30);
  static const _darkOnSurface = Color(0xFFE8EAED);
  static const _darkOnSurfaceVariant = Color(0xFFA8ADB3);

  static const _lightColorScheme = ColorScheme(
    brightness: Brightness.light,
    primary: limeGreen,
    onPrimary: Colors.white,
    primaryContainer: softGreen,
    onPrimaryContainer: darkGreen,
    secondary: forestGreen,
    onSecondary: Colors.white,
    secondaryContainer: Color(0xFFDDF3F0),
    onSecondaryContainer: Color(0xFF0F3D38),
    tertiary: terracotta,
    onTertiary: Colors.white,
    tertiaryContainer: Color(0xFFFFE8D2),
    onTertiaryContainer: Color(0xFF6D3B00),
    error: dangerRed,
    onError: Colors.white,
    errorContainer: Color(0xFFFBE9E9),
    onErrorContainer: Color(0xFF611C1C),
    surface: _lightSurface,
    onSurface: _lightOnSurface,
    surfaceDim: _lightSurfaceDim,
    surfaceBright: _lightSurface,
    surfaceContainerLowest: _lightSurface,
    surfaceContainerLow: _lightCard,
    surfaceContainer: _lightSurfaceDim,
    surfaceContainerHigh: Color(0xFFF1F3F5),
    surfaceContainerHighest: Color(0xFFEAECEF),
    onSurfaceVariant: _lightOnSurfaceVariant,
    outline: _lightBorder,
    outlineVariant: _lightBorderSoft,
    inverseSurface: _darkSurface,
    onInverseSurface: _darkOnSurface,
    inversePrimary: softGreen,
    shadow: Colors.black,
    scrim: Colors.black,
  );

  static const _darkColorScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: limeGreen,
    onPrimary: Colors.white,
    primaryContainer: Color(0xFF174EA6),
    onPrimaryContainer: Color(0xFFD2E3FC),
    secondary: Color(0xFF72D4C8),
    onSecondary: Color(0xFF0F3D38),
    secondaryContainer: Color(0xFF144B44),
    onSecondaryContainer: Color(0xFFDDF3F0),
    tertiary: Color(0xFFFFB870),
    onTertiary: Color(0xFF5B3200),
    tertiaryContainer: Color(0xFF6D3B00),
    onTertiaryContainer: Color(0xFFFFDDB9),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF4F1515),
    onErrorContainer: Color(0xFFFBE9E9),
    surface: _darkSurface,
    onSurface: _darkOnSurface,
    surfaceDim: _darkSurfaceDim,
    surfaceBright: Color(0xFF2B2F33),
    surfaceContainerLowest: _darkSurfaceDim,
    surfaceContainerLow: _darkCard,
    surfaceContainer: Color(0xFF1C1F22),
    surfaceContainerHigh: Color(0xFF2B2F33),
    surfaceContainerHighest: Color(0xFF32363B),
    onSurfaceVariant: _darkOnSurfaceVariant,
    outline: _darkBorder,
    outlineVariant: _darkBorderSoft,
    inverseSurface: _lightSurface,
    onInverseSurface: _lightOnSurface,
    inversePrimary: softGreen,
    shadow: Colors.black,
    scrim: Colors.black,
  );

  static ThemeData get light => _buildTheme(_lightColorScheme);
  static ThemeData get dark => _buildTheme(_darkColorScheme);

  static ThemeData _buildTheme(ColorScheme cs) {
    final isDark = cs.brightness == Brightness.dark;

    return ThemeData(
      useMaterial3: true,
      colorScheme: cs,
      brightness: cs.brightness,
      scaffoldBackgroundColor: cs.surfaceDim,

      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: cs.surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: cs.onSurface,
        titleTextStyle: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: cs.onSurface,
          letterSpacing: -0.3,
        ),
        iconTheme: IconThemeData(color: cs.onSurface, size: 22),
      ),

      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadii.brLg,
          side: BorderSide(color: cs.outline),
        ),
        clipBehavior: Clip.antiAlias,
        color: cs.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
      ),

      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark
            ? cs.surfaceContainerLow
            : cs.surfaceContainer,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md + 2,
        ),
        border: OutlineInputBorder(
          borderRadius: AppRadii.brMd,
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: AppRadii.brMd,
          borderSide: BorderSide(color: cs.outline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: AppRadii.brMd,
          borderSide: BorderSide(color: cs.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: AppRadii.brMd,
          borderSide: BorderSide(color: cs.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: AppRadii.brMd,
          borderSide: BorderSide(color: cs.error, width: 1.5),
        ),
        hintStyle: TextStyle(
          color: cs.onSurfaceVariant.withValues(alpha: 0.6),
          fontSize: 15,
          fontWeight: FontWeight.w400,
        ),
      ),

      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: cs.primary,
          foregroundColor: cs.onPrimary,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xl,
            vertical: AppSpacing.md + 2,
          ),
          shape: RoundedRectangleBorder(borderRadius: AppRadii.brPill),
          textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
          elevation: 0,
        ),
      ),

      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          foregroundColor: cs.onPrimary,
          backgroundColor: cs.primary,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xl,
            vertical: AppSpacing.md + 2,
          ),
          shape: RoundedRectangleBorder(borderRadius: AppRadii.brPill),
          elevation: 0,
          textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
        ),
      ),

      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: cs.onSurface,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xl,
            vertical: AppSpacing.md + 2,
          ),
          shape: RoundedRectangleBorder(borderRadius: AppRadii.brPill),
          side: BorderSide(color: cs.outline, width: 1.2),
          textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
        ),
      ),

      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: cs.primary,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm + 2,
          ),
          textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
        ),
      ),

      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: cs.surfaceContainerLow,
        foregroundColor: cs.onSurface,
        elevation: 3,
        focusElevation: 3,
        hoverElevation: 3,
        highlightElevation: 3,
        shape: RoundedRectangleBorder(borderRadius: AppRadii.brLg),
        extendedTextStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),

      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: AppRadii.brPill),
        side: BorderSide(color: cs.outline),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm + 2,
        ),
        backgroundColor: cs.surface,
        selectedColor: cs.primary,
        checkmarkColor: cs.onPrimary,
        labelStyle: TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          color: cs.onSurface,
        ),
        secondaryLabelStyle: TextStyle(
          color: cs.onPrimary,
          fontWeight: FontWeight.w600,
          fontSize: 13.5,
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
        indicatorColor: cs.primary.withValues(alpha: 0.2),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),

      dividerTheme: DividerThemeData(
        color: cs.outlineVariant,
        thickness: 1,
        space: 1,
      ),

      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: AppRadii.brMd),
        // Keep snackbars clear of sticky bottom CTAs / nav bars.
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
        backgroundColor: isDark ? const Color(0xFF2B2F33) : darkGreen,
        contentTextStyle: const TextStyle(color: Colors.white),
      ),

      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(borderRadius: AppRadii.brXl),
        backgroundColor: cs.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
      ),

      bottomSheetTheme: BottomSheetThemeData(
        showDragHandle: true,
        dragHandleColor: cs.outline,
        shape: const RoundedRectangleBorder(
          borderRadius: AppRadii.brTopXxl,
        ),
        backgroundColor: cs.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: cs.surfaceContainerLow,
      ),

      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: isDark ? cs.surfaceContainerHigh : darkGreen,
          borderRadius: AppRadii.brSm,
        ),
        textStyle: const TextStyle(color: Colors.white, fontSize: 12),
      ),

      textTheme: TextTheme(
        displayLarge: const TextStyle(
            fontWeight: FontWeight.w900, letterSpacing: -2.0, height: 1.1),
        displayMedium: const TextStyle(
            fontWeight: FontWeight.w800, letterSpacing: -1.2, height: 1.15),
        displaySmall: const TextStyle(
            fontWeight: FontWeight.w800, letterSpacing: -0.8, height: 1.2),
        headlineLarge: const TextStyle(
            fontWeight: FontWeight.w800, letterSpacing: -0.5, height: 1.2),
        headlineMedium: const TextStyle(
            fontWeight: FontWeight.w700, letterSpacing: -0.3, height: 1.25),
        headlineSmall: const TextStyle(
            fontWeight: FontWeight.w700, letterSpacing: -0.2, height: 1.3),
        titleLarge: const TextStyle(
            fontWeight: FontWeight.w700, letterSpacing: -0.2, height: 1.3),
        titleMedium: const TextStyle(
            fontWeight: FontWeight.w600, letterSpacing: -0.1, height: 1.35),
        titleSmall: const TextStyle(
            fontWeight: FontWeight.w600, fontSize: 14, letterSpacing: 0, height: 1.4),
        bodyLarge: const TextStyle(
            fontWeight: FontWeight.w500, height: 1.5, letterSpacing: 0.1),
        bodyMedium: const TextStyle(
            fontWeight: FontWeight.w500, height: 1.45, letterSpacing: 0.15),
        bodySmall: const TextStyle(
            fontWeight: FontWeight.w500, height: 1.4, fontSize: 12, letterSpacing: 0.2),
        labelLarge: const TextStyle(
            fontWeight: FontWeight.w700, letterSpacing: 0.2, height: 1.2),
        labelMedium: const TextStyle(
            fontWeight: FontWeight.w600, letterSpacing: 0.2, height: 1.2),
        labelSmall: const TextStyle(
            fontWeight: FontWeight.w600, fontSize: 11, letterSpacing: 0.3, height: 1.2),
      ),
    );
  }
}
