import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_icons.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_card.dart';
import 'zako_glass_surface.dart';

/// Option descriptor for [ZakoDropdown].
@immutable
class ZakoDropdownOption<T> {
  const ZakoDropdownOption({
    required this.value,
    required this.label,
    this.buttonLabel,
    this.subtitle,
  });

  final T value;
  final String label;
  final String? buttonLabel;
  final String? subtitle;
}

/// Atomic Win11 ComboBox / MD3 compact dropdown control with right-aligned anchored flyout.
class ZakoDropdown<T> extends StatefulWidget {
  const ZakoDropdown({
    super.key,
    required this.options,
    required this.selectedValue,
    required this.onSelected,
    this.enabled = true,
    this.minMenuWidth,
    this.maxButtonWidth,
  });

  final List<ZakoDropdownOption<T>> options;
  final T selectedValue;
  final ValueChanged<T> onSelected;
  final bool enabled;
  final double? minMenuWidth;
  final double? maxButtonWidth;

  /// Opens a right-aligned anchored dropdown flyout relative to [anchorRect].
  static Future<void> showAnchoredMenu<T>({
    required BuildContext context,
    required Rect anchorRect,
    required List<ZakoDropdownOption<T>> options,
    required T selectedValue,
    required ValueChanged<T> onSelected,
    double? minMenuWidth,
  }) {
    if (options.isEmpty) return Future<void>.value();
    final tokens = AppTokens.of(context);
    final screenSize = MediaQuery.sizeOf(context);
    final maxAllowedWidth = math.max(
      140.0,
      math.min(tokens.sheetMaxWidth, screenSize.width - tokens.sm * 2),
    );
    final desiredMin = math.max(anchorRect.width, minMenuWidth ?? tokens.compactRailWidth * 2.2);
    final menuWidth = desiredMin.clamp(140.0, maxAllowedWidth);
    final maxMenuHeight = math.max(120.0, screenSize.height * 0.55);

    final estimatedItemHeight = tokens.compactControlHeight + tokens.sm;
    final estimatedHeight = math.min(
      maxMenuHeight,
      options.length * estimatedItemHeight + tokens.xs * 2,
    );

    final rawLeft = anchorRect.right - menuWidth;
    final left = math.min(
      math.max(tokens.sm, rawLeft),
      math.max(tokens.sm, screenSize.width - menuWidth - tokens.sm),
    );
    final fitsBelow =
        anchorRect.bottom + tokens.xs + estimatedHeight <= screenSize.height - tokens.sm;
    final rawTop = fitsBelow
        ? anchorRect.bottom + tokens.xs
        : anchorRect.top - tokens.xs - estimatedHeight;
    final top = math.min(
      math.max(tokens.sm, rawTop),
      math.max(tokens.sm, screenSize.height - estimatedHeight - tokens.sm),
    );

    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭菜单',
      barrierColor: tokens.transparent,
      transitionDuration: AppMotion.fast,
      pageBuilder: (dialogContext, _, _) => CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.of(dialogContext).pop(),
        },
        child: Focus(
          autofocus: true,
          child: Stack(
            children: [
              Positioned(
                left: left,
                top: top,
                width: menuWidth,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxMenuHeight),
                  child: Material(
                    color: tokens.transparent,
                    child: _DropdownFlyoutContainer(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.symmetric(vertical: tokens.xs),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final option in options)
                              _DropdownMenuItemRow<T>(
                                option: option,
                                selected: option.value == selectedValue,
                                onTap: () {
                                  Navigator.of(dialogContext).pop();
                                  onSelected(option.value);
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  State<ZakoDropdown<T>> createState() => ZakoDropdownState<T>();
}

class ZakoDropdownState<T> extends State<ZakoDropdown<T>> {
  /// Opens the anchored dropdown flyout below/near this button.
  Future<void> openMenu() {
    if (!widget.enabled || widget.options.isEmpty) return Future<void>.value();
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      return Future<void>.value();
    }
    final topLeft = renderObject.localToGlobal(Offset.zero);
    final anchorRect = topLeft & renderObject.size;
    return ZakoDropdown.showAnchoredMenu<T>(
      context: context,
      anchorRect: anchorRect,
      options: widget.options,
      selectedValue: widget.selectedValue,
      onSelected: widget.onSelected,
      minMenuWidth: widget.minMenuWidth,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final selectedOption = widget.options
            .where((o) => o.value == widget.selectedValue)
            .firstOrNull ??
        (widget.options.isNotEmpty ? widget.options.first : null);
    final displayText =
        selectedOption?.buttonLabel ?? selectedOption?.label ?? '';
    final fgColor = widget.enabled
        ? colorScheme.onSurface
        : colorScheme.onSurfaceVariant.withValues(alpha: 0.5);

    final button = ZakoCard(
      backgroundColor: tokens.controlFillColor,
      borderColor:
          tokens.isFluent ? tokens.borderColor : colorScheme.outlineVariant,
      borderWidth: tokens.borderWidth,
      borderRadius: BorderRadius.circular(tokens.controlRadius),
      shadows: const [],
      padding: EdgeInsets.zero,
      onTap: widget.enabled ? openMenu : null,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: tokens.compactControlHeight),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.md,
            vertical: tokens.xxs,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  displayText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: fgColor,
                    fontWeight: tokens.emphasisWeight,
                  ),
                ),
              ),
              SizedBox(width: tokens.sm),
              Icon(
                icons.chevronDown,
                size: tokens.iconSm,
                color: widget.enabled ? colorScheme.onSurfaceVariant : fgColor,
              ),
            ],
          ),
        ),
      ),
    );

    if (widget.maxButtonWidth != null) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxButtonWidth!),
        child: button,
      );
    }
    return button;
  }
}

class _DropdownFlyoutContainer extends StatelessWidget {
  const _DropdownFlyoutContainer({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final radius = BorderRadius.circular(tokens.menuRadius);
    final borderColor = tokens.chromeBorderWidth > 0
        ? tokens.flyoutBorderColor
        : Theme.of(context).colorScheme.outlineVariant;
    final surface = DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.menuSurfaceColor,
        borderRadius: radius,
        border: Border.all(color: borderColor, width: tokens.borderWidth),
      ),
      child: child,
    );

    final clipped = ClipRRect(
      borderRadius: radius,
      child: tokens.blurSigma > 0.15
          ? Stack(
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
                surface,
              ],
            )
          : surface,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: tokens.floatingShadows,
      ),
      child: clipped,
    );
  }
}

class _DropdownMenuItemRow<T> extends StatefulWidget {
  const _DropdownMenuItemRow({
    required this.option,
    required this.selected,
    required this.onTap,
  });

  final ZakoDropdownOption<T> option;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_DropdownMenuItemRow<T>> createState() =>
      _DropdownMenuItemRowState<T>();
}

class _DropdownMenuItemRowState<T> extends State<_DropdownMenuItemRow<T>> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final baseBg = widget.selected
        ? tokens.navItemSelectedFillColor
        : tokens.transparent;
    final resolvedBg = _hovered
        ? Color.alphaBlend(tokens.hoverOverlayColor, baseBg)
        : baseBg;

    final itemRadius = BorderRadius.circular(tokens.cardInnerRadius);

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.xs,
        vertical: tokens.xxs,
      ),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: AppMotion.fast,
          curve: AppMotion.standard,
          decoration: BoxDecoration(
            color: resolvedBg,
            borderRadius: itemRadius,
          ),
          child: ClipRRect(
            borderRadius: itemRadius,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: widget.onTap,
                borderRadius: itemRadius,
                hoverColor: tokens.transparent,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.sm,
                vertical: tokens.sm,
              ),
              child: Row(
                children: [
                  if (tokens.isFluent) ...[
                    AnimatedContainer(
                      duration: AppMotion.fast,
                      width: tokens.navAccentThickness,
                      height: widget.selected ? tokens.navAccentLength : 0.0,
                      decoration: BoxDecoration(
                        color: widget.selected
                            ? colorScheme.primary
                            : tokens.transparent,
                        borderRadius: BorderRadius.circular(tokens.pillRadius),
                      ),
                    ),
                    SizedBox(width: tokens.sm),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.option.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: widget.selected
                                ? tokens.headingWeight
                                : tokens.emphasisWeight,
                            color: colorScheme.onSurface,
                          ),
                        ),
                        if (widget.option.subtitle != null &&
                            widget.option.subtitle!.isNotEmpty) ...[
                          SizedBox(height: tokens.xxs),
                          Text(
                            widget.option.subtitle!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (!tokens.isFluent && widget.selected) ...[
                    SizedBox(width: tokens.sm),
                    Icon(
                      icons.check,
                      size: tokens.iconSm,
                      color: colorScheme.primary,
                    ),
                  ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
