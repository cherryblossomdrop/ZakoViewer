import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';

enum ZakoButtonVariant { filled, tonal, outlined, ghost, danger }

/// Atomic button consuming `AppTokens` $f(x)$ and handling desktop hover +
/// mobile ink ripple uniformly.
class ZakoButton extends StatefulWidget {
  const ZakoButton({
    super.key,
    required this.label,
    this.icon,
    this.trailingIcon = false,
    this.variant = ZakoButtonVariant.filled,
    this.onPressed,
    this.compact = false,
    this.expand = false,
    this.foregroundColor,
    this.backgroundColor,
    this.borderColor,
    this.borderRadius,
  });

  final String label;
  final IconData? icon;
  final bool trailingIcon;
  final ZakoButtonVariant variant;
  final VoidCallback? onPressed;
  final bool compact;
  final bool expand;
  final Color? foregroundColor;
  final Color? backgroundColor;
  final Color? borderColor;
  final BorderRadius? borderRadius;

  @override
  State<ZakoButton> createState() => _ZakoButtonState();
}

class _ZakoButtonState extends State<ZakoButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final enabled = widget.onPressed != null;
    final radius = widget.borderRadius ?? BorderRadius.circular(tokens.controlRadius);

    final Color defaultBgColor;
    final Color defaultFgColor;
    final Color? defaultBorderColor;
    final double defaultBorderWidth;

    switch (widget.variant) {
      case ZakoButtonVariant.filled:
        defaultBgColor = colorScheme.primary;
        defaultFgColor = colorScheme.onPrimary;
        defaultBorderColor = null;
        defaultBorderWidth = 0.0;
      case ZakoButtonVariant.tonal:
        defaultBgColor = tokens.filterTonalBgColor;
        defaultFgColor = tokens.filterTonalFgColor;
        defaultBorderColor =
            tokens.controlBorderWidth > 0 ? tokens.borderColor : null;
        defaultBorderWidth = tokens.controlBorderWidth;
      case ZakoButtonVariant.outlined:
        defaultBgColor = tokens.controlFillColor;
        defaultFgColor = colorScheme.onSurface;
        defaultBorderColor = tokens.controlBorderWidth > 0
            ? tokens.borderColor
            : colorScheme.outline;
        defaultBorderWidth = tokens.borderWidth;
      case ZakoButtonVariant.ghost:
        defaultBgColor = colorScheme.surface.withValues(alpha: 0);
        defaultFgColor = colorScheme.primary;
        defaultBorderColor = null;
        defaultBorderWidth = 0.0;
      case ZakoButtonVariant.danger:
        defaultBgColor = tokens.dangerColor;
        defaultFgColor = tokens.onDangerColor;
        defaultBorderColor = null;
        defaultBorderWidth = 0.0;
    }

    final resolvedBorderColor = widget.borderColor ?? defaultBorderColor;
    final resolvedBorderWidth =
        widget.borderColor != null ? tokens.borderWidth : defaultBorderWidth;

    final baseBg = widget.backgroundColor ?? defaultBgColor;
    final fgColor = widget.foregroundColor ?? defaultFgColor;

    final resolvedBg = (_hovered && enabled)
        ? Color.alphaBlend(tokens.hoverOverlayColor, baseBg)
        : baseBg;

    final iconWidget = widget.icon != null
        ? Icon(
            widget.icon,
            size: widget.compact ? tokens.iconSm : tokens.iconIntermediate,
            color: fgColor,
          )
        : null;
    final textWidget = Flexible(
      child: Text(
        widget.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: (widget.compact
                ? theme.textTheme.labelMedium
                : theme.textTheme.labelLarge)
            ?.copyWith(color: fgColor, fontWeight: tokens.emphasisWeight),
      ),
    );

    final children = <Widget>[
      if (iconWidget != null && !widget.trailingIcon) ...[
        iconWidget,
        SizedBox(width: widget.compact ? tokens.xs : tokens.sm),
      ],
      textWidget,
      if (iconWidget != null && widget.trailingIcon) ...[
        SizedBox(width: widget.compact ? tokens.xs : tokens.sm),
        iconWidget,
      ],
    ];

    final minHeight =
        widget.compact ? tokens.compactControlHeight : tokens.minTapTarget;

    final horizontalPadding = (widget.compact && widget.expand)
        ? tokens.sm
        : (widget.compact ? tokens.md : tokens.lg);

    final inner = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: horizontalPadding,
        vertical: widget.compact ? tokens.xxs : tokens.xs,
      ),
      child: Row(
        mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: children,
      ),
    );

    Widget result = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: enabled ? (_) => setState(() => _hovered = true) : null,
      onExit: enabled ? (_) => setState(() => _hovered = false) : null,
      child: AnimatedContainer(
        duration: AppMotion.fast,
        curve: AppMotion.standard,
        constraints: BoxConstraints(minHeight: minHeight),
        decoration: BoxDecoration(
          color: resolvedBg,
          borderRadius: radius,
          border: resolvedBorderColor != null && resolvedBorderWidth > 0
              ? Border.all(
                  color: resolvedBorderColor,
                  width: resolvedBorderWidth,
                )
              : null,
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.onPressed,
              borderRadius: radius,
              splashColor: fgColor.withValues(alpha: tokens.inkSplashOpacity),
              highlightColor:
                  fgColor.withValues(alpha: tokens.inkSplashOpacity * 0.6),
              hoverColor: colorScheme.surface.withValues(alpha: 0),
              child: Center(widthFactor: widget.expand ? null : 1.0, child: inner),
            ),
          ),
        ),
      ),
    );

    if (!enabled) {
      result = Opacity(opacity: 0.42, child: result);
    }
    if (widget.expand) {
      result = SizedBox(width: double.infinity, child: result);
    }
    return result;
  }
}

/// Atomic icon button consuming `AppTokens` $f(x)$ with unified Tooltip, hover,
/// and ripple handling.
class ZakoIconButton extends StatefulWidget {
  const ZakoIconButton({
    super.key,
    required this.icon,
    this.tooltip,
    this.onPressed,
    this.tonal = false,
    this.active = false,
    this.iconSize,
    this.iconColor,
    this.buttonSize,
  });

  final IconData icon;
  final String? tooltip;
  final VoidCallback? onPressed;
  final bool tonal;
  final bool active;
  final double? iconSize;
  final Color? iconColor;
  final double? buttonSize;

  @override
  State<ZakoIconButton> createState() => _ZakoIconButtonState();
}

class _ZakoIconButtonState extends State<ZakoIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final enabled = widget.onPressed != null;
    final size = widget.buttonSize ?? tokens.filterButtonSize;
    final radius = BorderRadius.circular(tokens.controlRadius);

    final Color baseBg;
    final Color fgColor;
    final Color? borderColor;
    final double borderWidth;

    if (widget.active) {
      baseBg = tokens.activeIconBgColor;
      fgColor = widget.iconColor ?? tokens.activeIconFgColor;
      borderColor =
          tokens.controlBorderWidth > 0 ? tokens.activeIconBorderColor : null;
      borderWidth = tokens.controlBorderWidth;
    } else if (widget.tonal) {
      baseBg = tokens.filterTonalBgColor;
      fgColor = widget.iconColor ?? tokens.filterTonalFgColor;
      borderColor = tokens.controlBorderWidth > 0 ? tokens.borderColor : null;
      borderWidth = tokens.controlBorderWidth;
    } else {
      baseBg = colorScheme.surface.withValues(alpha: 0);
      fgColor = widget.iconColor ?? colorScheme.onSurface;
      borderColor = null;
      borderWidth = 0.0;
    }

    final resolvedBg = (_hovered && enabled)
        ? Color.alphaBlend(tokens.hoverOverlayColor, baseBg)
        : baseBg;

    Widget button = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: enabled ? (_) => setState(() => _hovered = true) : null,
      onExit: enabled ? (_) => setState(() => _hovered = false) : null,
      child: AnimatedContainer(
        duration: AppMotion.fast,
        curve: AppMotion.standard,
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: resolvedBg,
          borderRadius: radius,
          border: borderColor != null && borderWidth > 0
              ? Border.all(color: borderColor, width: borderWidth)
              : null,
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.onPressed,
              borderRadius: radius,
              splashColor: fgColor.withValues(alpha: tokens.inkSplashOpacity),
              highlightColor:
                  fgColor.withValues(alpha: tokens.inkSplashOpacity * 0.6),
              hoverColor: colorScheme.surface.withValues(alpha: 0),
              child: Center(
                child: Icon(
                  widget.icon,
                  size: widget.iconSize ?? tokens.iconMd,
                  color: fgColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    if (!enabled) {
      button = Opacity(opacity: 0.42, child: button);
    }
    if (widget.tooltip != null) {
      if (Overlay.maybeOf(context) != null) {
        button = Tooltip(message: widget.tooltip, child: button);
      } else {
        button = Semantics(
          label: widget.tooltip,
          button: true,
          child: button,
        );
      }
    }
    return button;
  }
}
