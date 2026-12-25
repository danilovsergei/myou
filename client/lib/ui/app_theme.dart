import 'package:flutter/material.dart';

/// Shared dark-mode color palette for the Myou client (phone and Google TV).
abstract final class AppColors {
  // Brand & semantic accents
  static const Color brandRed = Color(0xFFFF0033);
  static const Color tvFocusBlue = Color(0xFF0D7FF2);
  static const Color accentSky = Color(0xFF38BDF8);
  static const Color accentPinkSoft = Color(0xFFFF8A9B);
  static const Color errorRed = Color(0xFFFF5252);
  static const Color warningAmber = Color(0xFFF59E0B);
  static const Color successGreen = Color(0xFF00E676);

  // Dark neutral surfaces (4 elevation tiers)
  static const Color scaffoldBg = Color(0xFF0F0F0F);
  static const Color surfaceBg = Color(0xFF18181F);
  static const Color surfaceElevated = Color(0xFF22222A);
  static const Color surfaceHover = Color(0xFF2E2E38);

  // Tinted status & action surfaces
  static const Color dangerBg = Color(0xFF8B1D1D);
  static const Color bannerBg = Color(0xFF0C2D48);
  static const Color bannerBgFocused = Color(0xFF103F66);
  static const Color bannerText = Color(0xFFBAE6FD);
}

/// Shared Material 3 dark theme for the Myou client.
abstract final class AppTheme {
  static ThemeData darkTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: AppColors.scaffoldBg,
      colorScheme: const ColorScheme.dark(
        primary: AppColors.brandRed,
        secondary: AppColors.tvFocusBlue,
        surface: AppColors.surfaceBg,
        error: AppColors.errorRed,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: AppColors.scaffoldBg,
        surfaceTintColor: Colors.transparent,
      ),
      dialogTheme: const DialogThemeData(backgroundColor: AppColors.surfaceBg),
      snackBarTheme: const SnackBarThemeData(
        backgroundColor: AppColors.surfaceElevated,
        contentTextStyle: TextStyle(color: Colors.white),
      ),
    );
  }
}
