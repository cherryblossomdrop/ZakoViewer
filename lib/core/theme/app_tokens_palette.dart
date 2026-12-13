import 'package:material_ui/material_ui.dart';

import 'app_visual_style.dart';

/// Style-resolved color palette consumed by `AppTokens.fromScheme`.
@immutable
class AppTokensPalette {
  const AppTokensPalette({
    required this.surfaceColor,
    required this.layer1SurfaceColor,
    required this.cardColor,
    required this.heroCardColor,
    required this.navSurfaceColor,
    required this.navItemSelectedFillColor,
    required this.controlFillColor,
    required this.borderColor,
    required this.specularHighlightColor,
    required this.chromeBarColor,
    required this.topBarScrolledColor,
    required this.searchFillColor,
    required this.searchBorderColor,
    required this.filterTonalBgColor,
    required this.filterTonalFgColor,
    required this.menuSurfaceColor,
    required this.toastBgColor,
    required this.toastFgColor,
    required this.toastBorderColor,
    required this.sectionTitleColor,
    required this.settingsIconColor,
    required this.flyoutBorderColor,
    required this.dividerColor,
    required this.cardShadows,
    required this.floatingShadows,
    required this.ambientStartColor,
    required this.ambientMidColor,
    required this.ambientEndColor,
    required this.logInfoColor,
    required this.logWarnColor,
    required this.logErrorColor,
    required this.vipBadgeBg,
    required this.vipBadgeFg,
    required this.windowBaseVeilColor,
    required this.dialogSurfaceColor,
    required this.controlStrongBorderColor,
    required this.selectedBorderColor,
    required this.hoverOverlayColor,
    required this.captionCloseHoverBg,
    required this.captionCloseHoverFg,
  });

  final Color surfaceColor;
  final Color layer1SurfaceColor;
  final Color cardColor;
  final Color heroCardColor;
  final Color navSurfaceColor;
  final Color navItemSelectedFillColor;
  final Color controlFillColor;
  final Color borderColor;
  final Color specularHighlightColor;
  final Color chromeBarColor;
  final Color topBarScrolledColor;
  final Color searchFillColor;
  final Color searchBorderColor;
  final Color filterTonalBgColor;
  final Color filterTonalFgColor;
  final Color menuSurfaceColor;
  final Color toastBgColor;
  final Color toastFgColor;
  final Color toastBorderColor;
  final Color sectionTitleColor;
  final Color settingsIconColor;
  final Color flyoutBorderColor;
  final Color dividerColor;
  final List<BoxShadow> cardShadows;
  final List<BoxShadow> floatingShadows;
  final Color ambientStartColor;
  final Color ambientMidColor;
  final Color ambientEndColor;
  final Color logInfoColor;
  final Color logWarnColor;
  final Color logErrorColor;
  final Color vipBadgeBg;
  final Color vipBadgeFg;
  final Color windowBaseVeilColor;
  final Color dialogSurfaceColor;
  final Color controlStrongBorderColor;
  final Color selectedBorderColor;
  final Color hoverOverlayColor;
  final Color captionCloseHoverBg;
  final Color captionCloseHoverFg;

  factory AppTokensPalette.resolve({
    required ColorScheme colorScheme,
    required AppVisualStyle style,
    required bool supportsNativeWindowEffects,
  }) {
    final isDark = colorScheme.brightness == Brightness.dark;
    final fluentOnSurface =
        isDark ? const Color(0xFFFFFFFF) : const Color(0xFF1A1A1A);
    final fluentPrimary =
        isDark ? const Color(0xFFE0E0E0) : const Color(0xFF2B2B2B);
    final winUiSelectedFill = isDark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.08)
        : const Color(0xFF000000).withValues(alpha: 0.055);
    final logInfoColor = isDark
        ? const Color(0xFF81C784)
        : const Color(0xFF2E7D32);
    final logWarnColor = isDark
        ? const Color(0xFFFFB74D)
        : const Color(0xFFEF6C00);
    final logErrorColor = colorScheme.error;
    final vipBadgeBg = isDark
        ? const Color(0xFFD4AF37)
        : const Color(0xFFF59E0B);
    const vipBadgeFg = Color(0xFF1F1600);
    final fluentControlStrongBorder = isDark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.54)
        : const Color(0xFF000000).withValues(alpha: 0.44);
    final fluentSelectedBorder =
        fluentPrimary.withValues(alpha: isDark ? 0.62 : 0.45);
    final fluentHoverOverlay = isDark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.055)
        : const Color(0xFF000000).withValues(alpha: 0.035);
    final fluentBorder = isDark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.085)
        : const Color(0xFF000000).withValues(alpha: 0.065);
    final fluentSpecular = isDark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.15)
        : const Color(0xFF000000).withValues(alpha: 0.13);
    final fluentFlyoutBorder = isDark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.12)
        : const Color(0xFF000000).withValues(alpha: 0.09);
    final acrylicBorder = isDark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.11)
        : const Color(0xFF000000).withValues(alpha: 0.08);
    final acrylicSpecular = isDark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.20)
        : const Color(0xFF000000).withValues(alpha: 0.16);
    final acrylicFlyoutBorder = isDark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.18)
        : const Color(0xFF000000).withValues(alpha: 0.14);
    const fluentCloseBg = Color(0xFFC42B1C);
    const fluentCloseFg = Color(0xFFFFFFFF);

    switch (style) {
      case AppVisualStyle.material3:
        return AppTokensPalette(
          surfaceColor: colorScheme.surface,
          layer1SurfaceColor: colorScheme.surface,
          cardColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
          heroCardColor: colorScheme.primaryContainer.withValues(alpha: 0.45),
          navSurfaceColor: colorScheme.surfaceContainer,
          navItemSelectedFillColor: colorScheme.secondaryContainer,
          controlFillColor: colorScheme.surface,
          borderColor: const Color(0x00000000),
          specularHighlightColor: const Color(0x00000000),
          chromeBarColor: colorScheme.surface,
          topBarScrolledColor: colorScheme.surface,
          searchFillColor:
              colorScheme.surfaceContainerHighest.withValues(alpha: 0.72),
          searchBorderColor:
              colorScheme.outlineVariant.withValues(alpha: 0.65),
          filterTonalBgColor: colorScheme.secondaryContainer,
          filterTonalFgColor: colorScheme.onSecondaryContainer,
          menuSurfaceColor: colorScheme.surfaceContainerHigh,
          toastBgColor: colorScheme.secondaryContainer.withValues(alpha: 0.96),
          toastFgColor: colorScheme.onSecondaryContainer,
          toastBorderColor: colorScheme.primary.withValues(alpha: 0.55),
          sectionTitleColor: colorScheme.primary,
          settingsIconColor: colorScheme.onSurface,
          flyoutBorderColor: const Color(0x00000000),
          dividerColor: colorScheme.outlineVariant.withValues(alpha: 0.4),
          cardShadows: const <BoxShadow>[],
          floatingShadows: <BoxShadow>[
            BoxShadow(
              color: const Color(0xFF000000).withValues(alpha: 0.14),
              blurRadius: 16.0,
              blurStyle: BlurStyle.outer,
              offset: Offset.zero,
            ),
          ],
          ambientStartColor: colorScheme.surface,
          ambientMidColor: colorScheme.surface,
          ambientEndColor: colorScheme.surface,
          logInfoColor: logInfoColor,
          logWarnColor: logWarnColor,
          logErrorColor: logErrorColor,
          vipBadgeBg: vipBadgeBg,
          vipBadgeFg: vipBadgeFg,
          windowBaseVeilColor: const Color(0x00000000),
          dialogSurfaceColor: colorScheme.surfaceContainerHigh,
          controlStrongBorderColor: colorScheme.outline,
          selectedBorderColor: colorScheme.primary,
          hoverOverlayColor: colorScheme.primary.withValues(alpha: 0.08),
          captionCloseHoverBg: colorScheme.error,
          captionCloseHoverFg: colorScheme.onError,
        );
      case AppVisualStyle.fluentMica:
        final cardColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.06)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.64))
            : (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.065)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.78));
        final heroCardColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.075)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.68))
            : (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.08)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.82));
        final navSurfaceColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0xFF282828).withValues(alpha: 0.78)
                : const Color(0xFFF5F5F5).withValues(alpha: 0.80))
            : (isDark
                ? const Color(0xFF242424)
                : const Color(0xFFF3F3F3));
        final menuSurfaceColor = isDark
            ? const Color(0xFF2C2C2C).withValues(alpha: 0.96)
            : const Color(0xFFFCFCFC).withValues(alpha: 0.98);
        final controlFillColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.055)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.60))
            : (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.06)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.72));
        final topBarScrolledColor = isDark
            ? const Color(0xFFFFFFFF).withValues(alpha: 0.045)
            : const Color(0xFFFFFFFF).withValues(alpha: 0.36);
        final layer1Surface = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0xFF3A3A3A).withValues(alpha: 0.30)
                : const Color(0xFFFAFAFA).withValues(alpha: 0.58))
            : (isDark
                ? const Color(0xFF3A3A3A).withValues(alpha: 0.36)
                : const Color(0xFFFAFAFA).withValues(alpha: 0.68));
        return AppTokensPalette(
          surfaceColor: layer1Surface,
          layer1SurfaceColor: layer1Surface,
          cardColor: cardColor,
          heroCardColor: heroCardColor,
          navSurfaceColor: navSurfaceColor,
          navItemSelectedFillColor: winUiSelectedFill,
          controlFillColor: controlFillColor,
          borderColor: fluentBorder,
          specularHighlightColor: fluentSpecular,
          chromeBarColor: navSurfaceColor,
          topBarScrolledColor: topBarScrolledColor,
          searchFillColor: controlFillColor,
          searchBorderColor: fluentBorder,
          filterTonalBgColor: controlFillColor,
          filterTonalFgColor: fluentOnSurface,
          menuSurfaceColor: menuSurfaceColor,
          toastBgColor: menuSurfaceColor,
          toastFgColor: fluentOnSurface,
          toastBorderColor: fluentFlyoutBorder,
          sectionTitleColor: fluentOnSurface,
          settingsIconColor: fluentOnSurface,
          flyoutBorderColor: fluentFlyoutBorder,
          dividerColor: fluentBorder,
          cardShadows: const <BoxShadow>[],
          floatingShadows: <BoxShadow>[
            BoxShadow(
              color: const Color(0xFF000000).withValues(alpha: 0.16),
              blurRadius: 18.0,
              blurStyle: BlurStyle.outer,
              offset: Offset.zero,
            ),
          ],
          ambientStartColor:
              isDark ? const Color(0xFF1E1E1E) : const Color(0xFFF0F0F0),
          ambientMidColor:
              isDark ? const Color(0xFF232323) : const Color(0xFFF5F5F5),
          ambientEndColor:
              isDark ? const Color(0xFF1A1A1A) : const Color(0xFFECECEC),
          logInfoColor: logInfoColor,
          logWarnColor: logWarnColor,
          logErrorColor: logErrorColor,
          vipBadgeBg: vipBadgeBg,
          vipBadgeFg: vipBadgeFg,
          windowBaseVeilColor: const Color(0x00000000),
          dialogSurfaceColor:
              isDark ? const Color(0xFF2B2B2B) : const Color(0xFFF9F9F9),
          controlStrongBorderColor: fluentControlStrongBorder,
          selectedBorderColor: fluentSelectedBorder,
          hoverOverlayColor: fluentHoverOverlay,
          captionCloseHoverBg: fluentCloseBg,
          captionCloseHoverFg: fluentCloseFg,
        );
      case AppVisualStyle.fluentAcrylic:
        final cardColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.065)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.50))
            : (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.065)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.62));
        final heroCardColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.08)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.54))
            : (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.08)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.68));
        final navSurfaceColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0xFF282828).withValues(alpha: 0.66)
                : const Color(0xFFF5F5F5).withValues(alpha: 0.72))
            : (isDark
                ? const Color(0xFF282828).withValues(alpha: 0.68)
                : const Color(0xFFF5F5F5).withValues(alpha: 0.74));
        final menuSurfaceColor = isDark
            ? const Color(0xFF2C2C2C).withValues(alpha: 0.76)
            : const Color(0xFFFAFAFA).withValues(alpha: 0.78);
        final controlFillColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.06)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.48))
            : (isDark
                ? const Color(0xFFFFFFFF).withValues(alpha: 0.06)
                : const Color(0xFFFFFFFF).withValues(alpha: 0.58));
        final topBarScrolledColor = isDark
            ? const Color(0xFFFFFFFF).withValues(alpha: 0.05)
            : const Color(0xFFFFFFFF).withValues(alpha: 0.32);
        final layer1Surface = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0xFF3A3A3A).withValues(alpha: 0.28)
                : const Color(0xFFFAFAFA).withValues(alpha: 0.68))
            : (isDark
                ? const Color(0xFF3A3A3A).withValues(alpha: 0.32)
                : const Color(0xFFFAFAFA).withValues(alpha: 0.72));
        return AppTokensPalette(
          surfaceColor: layer1Surface,
          layer1SurfaceColor: layer1Surface,
          cardColor: cardColor,
          heroCardColor: heroCardColor,
          navSurfaceColor: navSurfaceColor,
          navItemSelectedFillColor: winUiSelectedFill,
          controlFillColor: controlFillColor,
          borderColor: acrylicBorder,
          specularHighlightColor: acrylicSpecular,
          chromeBarColor: navSurfaceColor,
          topBarScrolledColor: topBarScrolledColor,
          searchFillColor: controlFillColor,
          searchBorderColor: acrylicBorder,
          filterTonalBgColor: controlFillColor,
          filterTonalFgColor: fluentOnSurface,
          menuSurfaceColor: menuSurfaceColor,
          toastBgColor: menuSurfaceColor,
          toastFgColor: fluentOnSurface,
          toastBorderColor: acrylicFlyoutBorder,
          sectionTitleColor: fluentOnSurface,
          settingsIconColor: fluentOnSurface,
          flyoutBorderColor: acrylicFlyoutBorder,
          dividerColor: acrylicBorder,
          cardShadows: const <BoxShadow>[],
          floatingShadows: <BoxShadow>[
            BoxShadow(
              color: const Color(0xFF000000).withValues(alpha: 0.26),
              blurRadius: 24.0,
              blurStyle: BlurStyle.outer,
              offset: Offset.zero,
            ),
          ],
          ambientStartColor:
              isDark ? const Color(0xFF181818) : const Color(0xFFE8E8E8),
          ambientMidColor:
              isDark ? const Color(0xFF262626) : const Color(0xFFF6F6F6),
          ambientEndColor:
              isDark ? const Color(0xFF141414) : const Color(0xFFE2E2E2),
          logInfoColor: logInfoColor,
          logWarnColor: logWarnColor,
          logErrorColor: logErrorColor,
          vipBadgeBg: vipBadgeBg,
          vipBadgeFg: vipBadgeFg,
          windowBaseVeilColor: supportsNativeWindowEffects
              ? (isDark
                  ? const Color(0xFF202020).withValues(alpha: 0.34)
                  : const Color(0xFFF6F6F6).withValues(alpha: 0.48))
              : const Color(0x00000000),
          dialogSurfaceColor: isDark
              ? const Color(0xFF2B2B2B).withValues(alpha: 0.78)
              : const Color(0xFFFAFAFA).withValues(alpha: 0.80),
          controlStrongBorderColor: fluentControlStrongBorder,
          selectedBorderColor: fluentSelectedBorder,
          hoverOverlayColor: fluentHoverOverlay,
          captionCloseHoverBg: fluentCloseBg,
          captionCloseHoverFg: fluentCloseFg,
        );
    }
  }
}
