import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'settings_tile_widgets.dart';

/// Privacy, cover desensitization, and manual MSN mode switch settings subpage.
class PrivacySettingsPage extends ConsumerWidget {
  const PrivacySettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final isUnlocked = ref.watch(isAppUnlockedProvider);
    final hasEverUnlocked = ref.watch(hasEverUnlockedProvider);
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final bottomInset = ZakoShellInsets.bottomOf(context);

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: const ZakoPageTopBar(title: '隐私设置'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.lg,
          tokens.md,
          tokens.lg,
          bottomInset + tokens.xl,
        ),
        children: [
          if (!hasEverUnlocked)
            SettingsGroupColumn(
              title: '阅读隐私',
              children: [
                SettingsSwitchTile(
                  title: '无痕阅读模式',
                  subtitle: '开启后不记录阅读足迹与搜索关键词',
                  value: settings.incognitoMode,
                  borderRadius: segmentedSettingsRadius(tokens, 0, 1),
                  onChanged: notifier.setIncognitoMode,
                ),
              ],
            )
          else if (!isUnlocked)
            SettingsGroupColumn(
              title: '阅读隐私',
              children: [
                SettingsSwitchTile(
                  title: '无痕阅读模式',
                  subtitle: '开启后不记录阅读足迹与搜索关键词',
                  value: settings.incognitoMode,
                  borderRadius: segmentedSettingsRadius(tokens, 0, 2),
                  onChanged: notifier.setIncognitoMode,
                ),
                SettingsSwitchTile(
                  title: 'MSN 资讯流',
                  subtitle: '聚合实时资讯频道与正文阅读',
                  value: settings.msnModeEnabled,
                  borderRadius: segmentedSettingsRadius(tokens, 1, 2),
                  onChanged: notifier.setMsnModeEnabled,
                ),
              ],
            )
          else ...[
            SettingsGroupColumn(
              title: '隐私与脱敏',
              children: [
                SettingsSwitchTile(
                  title: '封面高斯模糊',
                  subtitle: '实时模糊全应用视频列表与详情封面，保护浏览隐私',
                  value: settings.coverBlurEnabled,
                  borderRadius: segmentedSettingsRadius(tokens, 0, 3),
                  onChanged: notifier.setCoverBlurEnabled,
                ),
                SettingsSwitchTile(
                  title: '无痕浏览模式',
                  subtitle: '开启后播放视频不再写入本地观看历史记录',
                  value: settings.incognitoMode,
                  borderRadius: segmentedSettingsRadius(tokens, 1, 3),
                  onChanged: notifier.setIncognitoMode,
                ),
                SettingsSwitchTile(
                  title: '下载目录自动创建 .nomedia',
                  subtitle: '开启后在当前及后续切换的下载目录自动生成 .nomedia，防止离线视频被系统相册扫描显示',
                  value: settings.autoCreateNomedia,
                  borderRadius: segmentedSettingsRadius(tokens, 2, 3),
                  onChanged: (value) {
                    unawaited(() async {
                      final ok = await notifier.setAutoCreateNomedia(value);
                      if (!value || !context.mounted) return;
                      ZakoToast.show(
                        context,
                        ok ? '已在下载目录创建 .nomedia' : '创建 .nomedia 失败，请检查存储权限',
                      );
                    }());
                  },
                ),
              ],
            ),
            SizedBox(height: tokens.sectionGap),
            SettingsGroupColumn(
              title: '资讯模式',
              children: [
                SettingsSwitchTile(
                  title: 'MSN 资讯模式',
                  subtitle: '默认关闭以节省资源；开启后切换为纯资讯客户端，关闭即可恢复',
                  value: settings.msnModeEnabled,
                  borderRadius: segmentedSettingsRadius(tokens, 0, 1),
                  onChanged: notifier.setMsnModeEnabled,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
