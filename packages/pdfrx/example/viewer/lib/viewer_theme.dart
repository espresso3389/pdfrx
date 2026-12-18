import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// Preset tone curves showcasing [PdfDarkModeToneCurve].
enum DarkModeTonePreset {
  inverted('Inverted', 'Standard L → 1 - L lightness inversion'),
  softNight('Soft Night', 'Lower contrast charcoal background for late-night reading'),
  highContrast('High Contrast', 'Deeper blacks and crisper light text'),
  dimmed('Dimmed', 'Gentle contrast reduction without pure black');

  const DarkModeTonePreset(this.label, this.description);
  final String label;
  final String description;

  PdfDarkModeToneCurve get curve => switch (this) {
    DarkModeTonePreset.inverted => PdfDarkModeToneCurve.invertedLightness,
    DarkModeTonePreset.softNight => _softNightCurve,
    DarkModeTonePreset.highContrast => _highContrastCurve,
    DarkModeTonePreset.dimmed => _dimmedCurve,
  };

  static final _softNightCurve = PdfDarkModeToneCurve((l) {
    final inv = 1.0 - l;
    return (0.11 + inv * 0.78).clamp(0.0, 1.0);
  });

  static final _highContrastCurve = PdfDarkModeToneCurve((l) {
    final inv = 1.0 - l;
    return math.pow(inv, 0.78).toDouble().clamp(0.0, 1.0);
  });

  static final _dimmedCurve = PdfDarkModeToneCurve((l) {
    final inv = 1.0 - l;
    return (0.16 + inv * 0.68).clamp(0.0, 1.0);
  });
}

/// Builds the light and dark Material 3 themes for the pdfrx showcase viewer.
class ViewerTheme {
  static const _seed = Color(0xFF4F46E5);

  static ThemeData light() {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: _seed,
      brightness: Brightness.light,
      surface: const Color(0xFFFFFFFF),
      surfaceContainerLowest: const Color(0xFFFFFFFF),
      surfaceContainerLow: const Color(0xFFF8FAFC),
      surfaceContainer: const Color(0xFFF1F5F9),
      surfaceContainerHigh: const Color(0xFFE2E8F0),
    );
    return _buildTheme(colorScheme);
  }

  static ThemeData dark() {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF818CF8),
      brightness: Brightness.dark,
      surface: const Color(0xFF141720),
      surfaceContainerLowest: const Color(0xFF0D0F16),
      surfaceContainerLow: const Color(0xFF181C27),
      surfaceContainer: const Color(0xFF1E2331),
      surfaceContainerHigh: const Color(0xFF282F42),
    );
    return _buildTheme(colorScheme);
  }

  static ThemeData _buildTheme(ColorScheme colorScheme) {
    final isDark = colorScheme.brightness == Brightness.dark;
    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: isDark ? const Color(0xFF0D0F16) : const Color(0xFFEEF2F6),
      appBarTheme: AppBarTheme(
        backgroundColor: colorScheme.surface,
        foregroundColor: colorScheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      dividerTheme: DividerThemeData(
        color: colorScheme.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
        thickness: 1,
        space: 1,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: colorScheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colorScheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  /// Background color for the PDF canvas behind rendered pages.
  static Color canvasColor(BuildContext context, {required bool pdfDarkMode}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (pdfDarkMode) {
      // Keep the canvas noticeably lighter than dark-mode inverted paper (#000000..#292929)
      // so page edges remain clearly separated from the surrounding workspace.
      return isDark ? const Color(0xFF1E2433) : const Color(0xFF283042);
    }
    return isDark ? const Color(0xFF141824) : const Color(0xFFE7ECF2);
  }
}
