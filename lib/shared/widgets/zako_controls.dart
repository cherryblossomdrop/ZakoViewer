import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_button.dart';
import 'zako_card.dart';

/// Style-aware toggle switch: Material 3 [Switch] vs WinUI 3 ToggleSwitch.
class ZakoSwitch extends StatefulWidget {
  const ZakoSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  State<ZakoSwitch> createState() => _ZakoSwitchState();
}

class _ZakoSwitchState extends State<ZakoSwitch> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    if (!tokens.isFluent) {
      return Switch(
        value: widget.value,
        onChanged: widget.onChanged,
      );
    }

    final colorScheme = Theme.of(context).colorScheme;
    final enabled = widget.onChanged != null;
    final trackColor = widget.value
        ? (_hovered && enabled
              ? Color.alphaBlend(tokens.hoverOverlayColor, colorScheme.primary)
              : colorScheme.primary)
        : (_hovered && enabled
              ? Color.alphaBlend(tokens.hoverOverlayColor, tokens.controlFillColor)
              : tokens.controlFillColor);
    final thumbColor =
        widget.value ? colorScheme.onPrimary : tokens.controlStrongBorderColor;
    final borderColor =
        widget.value ? colorScheme.primary : tokens.controlStrongBorderColor;
    final thumbWidth = (_pressed && enabled)
        ? 17.0
        : ((_hovered && enabled) ? 14.0 : 12.0);
    final thumbHeight = (_pressed || _hovered) && enabled ? 14.0 : 12.0;
    final trackHorizontalPadding =
        (_pressed || _hovered) && enabled ? 2.0 : 3.0;
    final pillBorderRadius = BorderRadius.circular(tokens.pillRadius);

    Widget control = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: enabled ? (_) => setState(() => _hovered = true) : null,
      onExit: enabled ? (_) => setState(() => _hovered = false) : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        onTap: enabled ? () => widget.onChanged!(!widget.value) : null,
        child: Semantics(
          toggled: widget.value,
          enabled: enabled,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: tokens.minTapTarget,
              minHeight: tokens.minTapTarget,
            ),
            child: Center(
              child: AnimatedContainer(
                duration: AppMotion.fast,
                curve: AppMotion.standard,
                width: tokens.switchTrackWidth,
                height: tokens.switchTrackHeight,
                padding: EdgeInsets.symmetric(
                  horizontal: trackHorizontalPadding,
                ),
                decoration: BoxDecoration(
                  color: trackColor,
                  borderRadius: pillBorderRadius,
                  border: Border.all(
                    color: borderColor,
                    width: tokens.borderWidth,
                  ),
                ),
                child: AnimatedAlign(
                  duration: AppMotion.fast,
                  curve: AppMotion.standard,
                  alignment: widget.value
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  child: AnimatedContainer(
                    duration: AppMotion.fast,
                    curve: AppMotion.standard,
                    width: thumbWidth,
                    height: thumbHeight,
                    decoration: BoxDecoration(
                      color: thumbColor,
                      borderRadius: pillBorderRadius,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    if (!enabled) {
      control = Opacity(opacity: 0.42, child: control);
    }
    return control;
  }
}

/// Style-aware checkbox: Material 3 [Checkbox] vs WinUI 3 CheckBox.
class ZakoCheckbox extends StatefulWidget {
  const ZakoCheckbox({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  State<ZakoCheckbox> createState() => _ZakoCheckboxState();
}

class _ZakoCheckboxState extends State<ZakoCheckbox> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    if (!tokens.isFluent) {
      return Checkbox(
        value: widget.value,
        onChanged: widget.onChanged == null
            ? null
            : (v) => widget.onChanged!(v ?? false),
      );
    }

    final icons = AppIcons.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final enabled = widget.onChanged != null;
    final hitSize = math.max(24.0, tokens.compactControlHeight);
    final boxBg = widget.value
        ? (_hovered && enabled
              ? Color.alphaBlend(tokens.hoverOverlayColor, colorScheme.primary)
              : colorScheme.primary)
        : (_hovered && enabled
              ? Color.alphaBlend(tokens.hoverOverlayColor, tokens.controlFillColor)
              : tokens.controlFillColor);

    Widget control = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: enabled ? (_) => setState(() => _hovered = true) : null,
      onExit: enabled ? (_) => setState(() => _hovered = false) : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? () => widget.onChanged!(!widget.value) : null,
        child: Semantics(
          checked: widget.value,
          enabled: enabled,
          child: SizedBox(
            width: hitSize,
            height: hitSize,
            child: Center(
              child: AnimatedContainer(
                duration: AppMotion.fast,
                curve: AppMotion.standard,
                width: tokens.checkboxSize,
                height: tokens.checkboxSize,
                decoration: BoxDecoration(
                  color: boxBg,
                  borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
                  border: Border.all(
                    color: widget.value
                        ? colorScheme.primary
                        : tokens.controlStrongBorderColor,
                    width: tokens.borderWidth,
                  ),
                ),
                alignment: Alignment.center,
                child: widget.value
                    ? Icon(
                        icons.check,
                        size: tokens.iconXs,
                        color: colorScheme.onPrimary,
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );

    if (!enabled) {
      control = Opacity(opacity: 0.42, child: control);
    }
    return control;
  }
}

/// Style-aware slider: Material 3 [Slider] vs WinUI 3 compound-thumb slider.
class ZakoSlider extends StatelessWidget {
  const ZakoSlider({
    super.key,
    required this.value,
    this.min = 0.0,
    this.max = 1.0,
    this.divisions,
    this.activeColor,
    required this.onChanged,
  });

  final double value;
  final double min;
  final double max;
  final int? divisions;
  final Color? activeColor;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    if (!tokens.isFluent) {
      return Slider(
        value: value,
        min: min,
        max: max,
        divisions: divisions,
        activeColor: activeColor,
        onChanged: onChanged,
      );
    }

    final colorScheme = Theme.of(context).colorScheme;
    final resolvedActive = activeColor ?? colorScheme.primary;
    return SliderTheme(
      data: SliderThemeData(
        trackHeight: 4.0,
        activeTrackColor: resolvedActive,
        inactiveTrackColor: tokens.borderColor,
        thumbColor: resolvedActive,
        overlayColor: tokens.hoverOverlayColor,
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12.0),
        thumbShape: _WinUiSliderThumbShape(
          outerColor: colorScheme.surface,
          innerColor: resolvedActive,
          borderColor: tokens.borderColor,
        ),
      ),
      child: Slider(
        value: value,
        min: min,
        max: max,
        divisions: divisions,
        onChanged: onChanged,
      ),
    );
  }
}

class _WinUiSliderThumbShape extends SliderComponentShape {
  const _WinUiSliderThumbShape({
    required this.outerColor,
    required this.innerColor,
    required this.borderColor,
  });

  final Color outerColor;
  final Color innerColor;
  final Color borderColor;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => const Size(18, 18);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final canvas = context.canvas;
    const outerRadius = 9.0;
    final innerRadius = 5.0 + activationAnimation.value * 1.5;

    canvas.drawCircle(
      center,
      outerRadius,
      Paint()..color = outerColor,
    );
    canvas.drawCircle(
      center,
      outerRadius,
      Paint()
        ..color = borderColor
        ..strokeWidth = 1.0
        ..style = PaintingStyle.stroke,
    );
    canvas.drawCircle(
      center,
      innerRadius,
      Paint()..color = innerColor,
    );
  }
}

/// Style-aware chip backed by [ZakoCard] (999dp pill in MD3 vs rounded control tag in Fluent).
class ZakoChip extends StatelessWidget {
  const ZakoChip({
    super.key,
    required this.label,
    this.avatarIcon,
    this.selected = false,
    this.onTap,
    this.onContextMenu,
    this.onDeleted,
    this.deleteTooltip,
  });

  final String label;
  final IconData? avatarIcon;
  final bool selected;
  final VoidCallback? onTap;

  /// Long-press (mobile) / secondary-click (desktop) action, e.g. copy.
  final ZakoContextMenuCallback? onContextMenu;
  final VoidCallback? onDeleted;
  final String? deleteTooltip;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isFluent = tokens.isFluent;
    final bgColor = isFluent
        ? (selected
              ? tokens.selectorSelectedFillColor
              : tokens.controlFillColor)
        : (selected ? colorScheme.primary : tokens.controlFillColor);
    final borderColor = isFluent
        ? (selected ? tokens.selectorSelectedBorderColor : tokens.borderColor)
        : (selected ? colorScheme.primary : tokens.borderColor);
    final fgColor = isFluent
        ? (selected ? tokens.selectorSelectedFgColor : colorScheme.onSurface)
        : (selected ? colorScheme.onPrimary : colorScheme.onSurface);
    final rowContent = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (avatarIcon != null) ...[
          Icon(
            avatarIcon,
            size: tokens.iconSm,
            color: (selected && !isFluent) ? fgColor : colorScheme.primary,
          ),
          SizedBox(width: tokens.xs),
        ],
        Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: fgColor,
            fontWeight: (isFluent && selected)
                ? tokens.headingWeight
                : tokens.emphasisWeight,
          ),
        ),
        if (onDeleted != null) ...[
          SizedBox(width: tokens.xs),
          ZakoIconButton(
            icon: icons.close,
            tooltip: deleteTooltip,
            iconColor: fgColor,
            iconSize: tokens.iconXs,
            buttonSize: tokens.iconMediumLarge,
            onPressed: onDeleted,
          ),
        ],
      ],
    );

    return ZakoCard(
      selected: selected,
      onTap: onTap,
      onContextMenu: onContextMenu,
      borderRadius: BorderRadius.circular(tokens.controlRadius),
      backgroundColor: bgColor,
      borderColor: borderColor,
      borderWidth: tokens.borderWidth,
      padding: isFluent
          ? EdgeInsets.zero
          : EdgeInsets.symmetric(
              horizontal: tokens.sm,
              vertical: tokens.xs,
            ),
      child: isFluent
          ? Stack(
              alignment: Alignment.center,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    tokens.sm,
                    tokens.xs,
                    tokens.sm,
                    tokens.compact,
                  ),
                  child: rowContent,
                ),
                Positioned(
                  bottom: 1.0,
                  child: AnimatedContainer(
                    duration: AppMotion.fast,
                    curve: AppMotion.standard,
                    width: selected ? tokens.pillIndicatorLength : 0.0,
                    height: tokens.pillIndicatorThickness,
                    decoration: BoxDecoration(
                      color: selected
                          ? colorScheme.primary
                          : tokens.transparent,
                      borderRadius: BorderRadius.circular(tokens.pillRadius),
                    ),
                  ),
                ),
              ],
            )
          : rowContent,
    );
  }
}

/// Style-aware progress bar (4dp rounded MD3 vs 3dp WinUI 3 rail).
class ZakoProgressBar extends StatelessWidget {
  const ZakoProgressBar({
    super.key,
    this.value,
  });

  final double? value;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final pillRadius = BorderRadius.circular(tokens.pillRadius);

    if (tokens.isFluent && value != null) {
      final clamped = value!.clamp(0.0, 1.0);
      return SizedBox(
        height: tokens.progressTrackHeight,
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            Container(
              height: tokens.borderWidth,
              decoration: BoxDecoration(
                color: tokens.controlStrongBorderColor,
                borderRadius: pillRadius,
              ),
            ),
            FractionallySizedBox(
              widthFactor: clamped,
              child: Container(
                height: tokens.progressTrackHeight,
                decoration: BoxDecoration(
                  color: colorScheme.primary,
                  borderRadius: pillRadius,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return ClipRRect(
      borderRadius: pillRadius,
      child: SizedBox(
        height: tokens.progressTrackHeight,
        child: LinearProgressIndicator(
          value: value,
          backgroundColor: tokens.isFluent
              ? tokens.borderColor
              : tokens.controlFillColor,
          color: colorScheme.primary,
        ),
      ),
    );
  }
}
