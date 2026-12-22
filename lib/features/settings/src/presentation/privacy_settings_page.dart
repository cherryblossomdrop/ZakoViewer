import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'settings_tile_widgets.dart';

/// Privacy, cover blur, incognito, and `.nomedia` settings subpage.
class PrivacySettingsPage extends ConsumerWidget {
  const PrivacySettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);

    return SettingsPageScaffold(
      title: '隐私设置',
      children: [
        SettingsGroupColumn(
          title: '隐私与脱敏',
          children: [
            SettingsSwitchTile(
              title: '仅显示 SFW 内容（安全模式）',
              subtitle: '开启后隐藏全部 NSFW 插件与视频记录，关闭后完整恢复，不删除任何数据',
              value: settings.sfwOnly,
              borderRadius: segmentedSettingsRadius(tokens, 0, 4),
              onChanged: (value) {
                final plan = resolveSfwOnlyTogglePlan(
                  ref.read(jsPluginManagerProvider).records,
                  settings.activeSourceId,
                );
                notifier.setSfwOnly(
                  value,
                  currentSourceIsNsfw: plan.currentSourceIsNsfw,
                  fallbackSfwSourceId: plan.fallbackSfwSourceId,
                );
              },
            ),
            SettingsSwitchTile(
              title: '封面高斯模糊',
              subtitle: '实时模糊全应用视频列表与详情封面，保护浏览隐私',
              value: settings.coverBlurEnabled,
              borderRadius: segmentedSettingsRadius(tokens, 1, 4),
              onChanged: notifier.setCoverBlurEnabled,
            ),
            SettingsSwitchTile(
              title: '无痕浏览模式',
              subtitle: '开启后不再写入本地阅读与观看历史记录',
              value: settings.incognitoMode,
              borderRadius: segmentedSettingsRadius(tokens, 2, 4),
              onChanged: notifier.setIncognitoMode,
            ),
            SettingsSwitchTile(
              title: '下载目录自动创建 .nomedia',
              subtitle: '开启后在当前及后续切换的下载目录自动生成 .nomedia，防止离线视频被系统相册扫描显示',
              value: settings.autoCreateNomedia,
              borderRadius: segmentedSettingsRadius(tokens, 3, 4),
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
      ],
    );
  }
}
