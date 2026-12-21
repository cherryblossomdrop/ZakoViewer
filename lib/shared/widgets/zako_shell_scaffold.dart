import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_shell_nav.dart';

/// Descriptor for a top-level navigation destination inside [ZakoShellScaffold].
@immutable
class ZakoShellDestination {
  const ZakoShellDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

/// Exposes bottom overlay inset height so scrollable feeds pad beneath Acrylic bars.
class ZakoShellInsets extends InheritedWidget {
  const ZakoShellInsets({
    super.key,
    required this.bottomOverlayInset,
    required super.child,
  });

  final double bottomOverlayInset;

  static double bottomOf(BuildContext context) {
    final widget = context.dependOnInheritedWidgetOfExactType<ZakoShellInsets>();
    return widget?.bottomOverlayInset ?? 0;
  }

  @override
  bool updateShouldNotify(covariant ZakoShellInsets oldWidget) {
    return oldWidget.bottomOverlayInset != bottomOverlayInset;
  }
}

/// Encapsulates MD3 vs WinUI 3 navigation chrome and Layer 0 / Layer 1 surfaces.
class ZakoShellScaffold extends ConsumerWidget {
  const ZakoShellScaffold({
    super.key,
    required this.destinations,
    required this.currentIndex,
    required this.onSelectIndex,
    required this.body,
  });

  final List<ZakoShellDestination> destinations;
  final int currentIndex;
  final ValueChanged<int> onSelectIndex;
  final Widget body;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final style = ref.watch(visualStyleProvider);
    final windowBridge = ref.watch(windowBridgeProvider);
    final usesCustomTitleBar = windowBridge.usesCustomTitleBar;
    final transparentRoot =
        windowBridge.supportsNativeWindowEffects &&
        style != AppVisualStyle.material3;

    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = AppLayoutSpec.fromSize(constraints.biggest);
        final useSideNav = layout.useSideNav;
        final isExpanded = layout.isSideNavExtended;
        final extendBodyForAcrylic =
            !useSideNav && style == AppVisualStyle.fluentAcrylic;
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        final bottomInset = extendBodyForAcrylic
            ? (tokens.navBarHeight + safeBottom)
            : (!usesCustomTitleBar && useSideNav ? safeBottom : 0.0);

        final shellContent = ZakoShellInsets(
          bottomOverlayInset: bottomInset,
          child: Row(
            children: [
              if (useSideNav)
                ZakoAdaptiveSideNav(
                  destinations: destinations,
                  currentIndex: currentIndex,
                  extended: isExpanded,
                  onSelectIndex: onSelectIndex,
                ),
              Expanded(
                child: SafeArea(
                  top: false,
                  bottom: false,
                  left: !usesCustomTitleBar && !useSideNav,
                  right: !usesCustomTitleBar,
                  child: _Layer1ContentPane(
                    hasSideNav: useSideNav,
                    usesCustomTitleBar: usesCustomTitleBar,
                    child: body,
                  ),
                ),
              ),
            ],
          ),
        );

        return DecoratedBox(
          decoration: _buildLayer0Decoration(tokens, style, transparentRoot),
          child: Scaffold(
            backgroundColor: tokens.transparent,
            extendBody: extendBodyForAcrylic,
            body: shellContent,
            bottomNavigationBar: !useSideNav
                ? ZakoAdaptiveBottomNav(
                    destinations: destinations,
                    currentIndex: currentIndex,
                    onSelectIndex: onSelectIndex,
                  )
                : null,
          ),
        );
      },
    );
  }

  BoxDecoration _buildLayer0Decoration(
    AppTokens tokens,
    AppVisualStyle style,
    bool transparentRoot,
  ) {
    if (!transparentRoot && style == AppVisualStyle.material3) {
      return BoxDecoration(color: tokens.surfaceColor);
    }
    return BoxDecoration(color: tokens.transparent);
  }
}

class _Layer1ContentPane extends StatelessWidget {
  const _Layer1ContentPane({
    required this.hasSideNav,
    required this.usesCustomTitleBar,
    required this.child,
  });

  final bool hasSideNav;
  final bool usesCustomTitleBar;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final useRoundedCorner =
        hasSideNav && usesCustomTitleBar && tokens.isFluent && tokens.layer1Radius > 0;
    final resolvedRadius = useRoundedCorner ? tokens.layer1Radius : 0.0;
    final borderRadius = resolvedRadius > 0
        ? BorderRadius.only(topLeft: Radius.circular(resolvedRadius))
        : BorderRadius.zero;
    final hasChromeBorder = hasSideNav && tokens.chromeBorderWidth > 0;

    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: borderRadius,
        clipBehavior: Clip.antiAlias,
        child: CustomPaint(
          foregroundPainter: hasChromeBorder
              ? _Layer1CornerBorderPainter(
                  radius: resolvedRadius,
                  borderColor: tokens.borderColor,
                  borderWidth: tokens.chromeBorderWidth,
                )
              : null,
          child: ColoredBox(
            color: tokens.layer1SurfaceColor,
            child: RepaintBoundary(child: child),
          ),
        ),
      ),
    );
  }
}

class _Layer1CornerBorderPainter extends CustomPainter {
  const _Layer1CornerBorderPainter({
    required this.radius,
    required this.borderColor,
    required this.borderWidth,
  });

  final double radius;
  final Color borderColor;
  final double borderWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final half = borderWidth / 2;
    final path = Path()..moveTo(half, size.height);
    if (radius <= 0) {
      path.lineTo(half, 0.0);
    } else {
      final innerRadius = math.max(0.0, radius - half);
      path
        ..lineTo(half, radius)
        ..arcToPoint(
          Offset(radius, half),
          radius: Radius.circular(innerRadius),
          clockwise: true,
        )
        ..lineTo(size.width, half);
    }
    final paint = Paint()
      ..color = borderColor
      ..strokeWidth = borderWidth
      ..style = PaintingStyle.stroke;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _Layer1CornerBorderPainter oldDelegate) {
    return oldDelegate.radius != radius ||
        oldDelegate.borderColor != borderColor ||
        oldDelegate.borderWidth != borderWidth;
  }
}
