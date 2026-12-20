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
    this.enableBlur = true,
  });

  final Widget child;
  final bool showTopBorder;
  final bool showBottomBorder;
  final bool showRightBorder;
  final Color? colorOverride;
  final bool enableBlur;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final applyBlur = enableBlur && tokens.blurSigma > 0.15;
    final hasBorder = tokens.chromeBorderWidth > 0;
    final borderSide = hasBorder
        ? BorderSide(
            color: applyBlur ? tokens.flyoutBorderColor : tokens.borderColor,
            width: tokens.chromeBorderWidth,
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
