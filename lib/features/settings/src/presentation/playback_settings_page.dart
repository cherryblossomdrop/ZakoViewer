import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/config/app_settings_state.dart';
import '../../../../core/platform/platform_capabilities_bridge.dart';
import '../../../../core/platform/platform_providers.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'settings_tile_widgets.dart';

/// Playback settings page porting Compose `PlaybackSettingsSection`.
class PlaybackSettingsPage extends ConsumerWidget {
  const PlaybackSettingsPage({super.key});

  Future<void> _showAppPickerDialog(
    BuildContext context,
    WidgetRef ref,
    String current,
  ) async {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final discovered =
        await ref.read(platformCapabilitiesBridgeProvider).queryExternalPlayers();
    final players = discovered.isNotEmpty
        ? discovered
        : const [ExternalPlayerApp(name: '系统默认', id: 'system_default')];
    if (!context.mounted) return;

    final chosen = await showDialog<String>(
      context: context,
      barrierColor: tokens.overlayScrimColor,
      builder: (dialogContext) => ZakoDialogShell(
        icon: icons.externalApp,
        title: '选择外部播放器',
        content: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: tokens.dialogMaxWidth * 0.9),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < players.length; i++) ...[
                  if (i > 0) SizedBox(height: tokens.xs),
                  SettingsSegmentedCard(
                    borderRadius: BorderRadius.circular(
                      tokens.cardInnerRadius,
                    ),
                    colorOverride: players[i].name == current
                        ? tokens.heroCardColor
                        : tokens.controlFillColor,
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.md,
                      vertical: tokens.sm,
                    ),
                    onTap: () => Navigator.of(dialogContext).pop(players[i].name),
                    child: Row(
                      children: [
                        Icon(
                          icons.playCircle,
                          size: tokens.iconMd,
                          color: players[i].name == current
                              ? colorScheme.primary
                              : colorScheme.onSurfaceVariant,
                        ),
                        SizedBox(width: tokens.md),
                        Expanded(
                          child: Text(
                            players[i].name,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: players[i].name == current
                                  ? tokens.headingWeight
                                  : tokens.emphasisWeight,
                            ),
                          ),
                        ),
                        if (players[i].name == current)
                          Icon(
                            icons.check,
                            size: tokens.iconSm,
                            color: colorScheme.primary,
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          ZakoButton(
            label: '取消操作',
            variant: ZakoButtonVariant.outlined,
            onPressed: () => Navigator.of(dialogContext).pop(),
          ),
        ],
      ),
    );

    if (chosen != null && context.mounted) {
      ref.read(settingsProvider.notifier).setExternalPlayerName(chosen);
      ZakoToast.show(context, '已设置默认外部播放器：$chosen');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final settings = ref.watch(settingsProvider);
    final hwDecModes = ref.watch(effectiveHwDecModesProvider);
    final usesWheel = ref.watch(
      platformCapabilitiesBridgeProvider.select(
        (c) => c.usesDesktopMouseWheelControls,
      ),
    );
    final notifier = ref.read(settingsProvider.notifier);
    final bottomInset = ZakoShellInsets.bottomOf(context);

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: const ZakoPageTopBar(title: '播放设置'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.lg,
          tokens.md,
          tokens.lg,
          bottomInset + tokens.xl,
        ),
        children: [
          SettingsGroupColumn(
            title: '手势与倍速',
            children: [
              SettingsOptionSelectorTile<double>(
                title: '长按倍速档位',
                subtitle: usesWheel
                    ? '长按右方向键或触屏画面时的快进倍率'
                    : '长按播放画面或外接键盘右方向键时的快进倍率',
                borderRadius: segmentedSettingsRadius(tokens, 0, 3),
                selectedValue: settings.longPressSpeed,
                options: const [
                  SettingsChoiceOption(value: 1.5, label: '1.5x'),
                  SettingsChoiceOption(value: 2.0, label: '2.0x'),
                  SettingsChoiceOption(value: 3.0, label: '3.0x'),
                ],
                onSelected: notifier.setLongPressSpeed,
              ),
              SettingsSwitchTile(
                title: '双击暂停或播放',
                subtitle: usesWheel
                    ? '按空格键或触屏双击画面中央切换播放状态'
                    : '双击画面中央切换状态（左右侧双击快退/快进 10 秒）',
                value: settings.doubleTapPause,
                borderRadius: segmentedSettingsRadius(tokens, 1, 3),
                onChanged: notifier.setDoubleTapPause,
              ),
              SettingsSwitchTile(
                title: usesWheel ? '滚轮调节亮度与音量' : '滑动调节亮度与音量',
                subtitle: usesWheel
                    ? '左侧滚轮调亮度，右侧滚轮调音量，上下方向键调音量'
                    : '左侧上下滑调亮度，右侧上下滑调音量（外接键盘上下键调音量）',
                value: settings.swipeBrightnessVolume,
                borderRadius: segmentedSettingsRadius(tokens, 2, 3),
                onChanged: notifier.setSwipeBrightnessVolume,
              ),
            ],
          ),
          SizedBox(height: tokens.sectionGap),
          SettingsGroupColumn(
            title: '内核与解码',
            children: [
              SettingsOptionSelectorTile<String>(
                title: '默认播放内核',
                subtitle: 'libmpv 支持跨平台硬解与 10-bit 色彩直通',
                borderRadius: segmentedSettingsRadius(tokens, 0, 2),
                selectedValue: kPlayerEngineOptions.contains(settings.defaultEngine)
                    ? settings.defaultEngine
                    : kPlayerEngineOptions.first,
                options: [
                  SettingsChoiceOption(
                    value: kPlayerEngineOptions[0],
                    label: kPlayerEngineOptions[0],
                    buttonLabel: 'libmpv',
                  ),
                  SettingsChoiceOption(
                    value: kPlayerEngineOptions[1],
                    label: kPlayerEngineOptions[1],
                    buttonLabel: '系统内核',
                  ),
                ],
                onSelected: notifier.setDefaultEngine,
              ),
              SettingsOptionSelectorTile<String>(
                title: '硬件解码模式',
                subtitle: '切换硬件加速或兼容软件解码回退策略',
                borderRadius: segmentedSettingsRadius(tokens, 1, 2),
                selectedValue: hwDecModes.contains(settings.hwDecMode)
                    ? settings.hwDecMode
                    : hwDecModes.first,
                options: [
                  for (final mode in hwDecModes)
                    SettingsChoiceOption(
                      value: mode,
                      label: mode,
                      buttonLabel: mode,
                    ),
                ],
                onSelected: notifier.setHwDecMode,
              ),
            ],
          ),
          SizedBox(height: tokens.sectionGap),
          SettingsGroupColumn(
            title: '外部播放器',
            children: [
              SettingsSegmentedCard(
                borderRadius: segmentedSettingsRadius(tokens, 0, 1),
                onTap: () => _showAppPickerDialog(
                  context,
                  ref,
                  settings.externalPlayerName,
                ),
                child: Row(
                  children: [
                    Icon(
                      icons.externalApp,
                      size: tokens.iconMediumLarge,
                      color: colorScheme.primary,
                    ),
                    SizedBox(width: tokens.lg),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '默认外部播放器',
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          SizedBox(height: tokens.xxs),
                          Text(
                            '唤起第三方播放器播放当前视频',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: tokens.sm),
                    Text(
                      settings.externalPlayerName,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    SizedBox(width: tokens.xs),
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
        ],
      ),
    );
  }
}
