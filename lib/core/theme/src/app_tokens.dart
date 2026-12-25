import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import 'app_density.dart';
import 'app_tokens_palette.dart';
import 'app_visual_style.dart';

part 'app_tokens_lerp.dart';

/// Centralized style & density Design Tokens lookup table $f(x), d(w, h)$.
@immutable
class AppTokens extends ThemeExtension<AppTokens> {
  const AppTokens({
    required this.visualStyle,
    required this.isFluent,
    required this.usesAcrylicBlur,
    required this.supportsNativeWindowEffects,
    required this.xxs,
    required this.xs,
    required this.compact,
    required this.sm,
    required this.intermediate,
    required this.md,
    required this.lg,
    required this.xl,
    required this.sectionGap,
    required this.groupItemGap,
    required this.cardRadius,
    required this.cardInnerRadius,
    required this.controlRadius,
    required this.navItemRadius,
    required this.searchRadius,
    required this.inputRadius,
    required this.heroCardRadius,
    required this.groupOuterRadius,
    required this.groupInnerRadius,
    required this.menuRadius,
    required this.sheetRadius,
    required this.dialogRadius,
    required this.layer1Radius,
    required this.toastRadius,
    required this.pillRadius,
    required this.iconXs,
    required this.iconChevron,
    required this.iconSm,
    required this.iconIntermediate,
    required this.iconMd,
    required this.iconMediumLarge,
    required this.iconLg,
    required this.iconLargeAction,
    required this.iconEmptyState,
    required this.titleBarHeight,
    required this.titleBarButtonWidth,
    required this.titleBarIconSize,
    required this.captionGlyphSize,
    required this.switchTrackWidth,
    required this.switchTrackHeight,
    required this.checkboxSize,
    required this.progressTrackHeight,
    required this.navBarHeight,
    required this.compactRailWidth,
    required this.expandedRailWidth,
    required this.navPillWidth,
    required this.navPillHeight,
    required this.navAccentThickness,
    required this.navAccentLength,
    required this.navMediumTileWidth,
    required this.navMediumTileHeight,
    required this.navExpandedItemHeight,
    required this.filterButtonSize,
    required this.minTapTarget,
    required this.compactControlHeight,
    required this.gridCardFooterExtent,
    required this.railLandscapeCardMaxWidth,
    required this.railPortraitCardMaxWidth,
    required this.railLandscapeVisibleTarget,
    required this.railPortraitVisibleTarget,
    required this.fontScale,
    required this.emphasisWeight,
    required this.headingWeight,
    required this.heroCardHeight,
    required this.borderWidth,
    required this.cardBorderWidth,
    required this.chromeBorderWidth,
    required this.controlBorderWidth,
    required this.focusUnderlineWidth,
    required this.blurSigma,
    required this.coverBlurSigma,
    required this.cardOpacity,
    required this.chromeOpacity,
    required this.inkSplashOpacity,
    required this.cardThumbAspectRatio,
    required this.compactThumbWidth,
    required this.compactThumbHeight,
    required this.scrimHeight,
    required this.gridMinItemWidth,
    required this.gridCardAspectRatio,
    required this.scrollCacheExtent,
    required this.contextMenuWidth,
    required this.dialogMaxWidth,
    required this.sheetMaxWidth,
    required this.gridTitleMaxLines,
    required this.pillIndicatorThickness,
    required this.pillIndicatorLength,
    required this.cardShadows,
    required this.floatingShadows,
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
    required this.hoverOverlayColor,
    required this.dangerColor,
    required this.onDangerColor,
    required this.overlayScrimColor,
    required this.badgeBgColor,
    required this.badgeFgColor,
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

  static const double compactMaxWidth = 600.0;
  static const double expandedMinWidth = 840.0;
  static const double sideNavExpandedMinWidth = 960.0;

  final AppVisualStyle visualStyle;
  final bool isFluent;
  final bool usesAcrylicBlur;
  final bool supportsNativeWindowEffects;

  final double xxs, xs, compact, sm, intermediate, md, lg, xl;
  final double sectionGap, groupItemGap;
  final double cardRadius, cardInnerRadius, controlRadius, navItemRadius;
  final double searchRadius, inputRadius, heroCardRadius, groupOuterRadius, groupInnerRadius;
  final double menuRadius, sheetRadius, dialogRadius, layer1Radius, toastRadius;
  final double pillRadius;
  final double iconXs, iconChevron, iconSm, iconIntermediate, iconMd;
  final double iconMediumLarge, iconLg, iconLargeAction, iconEmptyState;
  final double titleBarHeight, titleBarButtonWidth, titleBarIconSize, navBarHeight;
  final double captionGlyphSize, switchTrackWidth, switchTrackHeight;
  final double checkboxSize, progressTrackHeight;
  final double compactRailWidth, expandedRailWidth, filterButtonSize;
  final double navPillWidth, navPillHeight, navAccentThickness, navAccentLength;
  final double navMediumTileWidth, navMediumTileHeight, navExpandedItemHeight;
  final double minTapTarget, compactControlHeight, gridCardFooterExtent, fontScale;
  final double railLandscapeCardMaxWidth, railPortraitCardMaxWidth;
  final double railLandscapeVisibleTarget, railPortraitVisibleTarget;
  final FontWeight emphasisWeight, headingWeight;
  final double heroCardHeight, borderWidth, cardBorderWidth;
  final double chromeBorderWidth, controlBorderWidth, focusUnderlineWidth;
  final double blurSigma, coverBlurSigma;
  final double cardOpacity, chromeOpacity, inkSplashOpacity;
  final double cardThumbAspectRatio, compactThumbWidth, compactThumbHeight;
  final double scrimHeight, gridMinItemWidth, gridCardAspectRatio;
  final double scrollCacheExtent;
  final double contextMenuWidth, dialogMaxWidth, sheetMaxWidth;
  final int gridTitleMaxLines;
  final double pillIndicatorThickness, pillIndicatorLength;

  final List<BoxShadow> cardShadows;
  final List<BoxShadow> floatingShadows;
  final List<BoxShadow> glassCardShadows;

  final Color surfaceColor, layer1SurfaceColor, cardColor, heroCardColor;
  final Color navSurfaceColor, navItemSelectedFillColor, controlFillColor;
  final Color borderColor, specularHighlightColor;
  final Color chromeBarColor, topBarScrolledColor, searchFillColor, searchBorderColor;
  final Color filterTonalBgColor, filterTonalFgColor, menuSurfaceColor;
  final Color toastBgColor, toastFgColor, toastBorderColor;
  final Color sectionTitleColor, settingsIconColor;
  final Color flyoutBorderColor, dividerColor;
  final Color hoverOverlayColor, dangerColor, onDangerColor, overlayScrimColor;
  final Color badgeBgColor, badgeFgColor;
  final Color ambientStartColor, ambientMidColor, ambientEndColor;
  final Color logInfoColor, logWarnColor, logErrorColor;
  final Color vipBadgeBg, vipBadgeFg;
  final Color windowBaseVeilColor, dialogSurfaceColor;
  final Color controlStrongBorderColor, selectedBorderColor;
  final Color captionCloseHoverBg, captionCloseHoverFg;
  final Color selectorSelectedFillColor, selectorSelectedFgColor;
  final Color selectorSelectedBorderColor, activeIconBgColor;
  final Color activeIconFgColor, activeIconBorderColor, selectedCardFillColor;
  final Color glassCardColor, glassCardBorderColor;
  final Color statusPillBgColor, statusPillBorderColor;

  Color get transparent => const Color(0x00000000);

  factory AppTokens.fromScheme({
    required ColorScheme colorScheme,
    required AppVisualStyle style,
    required bool supportsNativeWindowEffects,
    AppDensitySpec density = AppDensitySpec.standard,
    bool usesDesktopTypography = false,
  }) => _buildAppTokensFromScheme(
    colorScheme: colorScheme,
    style: style,
    supportsNativeWindowEffects: supportsNativeWindowEffects,
    density: density,
    usesDesktopTypography: usesDesktopTypography,
  );

  static AppTokens of(BuildContext context) {
    final extension = Theme.of(context).extension<AppTokens>();
    assert(extension != null, 'AppTokens is missing from ThemeData extensions.');
    return extension!;
  }

  @override
  AppTokens copyWith({
    AppVisualStyle? visualStyle,
    bool? isFluent,
    bool? usesAcrylicBlur,
    bool? supportsNativeWindowEffects,
    Color? surfaceColor,
    Color? layer1SurfaceColor,
    Color? cardColor,
    Color? heroCardColor,
    Color? navSurfaceColor,
    Color? controlFillColor,
    Color? borderColor,
  }) => _copyAppTokens(
    this,
    visualStyle: visualStyle,
    isFluent: isFluent,
    usesAcrylicBlur: usesAcrylicBlur,
    supportsNativeWindowEffects: supportsNativeWindowEffects,
    surfaceColor: surfaceColor,
    layer1SurfaceColor: layer1SurfaceColor,
    cardColor: cardColor,
    heroCardColor: heroCardColor,
    navSurfaceColor: navSurfaceColor,
    controlFillColor: controlFillColor,
    borderColor: borderColor,
  );

  @override
  AppTokens lerp(covariant ThemeExtension<AppTokens>? other, double t) =>
      _lerpAppTokens(this, other, t);
}
