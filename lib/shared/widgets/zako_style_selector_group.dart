import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_button.dart';
import 'zako_card.dart';

class _StyleOptionSpec {
  const _StyleOptionSpec({
    required this.style,
    required this.subtitle,
  });

  final AppVisualStyle style;
  final String subtitle;
}

const List<_StyleOptionSpec> _kStyleOptions = [
  _StyleOptionSpec(
    style: AppVisualStyle.material3,
    subtitle: '遵循 Android 原生动态取色与圆润质感',
  ),
  _StyleOptionSpec(
    style: AppVisualStyle.fluentMica,
    subtitle: '遵循 WinUI 3 云母分层与微描边质感',
  ),
  _StyleOptionSpec(
    style: AppVisualStyle.fluentAcrylic,
    subtitle: '启用导航栏与浮层实时亚克力毛玻璃',
  ),
];

/// Reusable three-state style selector group with style-invariant option icons.
class ZakoStyleSelectorGroup extends ConsumerWidget {
  const ZakoStyleSelectorGroup({super.key});

  void _selectStyle(WidgetRef ref, AppVisualStyle next) {
    ref.read(visualStyleProvider.notifier).setStyle(next);
  }

  BorderRadius _radiusFor(AppTokens tokens, int index, int count) {
    if (tokens.groupOuterRadius == tokens.groupInnerRadius || count == 1) {
      return BorderRadius.circular(tokens.groupOuterRadius);
    }
    final outer = Radius.circular(tokens.groupOuterRadius);
    final inner = Radius.circular(tokens.groupInnerRadius);
    if (index == 0) {
      return BorderRadius.only(
        topLeft: outer,
        topRight: outer,
        bottomLeft: inner,
        bottomRight: inner,
      );
    }
    if (index == count - 1) {
      return BorderRadius.only(
        topLeft: inner,
        topRight: inner,
        bottomLeft: outer,
        bottomRight: outer,
      );
    }
    return BorderRadius.all(inner);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final current = ref.watch(visualStyleProvider);
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(
            left: tokens.xs,
            bottom: tokens.sm,
          ),
          child: Text(
            '界面风格',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
              color: tokens.sectionTitleColor,
            ),
          ),
        ),
        for (var i = 0; i < _kStyleOptions.length; i++) ...[
          if (i > 0) SizedBox(height: tokens.groupItemGap),
          _StyleOptionRow(
            spec: _kStyleOptions[i],
            selected: _kStyleOptions[i].style == current,
            borderRadius: _radiusFor(tokens, i, _kStyleOptions.length),
            onTap: () => _selectStyle(ref, _kStyleOptions[i].style),
          ),
        ],
      ],
    );
  }
}

class _StyleOptionRow extends StatelessWidget {
  const _StyleOptionRow({
    required this.spec,
    required this.selected,
    required this.borderRadius,
    required this.onTap,
  });

  final _StyleOptionSpec spec;
  final bool selected;
  final BorderRadius borderRadius;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      selected: selected,
      borderRadius: borderRadius,
      backgroundColor: selected
          ? (tokens.isFluent ? tokens.selectedCardFillColor : tokens.heroCardColor)
          : tokens.cardColor,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.lg,
        vertical: tokens.md,
      ),
      onTap: onTap,
      child: Row(
        children: [
          Icon(
            AppIcons.stylePreviewIcon(spec.style),
            size: tokens.iconMediumLarge,
            color: selected
                ? colorScheme.primary
                : colorScheme.onSurfaceVariant,
          ),
          SizedBox(width: tokens.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  spec.style.displayName,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: selected
                        ? tokens.headingWeight
                        : tokens.emphasisWeight,
                  ),
                ),
                SizedBox(height: tokens.xxs),
                Text(
                  spec.subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: tokens.sm),
          _SelectionRadioIndicator(selected: selected),
        ],
      ),
    );
  }
}

class _SelectionRadioIndicator extends StatelessWidget {
  const _SelectionRadioIndicator({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    if (tokens.isFluent) {
      return AnimatedContainer(
        duration: AppMotion.fast,
        curve: AppMotion.standard,
        width: tokens.checkboxSize,
        height: tokens.checkboxSize,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected ? colorScheme.primary : tokens.controlFillColor,
          border: Border.all(
            color: selected
                ? colorScheme.primary
                : tokens.controlStrongBorderColor,
            width: tokens.borderWidth,
          ),
        ),
        alignment: Alignment.center,
        child: AnimatedScale(
          duration: AppMotion.fast,
          scale: selected ? 1.0 : 0.0,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: colorScheme.onPrimary,
            ),
            child: SizedBox(
              width: tokens.intermediate,
              height: tokens.intermediate,
            ),
          ),
        ),
      );
    }

    return AnimatedContainer(
      duration: AppMotion.fast,
      curve: AppMotion.standard,
      width: tokens.iconMd,
      height: tokens.iconMd,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? colorScheme.primary : colorScheme.outline,
          width: selected ? tokens.focusUnderlineWidth : tokens.borderWidth,
        ),
      ),
      alignment: Alignment.center,
      child: AnimatedScale(
        duration: AppMotion.fast,
        scale: selected ? 1.0 : 0.0,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: colorScheme.primary,
          ),
          child: SizedBox(
            width: tokens.intermediate,
            height: tokens.intermediate,
          ),
        ),
      ),
    );
  }
}

/// Quick toggle button switching between light and dark theme modes.
class ZakoThemeModeToggleButton extends ConsumerWidget {
  const ZakoThemeModeToggleButton({
    super.key,
    this.buttonSize,
    this.tonal = false,
    this.asTitleBarSlot = false,
  });

  final double? buttonSize;
  final bool tonal;
  final bool asTitleBarSlot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final themeMode = ref.watch(themeModeProvider);
    final effectiveBrightness = Theme.of(context).brightness;
    final icon = switch (themeMode) {
      ThemeMode.system => icons.themeSystem,
      ThemeMode.light => icons.themeLight,
      ThemeMode.dark => icons.themeDark,
    };
    void toggle() =>
        ref.read(themeModeProvider.notifier).toggleLightDark(effectiveBrightness);

    if (asTitleBarSlot) {
      return _TitleBarThemeSlot(
        tooltip: '切换明暗模式',
        icon: icon,
        onPressed: toggle,
      );
    }

    return ZakoIconButton(
      tooltip: '切换明暗模式',
      icon: icon,
      tonal: tonal,
      buttonSize: buttonSize,
      iconSize: buttonSize != null ? tokens.iconSm : tokens.iconMd,
      onPressed: toggle,
    );
  }
}

class _TitleBarThemeSlot extends StatefulWidget {
  const _TitleBarThemeSlot({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  State<_TitleBarThemeSlot> createState() => _TitleBarThemeSlotState();
}

class _TitleBarThemeSlotState extends State<_TitleBarThemeSlot> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    final slot = MouseRegion(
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
          color: _hovered ? tokens.hoverOverlayColor : tokens.transparent,
          alignment: Alignment.center,
          child: Icon(
            widget.icon,
            size: tokens.titleBarIconSize,
            color: colorScheme.onSurface,
          ),
        ),
      ),
    );

    if (Overlay.maybeOf(context) != null) {
      return Tooltip(message: widget.tooltip, child: slot);
    }
    return Semantics(label: widget.tooltip, button: true, child: slot);
  }
}
