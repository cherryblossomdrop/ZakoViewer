import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_style_selector_group.dart';

enum _CaptionGlyphKind { minimize, maximize, restore, close }

/// Frameless desktop custom title bar rendered when `usesCustomTitleBar` is true.
class ZakoWindowTitleBar extends ConsumerStatefulWidget {
  const ZakoWindowTitleBar({
    super.key,
    this.title = 'ZakoViewer',
    this.trailing,
  });

  final String title;
  final Widget? trailing;

  @override
  ConsumerState<ZakoWindowTitleBar> createState() => _ZakoWindowTitleBarState();
}

class _ZakoWindowTitleBarState extends ConsumerState<ZakoWindowTitleBar>
    with WidgetsBindingObserver {
  bool _isMaximized = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncMaximizedState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    _syncMaximizedState();
  }

  Future<void> _syncMaximizedState() async {
    if (!mounted) return;
    try {
      final bridge = ref.read(windowBridgeProvider);
      if (!bridge.usesCustomTitleBar) return;
      final maximized = await bridge.isMaximized();
      if (mounted && maximized != _isMaximized) {
        setState(() => _isMaximized = maximized);
      }
    } catch (_) {}
  }

  Future<void> _handleToggleMaximize() async {
    final bridge = ref.read(windowBridgeProvider);
    await bridge.toggleMaximize();
    await _syncMaximizedState();
  }

  @override
  Widget build(BuildContext context) {
    final windowBridge = ref.watch(windowBridgeProvider);
    if (!windowBridge.usesCustomTitleBar) {
      return const SizedBox.shrink();
    }

    final tokens = AppTokens.of(context);

    return SizedBox(
      height: tokens.titleBarHeight,
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => windowBridge.startDragging(),
              onDoubleTap: _handleToggleMaximize,
              child: const SizedBox.expand(),
            ),
          ),
          if (widget.trailing != null) ...[
            widget.trailing!,
            SizedBox(width: tokens.sm),
          ],
          const ZakoThemeModeToggleButton(asTitleBarSlot: true),
          _TitleBarButton(
            tooltip: '最小化',
            glyph: _CaptionGlyphKind.minimize,
            isCloseButton: false,
            onPressed: windowBridge.minimize,
          ),
          _TitleBarButton(
            tooltip: _isMaximized ? '还原窗口' : '最大化',
            glyph: _isMaximized
                ? _CaptionGlyphKind.restore
                : _CaptionGlyphKind.maximize,
            isCloseButton: false,
            onPressed: _handleToggleMaximize,
          ),
          _TitleBarButton(
            tooltip: '关闭窗口',
            glyph: _CaptionGlyphKind.close,
            isCloseButton: true,
            onPressed: windowBridge.close,
          ),
        ],
      ),
    );
  }
}

class _TitleBarButton extends StatefulWidget {
  const _TitleBarButton({
    required this.tooltip,
    required this.glyph,
    required this.isCloseButton,
    required this.onPressed,
  });

  final String tooltip;
  final _CaptionGlyphKind glyph;
  final bool isCloseButton;
  final VoidCallback onPressed;

  @override
  State<_TitleBarButton> createState() => _TitleBarButtonState();
}

class _TitleBarButtonState extends State<_TitleBarButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    final bgColor = _hovered
        ? (widget.isCloseButton
              ? tokens.captionCloseHoverBg
              : tokens.hoverOverlayColor)
        : tokens.transparent;
    final fgColor = _hovered && widget.isCloseButton
        ? tokens.captionCloseHoverFg
        : colorScheme.onSurface;

    final button = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: AppMotion.fast,
          curve: AppMotion.standard,
          width: tokens.titleBarButtonWidth,
          height: tokens.titleBarHeight,
          color: bgColor,
          alignment: Alignment.center,
          child: CustomPaint(
            size: Size.square(tokens.captionGlyphSize),
            painter: _WindowCaptionGlyphPainter(
              kind: widget.glyph,
              color: fgColor,
              isFluent: tokens.isFluent,
            ),
          ),
        ),
      ),
    );

    if (Overlay.maybeOf(context) != null) {
      return Tooltip(message: widget.tooltip, child: button);
    }
    return Semantics(label: widget.tooltip, button: true, child: button);
  }
}

class _WindowCaptionGlyphPainter extends CustomPainter {
  const _WindowCaptionGlyphPainter({
    required this.kind,
    required this.color,
    required this.isFluent,
  });

  final _CaptionGlyphKind kind;
  final Color color;
  final bool isFluent;

  @override
  void paint(Canvas canvas, Size size) {
    final strokeWidth = isFluent ? 1.0 : 1.35;
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = isFluent ? StrokeCap.butt : StrokeCap.round
      ..isAntiAlias = true;

    final w = size.width;
    final h = size.height;
    switch (kind) {
      case _CaptionGlyphKind.minimize:
        final y = (h / 2).roundToDouble() + 0.5;
        canvas.drawLine(Offset(0.0, y), Offset(w, y), paint);
      case _CaptionGlyphKind.maximize:
        final inset = strokeWidth / 2;
        final radius = Radius.circular(isFluent ? 1.5 : 2.2);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(inset, inset, w - strokeWidth, h - strokeWidth),
            radius,
          ),
          paint,
        );
      case _CaptionGlyphKind.restore:
        final inset = strokeWidth / 2;
        final r = isFluent ? 1.2 : 1.6;
        final radius = Radius.circular(r);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(inset, 2.5, w - 2.5 - inset, h - 2.5 - inset),
            radius,
          ),
          paint,
        );
        final backPath = Path()
          ..moveTo(2.5, 2.5)
          ..lineTo(2.5, inset + r)
          ..arcToPoint(
            Offset(2.5 + r, inset),
            radius: radius,
            clockwise: true,
          )
          ..lineTo(w - inset - r, inset)
          ..arcToPoint(
            Offset(w - inset, inset + r),
            radius: radius,
            clockwise: true,
          )
          ..lineTo(w - inset, h - 2.5 - r)
          ..arcToPoint(
            Offset(w - inset - r, h - 2.5),
            radius: radius,
            clockwise: true,
          )
          ..lineTo(w - 2.5, h - 2.5);
        canvas.drawPath(backPath, paint);
      case _CaptionGlyphKind.close:
        canvas.drawLine(const Offset(0.5, 0.5), Offset(w - 0.5, h - 0.5), paint);
        canvas.drawLine(Offset(w - 0.5, 0.5), Offset(0.5, h - 0.5), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _WindowCaptionGlyphPainter oldDelegate) {
    return oldDelegate.kind != kind ||
        oldDelegate.color != color ||
        oldDelegate.isFluent != isFluent;
  }
}
