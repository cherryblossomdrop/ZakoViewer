import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Viewport density tiers derived from bounded $d(w, h)$ evaluation.
enum AppDensityTier { compact, standard, comfortable }

/// Bounded dynamic density $d(w, h)$ with touch tap-target protection and
/// global `TextScaler` upper-bound guard.
@immutable
class AppDensitySpec {
  const AppDensitySpec({
    required this.tier,
    required this.spacingScale,
    required this.verticalScale,
    required this.controlScale,
    required this.fontScale,
    required this.iconScale,
    required this.minTapTarget,
    required this.maxTextScaleFactor,
  });

  /// Baseline density preserving 1.0x scales and 40dp touch tap target.
  static const AppDensitySpec standard = AppDensitySpec(
    tier: AppDensityTier.standard,
    spacingScale: 1.0,
    verticalScale: 1.0,
    controlScale: 1.0,
    fontScale: 1.0,
    iconScale: 1.0,
    minTapTarget: 40.0,
    maxTextScaleFactor: 1.20,
  );

  final AppDensityTier tier;
  final double spacingScale;
  final double verticalScale;
  final double controlScale;
  final double fontScale;
  final double iconScale;
  final double minTapTarget;
  final double maxTextScaleFactor;

  factory AppDensitySpec.resolve({
    required Size viewportSize,
    required bool isDesktopPointer,
  }) {
    final w = viewportSize.width;
    final h = viewportSize.height;
    final aspect = h > 0 ? w / h : 1.0;
    final isShortWide = h < 520.0 && aspect >= 1.15;

    final double widthSpacing = w < 400.0
        ? (0.78 + ((w - 280.0) / 120.0).clamp(0.0, 1.0) * 0.22)
        : (w <= 1360.0
            ? 1.0
            : (1.0 + ((w - 1360.0) / 560.0).clamp(0.0, 1.0) * 0.10));
    final double heightSpacing = h < 540.0
        ? (0.78 + ((h - 320.0) / 220.0).clamp(0.0, 1.0) * 0.22)
        : 1.0;
    final double spacingScale = (w < 400.0 || h < 540.0)
        ? math.min(widthSpacing, heightSpacing).clamp(0.78, 1.0)
        : widthSpacing.clamp(1.0, 1.10);

    double verticalScale;
    if (h < 540.0) {
      final t = ((h - 320.0) / 220.0).clamp(0.0, 1.0);
      verticalScale = 0.72 + t * 0.28;
      if (isShortWide) {
        verticalScale = math.min(verticalScale, 0.84);
      }
    } else if (h > 1080.0) {
      final t = ((h - 1080.0) / 540.0).clamp(0.0, 1.0);
      verticalScale = 1.0 + t * 0.06;
    } else {
      verticalScale = 1.0;
    }
    verticalScale = verticalScale.clamp(0.72, 1.06);

    double fontScale;
    if (w < 380.0 || h < 460.0) {
      final wt = ((w - 280.0) / 100.0).clamp(0.0, 1.0);
      final ht = ((h - 300.0) / 160.0).clamp(0.0, 1.0);
      fontScale = 0.92 + math.min(wt, ht) * 0.04;
    } else if (w < 400.0) {
      fontScale = 0.96 + ((w - 380.0) / 20.0) * 0.04;
    } else if (w > 1600.0) {
      fontScale = 1.0 + ((w - 1600.0) / 400.0).clamp(0.0, 1.0) * 0.04;
    } else {
      fontScale = 1.0;
    }
    fontScale = fontScale.clamp(0.92, 1.04);

    double iconScale;
    if (w < 380.0 || h < 480.0) {
      final wt = ((w - 280.0) / 100.0).clamp(0.0, 1.0);
      final ht = ((h - 320.0) / 160.0).clamp(0.0, 1.0);
      iconScale = 0.88 + math.min(wt, ht) * 0.07;
    } else if (w < 400.0) {
      iconScale = 0.95 + ((w - 380.0) / 20.0) * 0.05;
    } else if (w >= 1600.0) {
      iconScale = 1.05;
    } else if (w > 1440.0) {
      iconScale = 1.0 + ((w - 1440.0) / 160.0) * 0.05;
    } else {
      iconScale = 1.0;
    }
    iconScale = iconScale.clamp(0.88, 1.06);

    final double minTapTarget;
    final double controlScale;
    if (!isDesktopPointer) {
      minTapTarget = (w >= 1200.0 && h >= 720.0) ? 42.0 : 40.0;
      controlScale = (w < 380.0 || h < 500.0)
          ? 0.94
          : (w >= 1600.0 ? 1.05 : 1.0);
    } else if (w < 480.0 || h < 560.0) {
      minTapTarget = 30.0;
      controlScale = 0.88;
    } else if (w >= 1600.0) {
      minTapTarget = 36.0;
      controlScale = 1.0;
    } else {
      minTapTarget = 34.0;
      controlScale = 0.94;
    }

    final AppDensityTier tier;
    if (w < 400.0 || h < 540.0) {
      tier = AppDensityTier.compact;
    } else if (w >= 1440.0 && h >= 760.0) {
      tier = AppDensityTier.comfortable;
    } else {
      tier = AppDensityTier.standard;
    }

    final maxTextScaleFactor = (w < 380.0 || h < 460.0) ? 1.12 : 1.20;

    return AppDensitySpec(
      tier: tier,
      spacingScale: spacingScale,
      verticalScale: verticalScale,
      controlScale: controlScale,
      fontScale: fontScale,
      iconScale: iconScale,
      minTapTarget: minTapTarget,
      maxTextScaleFactor: maxTextScaleFactor,
    );
  }

  /// Clamps incoming system [TextScaler] so extreme font scaling never overflows.
  TextScaler clampTextScaler(TextScaler scaler) {
    return scaler.clamp(
      minScaleFactor: 0.85,
      maxScaleFactor: maxTextScaleFactor,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is AppDensitySpec &&
            other.tier == tier &&
            other.spacingScale == spacingScale &&
            other.verticalScale == verticalScale &&
            other.controlScale == controlScale &&
            other.fontScale == fontScale &&
            other.iconScale == iconScale &&
            other.minTapTarget == minTapTarget &&
            other.maxTextScaleFactor == maxTextScaleFactor);
  }

  @override
  int get hashCode => Object.hash(
        tier,
        spacingScale,
        verticalScale,
        controlScale,
        fontScale,
        iconScale,
        minTapTarget,
        maxTextScaleFactor,
      );
}
