import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import '../../../../shared/widgets/zako_profile_widgets.dart';
import 'settings_tile_widgets.dart';

/// All-settings hub porting Compose `SettingsScreen`.
class SettingsHubPage extends ConsumerWidget {
  const SettingsHubPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final isUnlocked = ref.watch(isAppUnlockedProvider);
    final settings = ref.watch(settingsProvider);

    return SettingsPageScaffold(
      title: '设置',
      children: [
        ZakoSettingsGroup(
          title: '个性化与隐私',
          items: [
            ZakoSettingsItem(
              icon: icons.palette,
              title: '外观设置',
              trailingText: tokens.visualStyle.displayName,
              onTap: () => context.push('/settings/appearance'),
            ),
            ZakoSettingsItem(
              icon: icons.security,
              title: '隐私设置',
              onTap: () => context.push('/settings/privacy'),
            ),
            if (isUnlocked && settings.longPressShareUnlocked)
              ZakoSettingsItem(
                icon: icons.share,
                title: '分享设置',
                onTap: () => context.push('/settings/share'),
              ),
          ],
        ),
        if (isUnlocked)
          ZakoSettingsGroup(
            title: '播放与下载',
            items: [
              ZakoSettingsItem(
                icon: icons.playCircle,
                title: '播放设置',
                subtitle: '${settings.defaultEngine} · ${settings.hwDecMode}',
                onTap: () => context.push('/settings/player'),
              ),
              ZakoSettingsItem(
                icon: icons.download,
                title: '下载设置',
                subtitle: '并发 ${settings.downloadThreads} 线程 · 目录与权限',
                onTap: () => context.push('/settings/download'),
              ),
              ZakoSettingsItem(
                icon: icons.dataSource,
                title: '源站设置',
                subtitle: '数据源与在线线路选优',
                onTap: () => context.push('/settings/datasource'),
              ),
            ],
          ),
        ZakoSettingsGroup(
          title: '存储与日志',
          items: [
            ZakoSettingsItem(
              icon: icons.clearCache,
              title: '清理缓存',
              subtitle: '图片与网络临时缓存',
              onTap: () => confirmClearAppCache(
                context,
                ref,
                settings.cacheSizeLabel,
                isUnlocked: isUnlocked,
              ),
            ),
            if (isUnlocked)
              ZakoSettingsItem(
                icon: icons.backup,
                title: '备份还原',
                subtitle: '导入或导出 ZIP 数据备份',
                onTap: () => context.push('/backup-restore'),
              ),
            ZakoSettingsItem(
              icon: icons.log,
              title: '导出日志',
              subtitle: '查看或导出应用诊断日志',
              onTap: () => context.push('/logs'),
            ),
          ],
        ),
      ],
    );
  }
}
