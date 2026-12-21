import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';

/// Subtle neutral luminosity sheen overlaid on blurred Fluent Acrylic surfaces.
class ZakoAcrylicGlassSheen extends StatelessWidget {
  const ZakoAcrylicGlassSheen({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    if (!tokens.usesAcrylicBlur || tokens.blurSigma <= 0.15) {
      return const SizedBox.shrink();
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.fromRGBO(255, 255, 255, isDark ? 0.07 : 0.16),
              const Color(0x00FFFFFF),
            ],
          ),
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

/// Adaptive surface container respecting MD3, WinUI Mica, and WinUI Acrylic.
///
/// [enableBackdropBlur] MUST remain false inside scrolling list/grid items.
class ZakoGlassSurface extends StatelessWidget {
  const ZakoGlassSurface({
    super.key,
    required this.child,
    this.borderRadius,
    this.padding,
    this.colorOverride,
    this.showBorder,
    this.enableBackdropBlur = false,
  });

  final Widget child;
  final BorderRadius? borderRadius;
  final EdgeInsetsGeometry? padding;
  final Color? colorOverride;
  final bool? showBorder;
  final bool enableBackdropBlur;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final resolvedRadius =
        borderRadius ?? BorderRadius.circular(tokens.cardRadius);
    final resolvedColor = colorOverride ?? tokens.cardColor;
    final hasBorder = showBorder ?? (tokens.cardBorderWidth > 0);
    final applyBlur = enableBackdropBlur && tokens.blurSigma > 0.15;
    final innerRadius = hasBorder
        ? _deflateGlassRadius(resolvedRadius, tokens.borderWidth)
        : resolvedRadius;
    final paddedChild =
        padding != null ? Padding(padding: padding!, child: child) : child;

    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: resolvedColor,
        borderRadius: resolvedRadius,
        border: hasBorder
            ? Border.all(
                color: applyBlur ? tokens.flyoutBorderColor : tokens.borderColor,
                width: tokens.borderWidth,
              )
            : null,
      ),
      child: ClipRRect(
        borderRadius: innerRadius,
        child: paddedChild,
      ),
    );

    if (!enableBackdropBlur) {
      return box;
    }

    return ClipRRect(
      borderRadius: resolvedRadius,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          if (applyBlur)
            Positioned.fill(
              child: BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: tokens.blurSigma,
                  sigmaY: tokens.blurSigma,
                ),
                child: const SizedBox.expand(),
              ),
            ),
          if (applyBlur) const Positioned.fill(child: ZakoAcrylicGlassSheen()),
          box,
        ],
      ),
    );
  }
}

/// Floating/pinned chrome bar surface (top bars, bottom bars, sidebars).
/// Keeps [child] at a constant tree depth across MD3/Mica/Acrylic switches.
class ZakoChromeBarSurface extends StatelessWidget {
  const ZakoChromeBarSurface({
    super.key,
    required this.child,
    this.showTopBorder = false,
    this.showBottomBorder = false,
    this.showRightBorder = false,
    this.colorOverride,
    this.borderColorOverride,
    this.borderWidthOverride,
    this.enableBlur = true,
  });

  final Widget child;
  final bool showTopBorder;
  final bool showBottomBorder;
  final bool showRightBorder;
  final Color? colorOverride;
  final Color? borderColorOverride;
  final double? borderWidthOverride;
  final bool enableBlur;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final applyBlur = enableBlur && tokens.blurSigma > 0.15;
    final resolvedBorderWidth = borderWidthOverride ?? tokens.chromeBorderWidth;
    final hasBorder = resolvedBorderWidth > 0;
    final resolvedBorderColor = borderColorOverride ??
        (applyBlur ? tokens.flyoutBorderColor : tokens.borderColor);
    final borderSide = hasBorder
        ? BorderSide(
            color: resolvedBorderColor,
            width: resolvedBorderWidth,
          )
        : BorderSide.none;

    final decorated = DecoratedBox(
      decoration: BoxDecoration(
        color: colorOverride ?? tokens.chromeBarColor,
        border: hasBorder
            ? Border(
                top: showTopBorder ? borderSide : BorderSide.none,
                bottom: showBottomBorder ? borderSide : BorderSide.none,
                right: showRightBorder ? borderSide : BorderSide.none,
              )
            : null,
      ),
      child: child,
    );

    if (!applyBlur) {
      return decorated;
    }

    return ClipRect(
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          Positioned.fill(
            child: BackdropFilter(
              filter: ImageFilter.blur(
                sigmaX: tokens.blurSigma,
                sigmaY: tokens.blurSigma,
              ),
              child: const SizedBox.expand(),
            ),
          ),
          const Positioned.fill(child: ZakoAcrylicGlassSheen()),
          decorated,
        ],
      ),
    );
  }
}

/// Lightweight, non-interactive ambient halo backdrop for Material 3 pages.
///
/// Uses a `RepaintBoundary`-cached `CustomPaint` with 3 wide radial gradients
/// derived from the active `ColorScheme` (zero `BackdropFilter`).
/// In Fluent Mica / Acrylic modes it passes [child] straight through so native
/// window translucency is never obscured.
class ZakoAmbientHaloBackdrop extends StatelessWidget {
  const ZakoAmbientHaloBackdrop({
    super.key,
    required this.child,
  });

  static const Key backdropLayerKey = ValueKey<String>(
    'zako_ambient_halo_backdrop_layer',
  );

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    if (tokens.visualStyle != AppVisualStyle.material3) {
      return child;
    }
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: RepaintBoundary(
            key: backdropLayerKey,
            child: IgnorePointer(
              child: CustomPaint(
                painter: _AmbientHaloPainter(
                  baseColor: tokens.surfaceColor,
                  primaryHalo: colorScheme.primary.withValues(
                    alpha: isDark ? 0.10 : 0.14,
                  ),
                  tertiaryHalo: colorScheme.tertiary.withValues(
                    alpha: isDark ? 0.08 : 0.12,
                  ),
                  secondaryContainerHalo: colorScheme.secondaryContainer
                      .withValues(alpha: isDark ? 0.11 : 0.16),
                ),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _AmbientHaloPainter extends CustomPainter {
  const _AmbientHaloPainter({
    required this.baseColor,
    required this.primaryHalo,
    required this.tertiaryHalo,
    required this.secondaryContainerHalo,
  });

  final Color baseColor;
  final Color primaryHalo;
  final Color tertiaryHalo;
  final Color secondaryContainerHalo;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.drawRect(bounds, Paint()..color = baseColor);
    if (size.isEmpty) return;

    final maxDim = math.max(size.width, size.height);
    _paintHalo(
      canvas,
      bounds,
      center: Offset(size.width * 0.88, size.height * 0.08),
      radius: maxDim * 0.72,
      color: primaryHalo,
      midFactor: 0.38,
      midStop: 0.45,
    );
    _paintHalo(
      canvas,
      bounds,
      center: Offset(size.width * 0.06, size.height * 0.48),
      radius: maxDim * 0.68,
      color: tertiaryHalo,
      midFactor: 0.36,
      midStop: 0.46,
    );
    _paintHalo(
      canvas,
      bounds,
      center: Offset(size.width * 0.82, size.height * 0.92),
      radius: maxDim * 0.74,
      color: secondaryContainerHalo,
      midFactor: 0.38,
      midStop: 0.48,
    );
  }

  void _paintHalo(
    Canvas canvas,
    Rect bounds, {
    required Offset center,
    required double radius,
    required Color color,
    required double midFactor,
    required double midStop,
  }) {
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          color,
          color.withValues(alpha: color.a * midFactor),
          const Color(0x00000000),
        ],
        stops: [0.0, midStop, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawRect(bounds, paint);
  }

  @override
  bool shouldRepaint(covariant _AmbientHaloPainter oldDelegate) {
    return oldDelegate.baseColor != baseColor ||
        oldDelegate.primaryHalo != primaryHalo ||
        oldDelegate.tertiaryHalo != tertiaryHalo ||
        oldDelegate.secondaryContainerHalo != secondaryContainerHalo;
  }
}

BorderRadius _deflateGlassRadius(BorderRadius source, double delta) {
  if (delta <= 0) return source;
  Radius deflate(Radius r) => Radius.elliptical(
    math.max(0.0, r.x - delta),
    math.max(0.0, r.y - delta),
  );
  return BorderRadius.only(
    topLeft: deflate(source.topLeft),
    topRight: deflate(source.topRight),
    bottomLeft: deflate(source.bottomLeft),
    bottomRight: deflate(source.bottomRight),
  );
}
