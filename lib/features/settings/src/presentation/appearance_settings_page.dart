import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_motion.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/theme/app_visual_style.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_style_selector_group.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'custom_color_dialog.dart';
import 'settings_tile_widgets.dart';

class _ThemeSwatchSpec {
  const _ThemeSwatchSpec({
    required this.name,
    required this.hue,
    required this.saturation,
    required this.value,
  });

  final String name;
  final double hue;
  final double saturation;
  final double value;

  Color toColor() => HSVColor.fromAHSV(1.0, hue, saturation, value).toColor();
}

const List<_ThemeSwatchSpec> _kPresetSwatches = [
  _ThemeSwatchSpec(name: '樱粉', hue: 340, saturation: 0.65, value: 0.90),
  _ThemeSwatchSpec(name: '海蓝', hue: 210, saturation: 0.72, value: 0.88),
  _ThemeSwatchSpec(name: '翠绿', hue: 152, saturation: 0.68, value: 0.78),
  _ThemeSwatchSpec(name: '琥珀', hue: 36, saturation: 0.80, value: 0.92),
  _ThemeSwatchSpec(name: '紫罗', hue: 268, saturation: 0.62, value: 0.86),
  _ThemeSwatchSpec(name: '绯红', hue: 4, saturation: 0.74, value: 0.86),
  _ThemeSwatchSpec(name: '青黛', hue: 186, saturation: 0.66, value: 0.80),
];

/// Appearance settings subpage hosting visual style, icon theme, and seed color picker.
class AppearanceSettingsPage extends ConsumerWidget {
  const AppearanceSettingsPage({super.key});

  String _formatHex(Color color) {
    final argb = color.toARGB32() & 0x00FFFFFF;
    return '#${argb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final settings = ref.watch(settingsProvider);
    final themeMode = ref.watch(themeModeProvider);
    final visualStyle = ref.watch(visualStyleProvider);
    final capabilities = ref.watch(platformCapabilitiesBridgeProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final bottomInset = ZakoShellInsets.bottomOf(context);
    final showThemeColorSection =
        capabilities.supportsThemeColorCustomization &&
        visualStyle == AppVisualStyle.material3;

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: const ZakoPageTopBar(
        title: '外观设置',
        actions: [ZakoThemeModeToggleButton()],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.lg,
          tokens.md,
          tokens.lg,
          bottomInset + tokens.xl,
        ),
        children: [
          const ZakoStyleSelectorGroup(),
          SizedBox(height: tokens.sectionGap),
          SettingsGroupColumn(
            title: '明暗模式',
            children: [
              SettingsOptionSelectorTile<ThemeMode>(
                title: '深浅外观',
                subtitle: '与界面风格正交联动，支持跟随系统、浅色或深色',
                options: const [
                  SettingsChoiceOption(value: ThemeMode.system, label: '跟随系统'),
                  SettingsChoiceOption(value: ThemeMode.light, label: '浅色模式'),
                  SettingsChoiceOption(value: ThemeMode.dark, label: '深色模式'),
                ],
                selectedValue: themeMode,
                borderRadius: segmentedSettingsRadius(tokens, 0, 1),
                onSelected: (mode) =>
                    ref.read(themeModeProvider.notifier).setThemeMode(mode),
              ),
            ],
          ),
          if (capabilities.supportsDynamicLauncherIcon) ...[
            SizedBox(height: tokens.sectionGap),
            SettingsGroupColumn(
              title: '应用图标',
              children: [
                SettingsOptionSelectorTile<String>(
                  title: '桌面图标样式',
                  subtitle: '切换原版彩色图标或莫奈线条图标，重启生效',
                  selectedValue: settings.appIconStyle,
                  options: const [
                    SettingsChoiceOption(value: 'color', label: '彩色图标'),
                    SettingsChoiceOption(value: 'monet_line', label: '莫奈线条'),
                  ],
                  borderRadius: segmentedSettingsRadius(
                    tokens,
                    0,
                    settings.appIconStyle == 'monet_line' ? 2 : 1,
                  ),
                  onSelected: (style) {
                    notifier.setAppIconStyle(style);
                    ZakoToast.show(context, '已保存，重启应用后生效');
                  },
                ),
                if (settings.appIconStyle == 'monet_line')
                  SettingsSwitchTile(
                    title: '图标颜色跟随应用主题色',
                    subtitle: '桌面图标跟随主题色变化，重启生效',
                    value: settings.appIconFollowTheme,
                    borderRadius: segmentedSettingsRadius(tokens, 1, 2),
                    onChanged: (value) {
                      notifier.setAppIconFollowTheme(value);
                      ZakoToast.show(context, '已保存，重启应用后生效');
                    },
                  ),
              ],
            ),
          ],
          if (showThemeColorSection) ...[
            SizedBox(height: tokens.sectionGap),
            const SettingsSectionHeader(title: '主题与配色'),
            SettingsSwitchTile(
              title: '莫奈动态取色',
              subtitle: '跟随系统壁纸动态取色（Android 12+）',
              value: settings.dynamicColor,
              borderRadius: segmentedSettingsRadius(
                tokens,
                0,
                settings.dynamicColor ? 1 : 2,
              ),
              onChanged: (value) {
                notifier.setDynamicColor(value);
                if (settings.appIconFollowTheme) {
                  ZakoToast.show(context, '已保存，重启应用后生效');
                }
              },
            ),
            AnimatedSize(
              duration: AppMotion.medium,
              curve: AppMotion.emphasized,
              child: settings.dynamicColor
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: EdgeInsets.only(top: tokens.groupItemGap),
                      child: SettingsSegmentedCard(
                        borderRadius: segmentedSettingsRadius(tokens, 1, 2),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '应用主题色',
                              style: theme.textTheme.bodyLarge?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            SizedBox(height: tokens.xxs),
                            Text(
                              '选择预置主题色或自定义调色，即时生效并保存：',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            SizedBox(height: tokens.md),
                            for (var i = 0; i < _kPresetSwatches.length; i++) ...[
                              if (i > 0) SizedBox(height: tokens.xs),
                              _PresetColorRow(
                                name: _kPresetSwatches[i].name,
                                color: _kPresetSwatches[i].toColor(),
                                hexLabel:
                                    '${_formatHex(_kPresetSwatches[i].toColor())} (内置预置)',
                                selected: settings.customSeedColor ==
                                    _kPresetSwatches[i].toColor().toARGB32(),
                                onTap: () {
                                  notifier.setCustomSeedColor(
                                    _kPresetSwatches[i].toColor().toARGB32(),
                                  );
                                },
                              ),
                            ],
                            SizedBox(height: tokens.sm),
                            SettingsSegmentedCard(
                              borderRadius: BorderRadius.circular(
                                tokens.cardInnerRadius,
                              ),
                              colorOverride: tokens.controlFillColor,
                              padding: EdgeInsets.symmetric(
                                horizontal: tokens.md,
                                vertical: tokens.sm,
                              ),
                              onTap: () async {
                                final picked = await showCustomColorDialog(
                                  context,
                                  initialColorArgb: settings.customSeedColor,
                                );
                                if (picked != null && context.mounted) {
                                  notifier.setCustomSeedColor(picked);
                                  ZakoToast.show(context, '已应用自定义主题色');
                                }
                              },
                              child: Row(
                                children: [
                                  Container(
                                    width: tokens.iconLg,
                                    height: tokens.iconLg,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: colorScheme.primaryContainer,
                                    ),
                                    alignment: Alignment.center,
                                    child: Icon(
                                      icons.add,
                                      size: tokens.iconSm,
                                      color: colorScheme.onPrimaryContainer,
                                    ),
                                  ),
                                  SizedBox(width: tokens.md),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          '自定义调色',
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        Text(
                                          '支持 HSV 调色盘与实时预览',
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Icon(
                                    icons.chevronRight,
                                    size: tokens.iconChevron,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PresetColorRow extends StatelessWidget {
  const _PresetColorRow({
    required this.name,
    required this.color,
    required this.hexLabel,
    required this.selected,
    required this.onTap,
  });

  final String name;
  final Color color;
  final String hexLabel;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return SettingsSegmentedCard(
      borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
      colorOverride: selected ? tokens.heroCardColor : tokens.controlFillColor,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.md,
        vertical: tokens.sm,
      ),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: tokens.iconLg,
            height: tokens.iconLg,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
              border: Border.all(
                color: tokens.specularHighlightColor,
                width: tokens.borderWidth,
              ),
            ),
          ),
          SizedBox(width: tokens.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: selected
                        ? tokens.headingWeight
                        : tokens.emphasisWeight,
                  ),
                ),
                Text(
                  hexLabel,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (selected)
            Icon(
              icons.check,
              size: tokens.iconMd,
              color: colorScheme.primary,
            ),
        ],
      ),
    );
  }
}
