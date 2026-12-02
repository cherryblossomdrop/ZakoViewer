import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_tokens.dart';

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

    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: resolvedColor,
        borderRadius: resolvedRadius,
        border: hasBorder
            ? Border.all(
                color: tokens.borderColor,
                width: tokens.borderWidth,
              )
            : null,
      ),
      child: padding != null ? Padding(padding: padding!, child: child) : child,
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
  });

  final Widget child;
  final bool showTopBorder;
  final bool showBottomBorder;
  final bool showRightBorder;
  final Color? colorOverride;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final hasBorder = tokens.chromeBorderWidth > 0;
    final borderSide = hasBorder
        ? BorderSide(
            color: tokens.flyoutBorderColor,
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

    return ClipRect(
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          if (tokens.blurSigma > 0.15)
            Positioned.fill(
              child: BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: tokens.blurSigma,
                  sigmaY: tokens.blurSigma,
                ),
                child: const SizedBox.expand(),
              ),
            ),
          decorated,
        ],
      ),
    );
  }
}
