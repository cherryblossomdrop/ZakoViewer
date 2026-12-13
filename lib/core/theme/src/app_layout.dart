import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'app_tokens.dart';

/// Pure width-driven breakpoint tiers orthogonal to `AppVisualStyle`.
enum AppWidthTier { compact, medium, expanded }

/// Pure viewport geometry layout function $g(w, h)$ governing shell navigation,
/// short-wide aspect-ratio protection, split detail, and grid columns.
class AppLayoutSpec {
  const AppLayoutSpec({
    required this.width,
    required this.height,
    required this.tier,
  });

  factory AppLayoutSpec.fromSize(Size size) {
    final width = size.width;
    final AppWidthTier tier;
    if (width < AppTokens.compactMaxWidth) {
      tier = AppWidthTier.compact;
    } else if (width < AppTokens.expandedMinWidth) {
      tier = AppWidthTier.medium;
    } else {
      tier = AppWidthTier.expanded;
    }
    return AppLayoutSpec(width: width, height: size.height, tier: tier);
  }

  factory AppLayoutSpec.fromWidth(double width) =>
      AppLayoutSpec.fromSize(Size(width, 800.0));

  final double width;
  final double height;
  final AppWidthTier tier;

  double get aspectRatio => height > 0 ? width / height : 1.0;
  bool get isCompact => tier == AppWidthTier.compact;
  bool get isMedium => tier == AppWidthTier.medium;
  bool get isExpanded => tier == AppWidthTier.expanded;
  bool get isShortViewport => height < 520.0;
  bool get isShortWide => height < 520.0 && aspectRatio >= 1.15;
  bool get useSideNav => !isCompact || isShortWide;
  bool get isSideNavExtended =>
      width > AppTokens.sideNavExpandedMinWidth && !isShortViewport;
  bool get isSplitDetail =>
      width >= AppTokens.expandedMinWidth || (isShortWide && width >= 540.0);

  int gridColumns({double minItemWidth = 184.0}) {
    if (width < 320.0) return 1;
    if (isCompact) return 2;
    if (isMedium) return 3;
    return math.max(4, (width / minItemWidth).floor());
  }
}
