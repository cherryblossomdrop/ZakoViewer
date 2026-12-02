import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_tokens.dart';

/// Unified context-menu trigger callback: non-null [globalPosition] for desktop
/// right-click, `null` for mobile long-press.
typedef ZakoContextMenuCallback = void Function(Offset? globalPosition);

/// Atomic surface card widget consuming `AppTokens` $f(x)$ and swallowing
/// desktop hover / secondary-click vs mobile ripple / long-press differences.
///
/// Never uses `BackdropFilter`.
class ZakoCard extends StatefulWidget {
  const ZakoCard({
    super.key,
    required this.child,
    this.padding,
    this.borderRadius,
    this.backgroundColor,
    this.borderColor,
    this.borderWidth,
    this.shadows,
    this.selected = false,
    this.onTap,
    this.onContextMenu,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final BorderRadius? borderRadius;
  final Color? backgroundColor;
  final Color? borderColor;
  final double? borderWidth;
  final List<BoxShadow>? shadows;
  final bool selected;
  final VoidCallback? onTap;
  final ZakoContextMenuCallback? onContextMenu;
  final Clip clipBehavior;

  @override
  State<ZakoCard> createState() => _ZakoCardState();
}

class _ZakoCardState extends State<ZakoCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    final isInteractive = widget.onTap != null || widget.onContextMenu != null;
    final resolvedRadius =
        widget.borderRadius ?? BorderRadius.circular(tokens.cardRadius);
    final baseBg = widget.backgroundColor ??
        (widget.selected
            ? Color.alphaBlend(
                colorScheme.primary.withValues(alpha: 0.12),
                tokens.cardColor,
              )
            : tokens.cardColor);
    final resolvedBg = (_hovered && isInteractive)
        ? Color.alphaBlend(tokens.hoverOverlayColor, baseBg)
        : baseBg;

    final resolvedBorderWidth = widget.borderWidth ?? tokens.cardBorderWidth;
    final baseBorderColor = widget.borderColor ??
        (widget.selected ? tokens.selectedBorderColor : tokens.borderColor);
    final resolvedBorderColor = (_hovered && isInteractive && !widget.selected)
        ? tokens.specularHighlightColor
        : baseBorderColor;
    final resolvedShadows = widget.shadows ?? tokens.cardShadows;
    final innerRadius = _deflateBorderRadius(
      resolvedRadius,
      resolvedBorderWidth,
    );

    Widget content = widget.padding != null
        ? Padding(padding: widget.padding!, child: widget.child)
        : widget.child;

    if (isInteractive) {
      content = Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: widget.onTap,
          onLongPress: widget.onContextMenu != null
              ? () => widget.onContextMenu!(null)
              : null,
          onSecondaryTapDown: widget.onContextMenu != null
              ? (details) => widget.onContextMenu!(details.globalPosition)
              : null,
          borderRadius: innerRadius,
          splashColor:
              colorScheme.primary.withValues(alpha: tokens.inkSplashOpacity),
          highlightColor: colorScheme.primary.withValues(
            alpha: tokens.inkSplashOpacity * 0.6,
          ),
          hoverColor: colorScheme.surface.withValues(alpha: 0),
          child: content,
        ),
      );
    }

    return MouseRegion(
      cursor: isInteractive ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: isInteractive ? (_) => setState(() => _hovered = true) : null,
      onExit: isInteractive ? (_) => setState(() => _hovered = false) : null,
      child: AnimatedContainer(
        duration: AppMotion.fast,
        curve: AppMotion.standard,
        decoration: BoxDecoration(
          color: resolvedBg,
          borderRadius: resolvedRadius,
          border: resolvedBorderWidth > 0
              ? Border.all(
                  color: resolvedBorderColor,
                  width: resolvedBorderWidth,
                )
              : null,
          boxShadow: resolvedShadows.isEmpty ? null : resolvedShadows,
        ),
        child: ClipRRect(
          borderRadius: innerRadius,
          clipBehavior: widget.clipBehavior,
          child: content,
        ),
      ),
    );
  }
}

BorderRadius _deflateBorderRadius(BorderRadius source, double delta) {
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
