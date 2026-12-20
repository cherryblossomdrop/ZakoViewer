import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';

/// Platform-aware scroll behavior supporting desktop pointer dragging and compact scrollbars.
class ZakoScrollBehavior extends MaterialScrollBehavior {
  const ZakoScrollBehavior({required this.isDesktopPointer});

  final bool isDesktopPointer;

  @override
  Set<PointerDeviceKind> get dragDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.stylus,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.unknown,
  };

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    if (!isDesktopPointer) {
      return super.buildScrollbar(context, child, details);
    }
    final isVertical =
        details.direction == AxisDirection.down ||
        details.direction == AxisDirection.up;
    if (!isVertical) {
      return child;
    }
    return Scrollbar(
      controller: details.controller,
      thumbVisibility: false,
      interactive: true,
      child: child,
    );
  }

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    if (isDesktopPointer) {
      return child;
    }
    return super.buildOverscrollIndicator(context, child, details);
  }

  @override
  bool shouldNotify(covariant ZakoScrollBehavior oldDelegate) {
    return oldDelegate.isDesktopPointer != isDesktopPointer;
  }
}
