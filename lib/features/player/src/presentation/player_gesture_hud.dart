import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../../../../core/player/player_kernel_adapter.dart' show PlayerHudKind;
import '../../../../core/theme/app_motion.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../shared/widgets/zako_controls.dart';

/// Borderless lightweight transient gesture HUD layered by feedback type.
class GestureHudOverlay extends StatelessWidget {
  const GestureHudOverlay({
    super.key,
    required this.icon,
    required this.label,
    this.progress,
    this.kind,
    this.topBarVisible = false,
    this.useSafeArea = false,
  });

  final IconData icon;
  final String label;
  final double? progress;
  final PlayerHudKind? kind;
  final bool topBarVisible;
  final bool useSafeArea;

  Widget _wrapAcrylicBlur({
    required bool useAcrylic,
    required double blurSigma,
    required BorderRadius? borderRadius,
    required Widget child,
  }) {
    if (!useAcrylic) return child;
    final filter = ImageFilter.blur(
      sigmaX: blurSigma * 0.5,
      sigmaY: blurSigma * 0.5,
    );
    if (borderRadius == null) {
      return ClipOval(child: BackdropFilter(filter: filter, child: child));
    }
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(filter: filter, child: child),
    );
  }

  Widget _animatedHudIcon(AppTokens tokens, double size) {
    return AnimatedSwitcher(
      duration: AppMotion.fast,
      switchInCurve: AppMotion.emphasized,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.84, end: 1.0).animate(anim),
          child: child,
        ),
      ),
      child: Icon(
        icon,
        key: ValueKey(kind ?? icon),
        size: size,
        color: tokens.badgeFgColor,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final useAcrylic = tokens.usesAcrylicBlur && tokens.blurSigma > 0.15;
    final outerShadow = [
      BoxShadow(
        color: tokens.badgeBgColor.withValues(alpha: 0.28),
        blurRadius: 14.0,
        blurStyle: BlurStyle.outer,
        offset: Offset.zero,
      ),
    ];

    if (kind == PlayerHudKind.play || kind == PlayerHudKind.pause) {
      final circleSurface = DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.badgeBgColor.withValues(alpha: useAcrylic ? 0.44 : 0.56),
          shape: BoxShape.circle,
          boxShadow: outerShadow,
        ),
        child: Padding(
          padding: EdgeInsets.all(tokens.md),
          child: _animatedHudIcon(tokens, tokens.iconLg),
        ),
      );
      return IgnorePointer(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _wrapAcrylicBlur(
                useAcrylic: useAcrylic,
                blurSigma: tokens.blurSigma,
                borderRadius: null,
                child: circleSurface,
              ),
              if (label.isNotEmpty) ...[
                SizedBox(height: tokens.xs),
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: tokens.badgeFgColor,
                    fontWeight: tokens.emphasisWeight,
                    shadows: [
                      Shadow(
                        color: tokens.badgeBgColor.withValues(alpha: 0.65),
                        blurRadius: 8.0,
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (kind == PlayerHudKind.speedBoost) {
      final pillRadius = BorderRadius.circular(tokens.pillRadius);
      final pill = _wrapAcrylicBlur(
        useAcrylic: useAcrylic,
        blurSigma: tokens.blurSigma,
        borderRadius: pillRadius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.badgeBgColor.withValues(alpha: useAcrylic ? 0.44 : 0.62),
            borderRadius: pillRadius,
            boxShadow: outerShadow,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.md,
              vertical: tokens.compact,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: tokens.iconSm, color: tokens.badgeFgColor),
                SizedBox(width: tokens.xs),
                Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: tokens.badgeFgColor,
                    fontWeight: tokens.emphasisWeight,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      final topOffset = topBarVisible ? tokens.minTapTarget + tokens.md : tokens.md;
      final aligned = Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.only(top: topOffset),
          child: pill,
        ),
      );
      return IgnorePointer(
        child: useSafeArea ? SafeArea(bottom: false, child: aligned) : aligned,
      );
    }

    final hudRadius = BorderRadius.circular(
      progress != null ? tokens.dialogRadius : tokens.pillRadius,
    );
    final hudSurface = DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.badgeBgColor.withValues(alpha: useAcrylic ? 0.46 : 0.66),
        borderRadius: hudRadius,
        boxShadow: outerShadow,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.md,
          vertical: tokens.sm,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _animatedHudIcon(tokens, tokens.iconMd),
                SizedBox(width: tokens.xs),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: tokens.badgeFgColor,
                      fontWeight: tokens.emphasisWeight,
                    ),
                  ),
                ),
              ],
            ),
            if (progress != null) ...[
              SizedBox(height: tokens.xs),
              SizedBox(
                width: tokens.compactThumbWidth,
                child: ZakoProgressBar(value: progress!.clamp(0.0, 1.0)),
              ),
            ],
          ],
        ),
      ),
    );

    return IgnorePointer(
      child: Center(
        child: _wrapAcrylicBlur(
          useAcrylic: useAcrylic,
          blurSigma: tokens.blurSigma,
          borderRadius: hudRadius,
          child: hudSurface,
        ),
      ),
    );
  }
}
