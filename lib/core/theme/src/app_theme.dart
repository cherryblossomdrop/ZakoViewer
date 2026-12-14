import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:material_ui/material_ui.dart';

import 'app_density.dart';
import 'app_tokens.dart';
import 'app_visual_style.dart';

/// Fallback seed color for desktop and non-Android-12+ devices.
const Color kFallbackSeedColor = Color(0xFF4F6DF5);

/// Builds harmonized Material and Fluent themes from a shared seed/scheme.
abstract final class AppThemeBuilder {
  static const Color kWinUiLightAccent = Color(0xFF005FB8);
  static const Color kWinUiDarkAccent = Color(0xFF60CDFF);

  static Color deriveWinUiAccent(Color? seed, Brightness brightness) {
    if (seed == null) {
      return brightness == Brightness.dark
          ? kWinUiDarkAccent
          : kWinUiLightAccent;
    }
    final hsl = HSLColor.fromColor(seed);
    return brightness == Brightness.dark
        ? hsl
            .withSaturation(hsl.saturation.clamp(0.55, 0.95))
            .withLightness(0.69)
            .toColor()
        : hsl
            .withSaturation(hsl.saturation.clamp(0.45, 0.90))
            .withLightness(0.36)
            .toColor();
  }

  static ColorScheme resolveColorScheme({
    required Brightness brightness,
    ColorScheme? dynamicScheme,
    bool useDynamicColor = true,
    Color? customSeedColor,
    AppVisualStyle visualStyle = AppVisualStyle.material3,
    bool allowColorCustomization = true,
  }) {
    if (visualStyle != AppVisualStyle.material3) {
      return _winUiNeutralColorScheme(brightness);
    }
    if (!allowColorCustomization) {
      return ColorScheme.fromSeed(
        seedColor: kFallbackSeedColor,
        brightness: brightness,
      );
    }
    if (!useDynamicColor) {
      return ColorScheme.fromSeed(
        seedColor: customSeedColor ?? kFallbackSeedColor,
        brightness: brightness,
      );
    }
    if (dynamicScheme != null) {
      return dynamicScheme;
    }
    return ColorScheme.fromSeed(
      seedColor: customSeedColor ?? kFallbackSeedColor,
      brightness: brightness,
    );
  }

  static ColorScheme _winUiNeutralColorScheme(
    Brightness brightness, {
    Color? accentSeed,
  }) {
    final accent = deriveWinUiAccent(accentSeed, brightness);
    if (brightness == Brightness.dark) {
      return ColorScheme(
        brightness: Brightness.dark,
        primary: accent,
        onPrimary: const Color(0xFF000000),
        primaryContainer: const Color(0xFF383838),
        onPrimaryContainer: const Color(0xFFFFFFFF),
        secondary: const Color(0xFFB8B8B8),
        onSecondary: const Color(0xFF1A1A1A),
        secondaryContainer: const Color(0xFF333333),
        onSecondaryContainer: const Color(0xFFF2F2F2),
        tertiary: const Color(0xFFA0A0A0),
        onTertiary: const Color(0xFF1A1A1A),
        tertiaryContainer: const Color(0xFF303030),
        onTertiaryContainer: const Color(0xFFEAEAEA),
        error: const Color(0xFFFF99A4),
        onError: const Color(0xFF3B0006),
        surface: const Color(0xFF202020),
        onSurface: const Color(0xFFFFFFFF),
        onSurfaceVariant: const Color(0xFFC5C5C5),
        surfaceContainerLowest: const Color(0xFF181818),
        surfaceContainerLow: const Color(0xFF202020),
        surfaceContainer: const Color(0xFF272727),
        surfaceContainerHigh: const Color(0xFF2C2C2C),
        surfaceContainerHighest: const Color(0xFF333333),
        outline: const Color(0xFF787878),
        outlineVariant: const Color(0xFF3D3D3D),
        surfaceTint: Colors.transparent,
        scrim: const Color(0xFF000000),
      );
    }
    return ColorScheme(
      brightness: Brightness.light,
      primary: accent,
      onPrimary: const Color(0xFFFFFFFF),
      primaryContainer: const Color(0xFFE6E6E6),
      onPrimaryContainer: const Color(0xFF1A1A1A),
      secondary: const Color(0xFF555555),
      onSecondary: const Color(0xFFFFFFFF),
      secondaryContainer: const Color(0xFFEAEAEA),
      onSecondaryContainer: const Color(0xFF1A1A1A),
      tertiary: const Color(0xFF6E6E6E),
      onTertiary: const Color(0xFFFFFFFF),
      tertiaryContainer: const Color(0xFFEEEEEE),
      onTertiaryContainer: const Color(0xFF1A1A1A),
      error: const Color(0xFFC42B1C),
      onError: const Color(0xFFFFFFFF),
      surface: const Color(0xFFF3F3F3),
      onSurface: const Color(0xFF1A1A1A),
      onSurfaceVariant: const Color(0xFF5C5C5C),
      surfaceContainerLowest: const Color(0xFFFFFFFF),
      surfaceContainerLow: const Color(0xFFF9F9F9),
      surfaceContainer: const Color(0xFFF3F3F3),
      surfaceContainerHigh: const Color(0xFFECECEC),
      surfaceContainerHighest: const Color(0xFFE3E3E3),
      outline: const Color(0xFF8A8A8A),
      outlineVariant: const Color(0xFFD6D6D6),
      surfaceTint: Colors.transparent,
      scrim: const Color(0xFF000000),
    );
  }

  static ThemeData buildMaterialTheme({
    required ColorScheme colorScheme,
    required AppVisualStyle visualStyle,
    required bool supportsNativeWindowEffects,
    AppDensitySpec density = AppDensitySpec.standard,
    String? fontFamily,
    List<String> fontFamilyFallback = const [],
  }) {
    final isDesktopCjk = fontFamily == 'Microsoft YaHei UI';
    final tokens = AppTokens.fromScheme(
      colorScheme: colorScheme,
      style: visualStyle,
      supportsNativeWindowEffects: supportsNativeWindowEffects,
      density: density,
      usesDesktopTypography: isDesktopCjk,
    );
    final useTransparentScaffold =
        supportsNativeWindowEffects && visualStyle != AppVisualStyle.material3;
    final resolvedFallback =
        fontFamilyFallback.isEmpty ? null : fontFamilyFallback;
    final baseTheme = colorScheme.brightness == Brightness.dark
        ? ThemeData.dark(useMaterial3: true)
        : ThemeData.light(useMaterial3: true);
    final scaledTextTheme = _scaleTextTheme(
      baseTheme.typography.englishLike.merge(baseTheme.textTheme),
      density.fontScale,
      fontFamily: fontFamily,
      fontFamilyFallback: resolvedFallback,
      isDesktopCjk: isDesktopCjk,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      textTheme: scaledTextTheme,
      fontFamily: fontFamily,
      fontFamilyFallback: resolvedFallback,
      scaffoldBackgroundColor:
          useTransparentScaffold ? Colors.transparent : colorScheme.surface,
      canvasColor:
          useTransparentScaffold ? Colors.transparent : colorScheme.surface,
      cardTheme: CardThemeData(
        color: tokens.cardColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.cardRadius),
          side: tokens.cardBorderWidth > 0
              ? BorderSide(
                  color: tokens.borderColor,
                  width: tokens.cardBorderWidth,
                )
              : BorderSide.none,
        ),
      ),
      appBarTheme: const AppBarTheme(
        surfaceTintColor: Colors.transparent,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: tokens.navSurfaceColor,
        surfaceTintColor: Colors.transparent,
        indicatorColor: colorScheme.secondaryContainer,
        elevation: 0,
        height: tokens.navBarHeight,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: tokens.navSurfaceColor,
        indicatorColor: colorScheme.secondaryContainer,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: tokens.dialogSurfaceColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.dialogRadius),
          side: tokens.cardBorderWidth > 0
              ? BorderSide(
                  color: tokens.borderColor,
                  width: tokens.cardBorderWidth,
                )
              : BorderSide.none,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: tokens.dialogSurfaceColor,
        surfaceTintColor: Colors.transparent,
        constraints: BoxConstraints(maxWidth: tokens.sheetMaxWidth),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(tokens.sheetRadius),
          ),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: tokens.menuSurfaceColor,
        surfaceTintColor: Colors.transparent,
        elevation: tokens.isFluent ? 0 : 3,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.menuRadius),
          side: tokens.chromeBorderWidth > 0
              ? BorderSide(
                  color: tokens.flyoutBorderColor,
                  width: tokens.chromeBorderWidth,
                )
              : BorderSide.none,
        ),
      ),
      scrollbarTheme: ScrollbarThemeData(
        radius: const Radius.circular(999.0),
        thickness: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.dragged)) {
            return tokens.isFluent ? 6.0 : 8.0;
          }
          return tokens.isFluent ? 3.0 : 4.0;
        }),
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.dragged)) {
            return colorScheme.onSurface.withValues(alpha: 0.42);
          }
          return colorScheme.onSurface.withValues(alpha: 0.24);
        }),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.controlRadius),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          side: tokens.controlBorderWidth > 0
              ? BorderSide(
                  color: tokens.borderColor,
                  width: tokens.controlBorderWidth,
                )
              : null,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.controlRadius),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.controlRadius),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.controlRadius),
          ),
        ),
      ),
      extensions: <ThemeExtension<dynamic>>[tokens],
    );
  }

  static fluent.FluentThemeData buildFluentTheme({
    required ColorScheme colorScheme,
    required AppVisualStyle visualStyle,
    required bool supportsNativeWindowEffects,
    AppDensitySpec density = AppDensitySpec.standard,
    String? fontFamily,
    List<String> fontFamilyFallback = const [],
  }) {
    final brightness = colorScheme.brightness;
    final accent = visualStyle != AppVisualStyle.material3
        ? fluent.AccentColor.swatch({
            'darkest': const Color(0xFF003966),
            'darker': const Color(0xFF004E8C),
            'dark': const Color(0xFF005FB8),
            'normal': brightness == Brightness.dark
                ? kWinUiDarkAccent
                : kWinUiLightAccent,
            'light': const Color(0xFF4CC2FF),
            'lighter': const Color(0xFF60CDFF),
            'lightest': const Color(0xFF99EBFF),
          })
        : colorScheme.primary.toAccentColor();
    final isDesktopCjk = fontFamily == 'Microsoft YaHei UI';
    final tokens = AppTokens.fromScheme(
      colorScheme: colorScheme,
      style: visualStyle,
      supportsNativeWindowEffects: supportsNativeWindowEffects,
      density: density,
      usesDesktopTypography: isDesktopCjk,
    );
    final useTransparentScaffold =
        supportsNativeWindowEffects && visualStyle != AppVisualStyle.material3;

    final base = brightness == Brightness.dark
        ? fluent.FluentThemeData.dark()
        : fluent.FluentThemeData.light();

    return base.copyWith(
      accentColor: accent,
      typography: _applyFontToFluentTypography(
        base.typography,
        fontScale: density.fontScale,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFamilyFallback,
      ),
      scaffoldBackgroundColor:
          useTransparentScaffold ? Colors.transparent : colorScheme.surface,
      micaBackgroundColor: tokens.layer1SurfaceColor,
      acrylicBackgroundColor: tokens.navSurfaceColor,
      cardColor: tokens.cardColor,
      menuColor: tokens.menuSurfaceColor,
    );
  }

  static FontWeight? _normalizeDesktopCjkWeight(
    FontWeight? weight,
    double? fontSize,
  ) {
    if (weight == null || fontSize == null) return weight;
    if (weight == FontWeight.w500 || weight == FontWeight.w600) {
      if (fontSize <= 15.0) return FontWeight.w400;
      if (fontSize >= 18.0) return FontWeight.w700;
    }
    return weight;
  }

  static TextTheme _scaleTextTheme(
    TextTheme base,
    double factor, {
    String? fontFamily,
    List<String>? fontFamilyFallback,
    bool isDesktopCjk = false,
  }) {
    TextStyle? scale(TextStyle? s) {
      if (s == null) return null;
      final scaledSize =
          s.fontSize != null ? (s.fontSize! * factor).roundToDouble() : null;
      return s.copyWith(
        fontSize: scaledSize,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFamilyFallback,
        fontWeight: isDesktopCjk
            ? _normalizeDesktopCjkWeight(s.fontWeight, scaledSize)
            : s.fontWeight,
        letterSpacing: isDesktopCjk && scaledSize != null && scaledSize <= 16.0
            ? 0.25
            : s.letterSpacing,
        height: isDesktopCjk ? 1.42 : s.height,
      );
    }
    return TextTheme(
      displayLarge: scale(base.displayLarge),
      displayMedium: scale(base.displayMedium),
      displaySmall: scale(base.displaySmall),
      headlineLarge: scale(base.headlineLarge),
      headlineMedium: scale(base.headlineMedium),
      headlineSmall: scale(base.headlineSmall),
      titleLarge: scale(base.titleLarge),
      titleMedium: scale(base.titleMedium),
      titleSmall: scale(base.titleSmall),
      bodyLarge: scale(base.bodyLarge),
      bodyMedium: scale(base.bodyMedium),
      bodySmall: scale(base.bodySmall),
      labelLarge: scale(base.labelLarge),
      labelMedium: scale(base.labelMedium),
      labelSmall: scale(base.labelSmall),
    );
  }

  static fluent.Typography _applyFontToFluentTypography(
    fluent.Typography base, {
    double fontScale = 1.0,
    String? fontFamily,
    List<String> fontFamilyFallback = const [],
  }) {
    final isDesktopCjk = fontFamily == 'Microsoft YaHei UI';
    final resolvedFallback =
        fontFamilyFallback.isEmpty ? null : fontFamilyFallback;
    if (fontScale == 1.0 && fontFamily == null && resolvedFallback == null) {
      return base;
    }

    TextStyle? patch(TextStyle? style) {
      if (style == null) return null;
      final scaledSize = style.fontSize != null
          ? (style.fontSize! * fontScale).roundToDouble()
          : null;
      return style.copyWith(
        fontSize: scaledSize,
        fontFamily: fontFamily,
        fontFamilyFallback: resolvedFallback,
        fontWeight: isDesktopCjk
            ? _normalizeDesktopCjkWeight(style.fontWeight, scaledSize)
            : style.fontWeight,
        letterSpacing: isDesktopCjk && scaledSize != null && scaledSize <= 16.0
            ? 0.25
            : style.letterSpacing,
        height: isDesktopCjk ? 1.42 : style.height,
      );
    }

    return fluent.Typography.raw(
      display: patch(base.display),
      titleLarge: patch(base.titleLarge),
      title: patch(base.title),
      subtitle: patch(base.subtitle),
      bodyLarge: patch(base.bodyLarge),
      bodyStrong: patch(base.bodyStrong),
      body: patch(base.body),
      caption: patch(base.caption),
    );
  }
}
