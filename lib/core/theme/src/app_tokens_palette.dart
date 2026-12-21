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
    required this.selectorSelectedFillColor,
    required this.selectorSelectedFgColor,
    required this.selectorSelectedBorderColor,
    required this.activeIconBgColor,
    required this.activeIconFgColor,
    required this.activeIconBorderColor,
    required this.selectedCardFillColor,
    required this.glassCardColor,
    required this.glassCardBorderColor,
    required this.glassCardShadows,
    required this.statusPillBgColor,
    required this.statusPillBorderColor,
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
  final Color selectorSelectedFillColor;
  final Color selectorSelectedFgColor;
  final Color selectorSelectedBorderColor;
  final Color activeIconBgColor;
  final Color activeIconFgColor;
  final Color activeIconBorderColor;
  final Color selectedCardFillColor;
  final Color glassCardColor;
  final Color glassCardBorderColor;
  final List<BoxShadow> glassCardShadows;
  final Color statusPillBgColor;
  final Color statusPillBorderColor;

  factory AppTokensPalette.resolve({
    required ColorScheme colorScheme,
    required AppVisualStyle style,
    required bool supportsNativeWindowEffects,
  }) {
    final isDark = colorScheme.brightness == Brightness.dark;
    final fluentOnSurface =
        isDark ? const Color(0xFFFFFFFF) : const Color(0xFF1A1A1A);
    final winUiSelectedFill = isDark
        ? const Color(0x0FFFFFFF)
        : const Color(0x0A000000);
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
        colorScheme.primary.withValues(alpha: isDark ? 0.50 : 0.38);
    final fluentHoverOverlay = isDark
        ? const Color(0x0FFFFFFF)
        : const Color(0x09000000);
    final fluentBorder = isDark
        ? const Color(0x12FFFFFF)
        : const Color(0x0F000000);
    final fluentSpecular = isDark
        ? const Color(0x24FFFFFF)
        : const Color(0x1F000000);
    final fluentFlyoutBorder = isDark
        ? const Color(0x1EFFFFFF)
        : const Color(0x17000000);
    final acrylicBorder = isDark
        ? const Color(0x18FFFFFF)
        : const Color(0x0F000000);
    final acrylicSpecular = isDark
        ? const Color(0x2EFFFFFF)
        : const Color(0x26000000);
    final acrylicFlyoutBorder = isDark
        ? const Color(0x2EFFFFFF)
        : const Color(0x24000000);
    final fluentSelectorSelectedFill = isDark
        ? const Color(0x14FFFFFF)
        : const Color(0xB3FFFFFF);
    final fluentSelectorSelectedFg = fluentOnSurface;
    final fluentSelectorSelectedBorder = fluentBorder;
    final fluentActiveIconBg =
        colorScheme.primary.withValues(alpha: isDark ? 0.16 : 0.12);
    final fluentActiveIconFg = colorScheme.primary;
    final fluentActiveIconBorder =
        colorScheme.primary.withValues(alpha: isDark ? 0.42 : 0.34);
    const fluentCloseBg = Color(0xFFC42B1C);
    const fluentCloseFg = Color(0xFFFFFFFF);

    switch (style) {
      case AppVisualStyle.material3:
        final md3CardColor =
            colorScheme.surfaceContainerHighest.withValues(alpha: 0.45);
        final md3GlassCardColor = isDark
            ? colorScheme.surfaceContainerHigh.withValues(alpha: 0.70)
            : colorScheme.surface.withValues(alpha: 0.76);
        final md3GlassBorderColor = isDark
            ? const Color(0xFFFFFFFF).withValues(alpha: 0.10)
            : const Color(0xFFFFFFFF).withValues(alpha: 0.75);
        final md3GlassShadows = <BoxShadow>[
          BoxShadow(
            color: const Color(0xFF000000).withValues(alpha: isDark ? 0.16 : 0.05),
            blurRadius: isDark ? 22.0 : 20.0,
            blurStyle: BlurStyle.outer,
            offset: Offset.zero,
          ),
        ];
        final md3StatusPillBg = colorScheme.surfaceContainerHighest.withValues(
          alpha: isDark ? 0.45 : 0.58,
        );
        final md3StatusPillBorder = colorScheme.outlineVariant.withValues(
          alpha: isDark ? 0.24 : 0.30,
        );
        return AppTokensPalette(
          surfaceColor: colorScheme.surface,
          layer1SurfaceColor: colorScheme.surface,
          cardColor: md3CardColor,
          heroCardColor: colorScheme.primaryContainer.withValues(alpha: 0.45),
          navSurfaceColor: colorScheme.surfaceContainer,
          navItemSelectedFillColor: colorScheme.secondaryContainer,
          controlFillColor: colorScheme.surface,
          borderColor: const Color(0x00000000),
          specularHighlightColor: const Color(0x00000000),
          chromeBarColor: colorScheme.surface,
          topBarScrolledColor: isDark
              ? colorScheme.surfaceContainerHigh.withValues(alpha: 0.84)
              : colorScheme.surface.withValues(alpha: 0.84),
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
          settingsIconColor: colorScheme.onSurfaceVariant,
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
          selectorSelectedFillColor: colorScheme.primary,
          selectorSelectedFgColor: colorScheme.onPrimary,
          selectorSelectedBorderColor: colorScheme.primary,
          activeIconBgColor: colorScheme.primary,
          activeIconFgColor: colorScheme.onPrimary,
          activeIconBorderColor: colorScheme.primary,
          selectedCardFillColor: Color.alphaBlend(
            colorScheme.primary.withValues(alpha: 0.12),
            md3CardColor,
          ),
          glassCardColor: md3GlassCardColor,
          glassCardBorderColor: md3GlassBorderColor,
          glassCardShadows: md3GlassShadows,
          statusPillBgColor: md3StatusPillBg,
          statusPillBorderColor: md3StatusPillBorder,
        );
      case AppVisualStyle.fluentMica:
        final cardColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0x0DFFFFFF)
                : const Color(0xB3FFFFFF))
            : (isDark
                ? const Color(0x10FFFFFF)
                : const Color(0xC7FFFFFF));
        final heroCardColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0x12FFFFFF)
                : const Color(0xBFFFFFFF))
            : (isDark
                ? const Color(0x14FFFFFF)
                : const Color(0xD1FFFFFF));
        final navSurfaceColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0xC7282828)
                : const Color(0xCCF3F3F3))
            : (isDark
                ? const Color(0xFF242424)
                : const Color(0xFFF3F3F3));
        final menuSurfaceColor = isDark
            ? const Color(0xF52C2C2C)
            : const Color(0xFAFCFCFC);
        final controlFillColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0x0FFFFFFF)
                : const Color(0xB3FFFFFF))
            : (isDark
                ? const Color(0x0FFFFFFF)
                : const Color(0xC2FFFFFF));
        final topBarScrolledColor = isDark
            ? const Color(0xFFFFFFFF).withValues(alpha: 0.045)
            : const Color(0xFFFFFFFF).withValues(alpha: 0.36);
        final layer1Surface = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0x4C3A3A3A)
                : const Color(0x80FFFFFF))
            : (isDark
                ? const Color(0x5C3A3A3A)
                : const Color(0x99FFFFFF));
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
          selectorSelectedFillColor: fluentSelectorSelectedFill,
          selectorSelectedFgColor: fluentSelectorSelectedFg,
          selectorSelectedBorderColor: fluentSelectorSelectedBorder,
          activeIconBgColor: fluentActiveIconBg,
          activeIconFgColor: fluentActiveIconFg,
          activeIconBorderColor: fluentActiveIconBorder,
          selectedCardFillColor: Color.alphaBlend(
            colorScheme.primary.withValues(alpha: isDark ? 0.14 : 0.08),
            cardColor,
          ),
          glassCardColor: cardColor,
          glassCardBorderColor: fluentBorder,
          glassCardShadows: const <BoxShadow>[],
          statusPillBgColor: controlFillColor,
          statusPillBorderColor: fluentBorder,
        );
      case AppVisualStyle.fluentAcrylic:
        final cardColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0x10FFFFFF)
                : const Color(0x8FFFFFFF))
            : (isDark
                ? const Color(0x10FFFFFF)
                : const Color(0x99FFFFFF));
        final heroCardColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0x14FFFFFF)
                : const Color(0x99FFFFFF))
            : (isDark
                ? const Color(0x14FFFFFF)
                : const Color(0xA6FFFFFF));
        final navSurfaceColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0x8C282828)
                : const Color(0x78F9F9F9))
            : (isDark
                ? const Color(0x99282828)
                : const Color(0x8CF5F5F5));
        final menuSurfaceColor = isDark
            ? const Color(0xBA2C2C2C)
            : const Color(0xB8FCFCFC);
        final controlFillColor = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0x0FFFFFFF)
                : const Color(0x8CFFFFFF))
            : (isDark
                ? const Color(0x0FFFFFFF)
                : const Color(0x99FFFFFF));
        final topBarScrolledColor = isDark
            ? const Color(0xFFFFFFFF).withValues(alpha: 0.05)
            : const Color(0xFFFFFFFF).withValues(alpha: 0.30);
        final layer1Surface = supportsNativeWindowEffects
            ? (isDark
                ? const Color(0x473A3A3A)
                : const Color(0x57FFFFFF))
            : (isDark
                ? const Color(0x523A3A3A)
                : const Color(0x61FFFFFF));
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
                  ? const Color(0x14202020)
                  : const Color(0x0AFFFFFF))
              : const Color(0x00000000),
          dialogSurfaceColor: isDark
              ? const Color(0xC72B2B2B)
              : const Color(0xCCFAFAFA),
          controlStrongBorderColor: fluentControlStrongBorder,
          selectedBorderColor: fluentSelectedBorder,
          hoverOverlayColor: fluentHoverOverlay,
          captionCloseHoverBg: fluentCloseBg,
          captionCloseHoverFg: fluentCloseFg,
          selectorSelectedFillColor: fluentSelectorSelectedFill,
          selectorSelectedFgColor: fluentSelectorSelectedFg,
          selectorSelectedBorderColor: fluentSelectorSelectedBorder,
          activeIconBgColor: fluentActiveIconBg,
          activeIconFgColor: fluentActiveIconFg,
          activeIconBorderColor: fluentActiveIconBorder,
          selectedCardFillColor: Color.alphaBlend(
            colorScheme.primary.withValues(alpha: isDark ? 0.14 : 0.08),
            cardColor,
          ),
          glassCardColor: cardColor,
          glassCardBorderColor: acrylicBorder,
          glassCardShadows: const <BoxShadow>[],
          statusPillBgColor: controlFillColor,
          statusPillBorderColor: acrylicBorder,
        );
    }
  }
}
