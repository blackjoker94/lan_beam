import 'package:flutter/material.dart';

/// Design tokens for **LanBeam v5 — Flagship Optical Glass & Live Signal Studio**.
abstract final class AppColors {
  // Deep obsidian-slate canvas & smoked machined glass surfaces
  static const Color canvas = Color(0xFF0B0E13);
  static const Color card = Color(0xFF13171E);
  static const Color glass = Color(0xC7161A21); // rgba(22, 26, 33, 0.78)
  static const Color elevated = Color(0xFF1B202A);
  static const Color recessed = Color(0xB30B0E13);

  // Specular edges & hairline seams
  static const Color specularTop = Color(0x26FFFFFF); // rgba(255,255,255,0.15)
  static const Color border = Color(0x14FFFFFF); // rgba(255,255,255,0.08)
  static const Color borderStrong = Color(0x24FFFFFF); // rgba(255,255,255,0.14)

  // Monochrome pearl & silver-slate ink
  static const Color pearl = Color(0xFFF5F7FA);
  static const Color textPrimary = Color(0xFFF5F7FA);
  static const Color textOnPearl = Color(0xFF0B0E13);
  static const Color textMuted = Color(0xFF94A0B2);
  static const Color pearlGlow = Color(0x28F5F7FA);

  // Dual-layer studio lighting blooms
  static const Color studioBloom = Color(0x242DD4BF);
  static const Color studioBloomSoft = Color(0x0D34D399);
  static const Color sapphireWash = Color(0x0F38BDF8);

  // Live signal core (emerald-teal LED)
  static const Color signal = Color(0xFF34D399);
  static const Color signalTint = Color(0x1F34D399);
  static const Color signalBorder = Color(0x5734D399);
  static const Color signalTeal = Color(0xFF2DD4BF);

  // Nearby LAN beacon accent (subtle teal-cyan)
  static const Color beaconCyan = Color(0xFF38BDF8);
  static const Color beaconTint = Color(0x1F38BDF8);
  static const Color beaconBorder = Color(0x5738BDF8);

  // Quiet warning & soft-coral destructive ghost actions
  static const Color warning = Color(0xFFFBBF24);
  static const Color warningTint = Color(0xFF2B2314);
  static const Color danger = Color(0xFFF87171);
  static const Color dangerTint = Color(0xFF2C191C);

  // Soft pearl QR matrix plate
  static const Color qrSurface = Color(0xFFF8FAFC);
  static const Color qrMatrix = Color(0xFF0B0E13);
}

abstract final class AppSpacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double xxxl = 32;
}

abstract final class AppRadii {
  static const double sm = 8;
  static const double md = 10;
  static const double lg = 12;
  static const double xl = 16;
  static const double xxl = 20;
  static const double dock = 22;
  static const double plate = 24;
  static const double pill = 999;
}

abstract final class AppTextStyles {
  /// Tabular monospace typography for IPs, ports, PIN keycaps, fingerprints,
  /// countdown timers, and latency metrics.
  static TextStyle mono({
    double fontSize = 13,
    FontWeight fontWeight = FontWeight.w500,
    Color color = AppColors.textPrimary,
    double letterSpacing = 0,
  }) => TextStyle(
    fontFamily: 'monospace',
    fontFamilyFallback: const ['JetBrains Mono', 'Cascadia Code', 'Consolas'],
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    letterSpacing: letterSpacing,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

abstract final class AppTheme {
  static ThemeData get darkTheme {
    const colorScheme = ColorScheme.dark(
      surface: AppColors.card,
      primary: AppColors.pearl,
      onPrimary: AppColors.textOnPearl,
      secondary: AppColors.signal,
      onSecondary: AppColors.textOnPearl,
      error: AppColors.danger,
      onError: AppColors.textPrimary,
      onSurface: AppColors.textPrimary,
      outline: AppColors.borderStrong,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: AppColors.canvas,
      canvasColor: AppColors.canvas,
      cardColor: AppColors.card,
      dividerColor: AppColors.border,
      textTheme: const TextTheme(
        headlineMedium: TextStyle(
          fontSize: 26,
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
          letterSpacing: -0.6,
        ),
        titleLarge: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
          letterSpacing: -0.2,
        ),
        titleMedium: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
        bodyMedium: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w400,
          color: AppColors.textPrimary,
        ),
        bodySmall: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w400,
          color: AppColors.textMuted,
        ),
        labelLarge: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
        labelMedium: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: AppColors.textMuted,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.recessed,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md + 2,
          vertical: AppSpacing.md,
        ),
        hintStyle: const TextStyle(color: AppColors.textMuted, fontSize: 14),
        labelStyle: const TextStyle(color: AppColors.textMuted, fontSize: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
          borderSide: const BorderSide(color: AppColors.signalBorder, width: 1.2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
          borderSide: const BorderSide(color: AppColors.danger),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.elevated,
        contentTextStyle: const TextStyle(color: AppColors.textPrimary),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
          side: const BorderSide(color: AppColors.borderStrong),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
