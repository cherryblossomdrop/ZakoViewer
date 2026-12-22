import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_dropdown.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/app_cache_size_notifier.dart';

/// Standard scrollable subpage scaffold for settings screens.
class SettingsPageScaffold extends StatelessWidget {
  const SettingsPageScaffold({
    super.key,
    required this.title,
    this.actions = const [],
    this.sectionSpacing,
    required this.children,
  });

  final String title;
  final List<Widget> actions;
  final double? sectionSpacing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final bottomInset = ZakoShellInsets.bottomOf(context);
    return ZakoAmbientHaloBackdrop(
      child: Scaffold(
        backgroundColor:
            tokens.isFluent ? tokens.surfaceColor : tokens.transparent,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              ZakoPageTopBar(title: title, actions: actions),
              Expanded(
                child: ListView(
                  scrollCacheExtent: ScrollCacheExtent.pixels(
                    tokens.scrollCacheExtent,
                  ),
                  padding: EdgeInsets.fromLTRB(
                    tokens.lg,
                    tokens.md,
                    tokens.lg,
                    bottomInset + tokens.xl,
                  ),
                  children: [
                    for (var i = 0; i < children.length; i++) ...[
                      if (i > 0)
                        SizedBox(height: sectionSpacing ?? tokens.sectionGap),
                      children[i],
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Prompts for confirmation and clears cached images, stream temp files, and network cache.
Future<bool> confirmClearAppCache(
  BuildContext context,
  WidgetRef ref,
  String cacheSizeLabel,
) async {
  final sizeLine = (cacheSizeLabel.isNotEmpty && cacheSizeLabel != '0 B')
      ? '\n\n当前缓存大小：$cacheSizeLabel'
      : '';
  final confirmed = await showZakoConfirmDialog(
    context: context,
    title: '清理应用缓存',
    message:
        '确定要清理图片缓存、临时流媒体缓存及网络缓存吗？$sizeLine\n\n（个人设置、收藏夹与已下载的本地文件不会被删除）',
    cancelLabel: '取消操作',
    confirmLabel: '确认清理',
  );
  if (!confirmed || !context.mounted) return false;
  unawaited(ref.read(appCacheSizeProvider.notifier).clearCache());
  ZakoToast.show(context, '已清理应用缓存');
  return true;
}

/// Formats [color] as `#RRGGBB` uppercase hex string.
String formatHexColor(Color color) {
  final argb = color.toARGB32() & 0x00FFFFFF;
  return '#${argb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

/// Computes MD3E segmented or WinUI uniform border radius using design tokens.
BorderRadius segmentedSettingsRadius(AppTokens tokens, int index, int count) {
  if (count <= 1 || tokens.groupOuterRadius == tokens.groupInnerRadius) {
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

/// Section title header using `AppTokens.sectionTitleColor`.
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);

    return Padding(
      padding: EdgeInsets.only(left: tokens.xs, bottom: tokens.sm),
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.bold,
          color: tokens.sectionTitleColor,
        ),
      ),
    );
  }
}

/// Segmented settings surface container backed by [ZakoCard].
class SettingsSegmentedCard extends StatelessWidget {
  const SettingsSegmentedCard({
    super.key,
    required this.child,
    this.borderRadius,
    this.onTap,
    this.colorOverride,
    this.padding,
  });

  final Widget child;
  final BorderRadius? borderRadius;
  final VoidCallback? onTap;
  final Color? colorOverride;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final card = ZakoCard(
      borderRadius: borderRadius ?? BorderRadius.circular(tokens.groupOuterRadius),
      backgroundColor: colorOverride ?? tokens.glassCardColor,
      borderColor: tokens.glassCardBorderColor,
      borderWidth: tokens.borderWidth,
      shadows:
          colorOverride != null ? const <BoxShadow>[] : tokens.glassCardShadows,
      padding: padding ??
          EdgeInsets.symmetric(horizontal: tokens.lg, vertical: tokens.md),
      onTap: onTap,
      child: child,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.hasBoundedWidth) {
          return SizedBox(width: double.infinity, child: card);
        }
        return card;
      },
    );
  }
}

/// Reusable toggle row inside a segmented settings block.
class SettingsSwitchTile extends StatelessWidget {
  const SettingsSwitchTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.leadingIcon,
    this.borderRadius,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final IconData? leadingIcon;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return SettingsSegmentedCard(
      borderRadius: borderRadius,
      onTap: () => onChanged(!value),
      child: Row(
        children: [
          if (leadingIcon != null) ...[
            Icon(
              leadingIcon,
              size: tokens.iconMediumLarge,
              color: tokens.settingsIconColor,
            ),
            SizedBox(width: tokens.lg),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: tokens.emphasisWeight,
                  ),
                ),
                SizedBox(height: tokens.xxs),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: tokens.md),
          ZakoSwitch(
            value: value,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

/// Option descriptor for [SettingsOptionSelectorTile].
@immutable
class SettingsChoiceOption<T> {
  const SettingsChoiceOption({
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

/// Reusable Win11 single-row selector tile with a right-side [ZakoDropdown].
class SettingsOptionSelectorTile<T> extends StatefulWidget {
  const SettingsOptionSelectorTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.options,
    required this.selectedValue,
    required this.onSelected,
    this.borderRadius,
  });

  final String title;
  final String subtitle;
  final List<SettingsChoiceOption<T>> options;
  final T selectedValue;
  final ValueChanged<T> onSelected;
  final BorderRadius? borderRadius;

  @override
  State<SettingsOptionSelectorTile<T>> createState() =>
      _SettingsOptionSelectorTileState<T>();
}

class _SettingsOptionSelectorTileState<T>
    extends State<SettingsOptionSelectorTile<T>> {
  final GlobalKey<ZakoDropdownState<T>> _dropdownKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dropdownOptions = [
      for (final option in widget.options)
        ZakoDropdownOption<T>(
          value: option.value,
          label: option.label,
          buttonLabel: option.buttonLabel,
          subtitle: option.subtitle,
        ),
    ];

    return SettingsSegmentedCard(
      borderRadius: widget.borderRadius,
      onTap: () => _dropdownKey.currentState?.openMenu(),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxDropdownWidth = constraints.hasBoundedWidth
              ? (constraints.maxWidth * 0.45).clamp(112.0, 240.0)
              : 200.0;
          return Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.title,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: tokens.emphasisWeight,
                      ),
                    ),
                    SizedBox(height: tokens.xxs),
                    Text(
                      widget.subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: tokens.md),
              ZakoDropdown<T>(
                key: _dropdownKey,
                options: dropdownOptions,
                selectedValue: widget.selectedValue,
                onSelected: widget.onSelected,
                maxButtonWidth: maxDropdownWidth,
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Reusable segmented column group spacing items with [AppTokens.groupItemGap].
class SettingsGroupColumn extends StatelessWidget {
  const SettingsGroupColumn({
    super.key,
    required this.title,
    required this.children,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionHeader(title: title),
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) SizedBox(height: tokens.groupItemGap),
          children[i],
        ],
      ],
    );
  }
}
