import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/config/app_settings_state.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_profile_widgets.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';

/// All-settings hub porting Compose `SettingsScreen`.
class SettingsHubPage extends ConsumerWidget {
  const SettingsHubPage({super.key});

  Future<void> _confirmClearCache(
    BuildContext context,
    WidgetRef ref,
    String cacheSizeLabel, {
    required bool isUnlocked,
  }) async {
    final sizeLine = (cacheSizeLabel.isNotEmpty && cacheSizeLabel != '0 B')
        ? '\n\n当前缓存大小：$cacheSizeLabel'
        : '';
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '清理应用缓存',
      message: isUnlocked
          ? '确定要清理图片缓存、临时流媒体缓存及网络缓存吗？$sizeLine\n\n（个人设置、收藏夹与已下载的本地视频不会被删除）'
          : '确定要清理资讯图片缓存及网络临时缓存吗？$sizeLine\n\n（个人设置与已收藏资讯不会被删除）',
      cancelLabel: '取消操作',
      confirmLabel: '确认清理',
    );
    if (!confirmed || !context.mounted) return;
    ref.read(settingsProvider.notifier).clearCache();
    ZakoToast.show(context, '已清理应用缓存');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final isUnlocked = ref.watch(isAppUnlockedProvider);
    final settings = ref.watch(settingsProvider);
    final bottomInset = ZakoShellInsets.bottomOf(context);

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: const ZakoPageTopBar(title: '设置'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.lg,
          tokens.md,
          tokens.lg,
          bottomInset + tokens.xl,
        ),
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
          if (isUnlocked) ...[
            SizedBox(height: tokens.sectionGap),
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
          ],
          SizedBox(height: tokens.sectionGap),
          ZakoSettingsGroup(
            title: '存储与日志',
            items: [
              ZakoSettingsItem(
                icon: icons.clearCache,
                title: '清理缓存',
                subtitle: '图片与网络临时缓存',
                onTap: () => _confirmClearCache(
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
      ),
    );
  }
}
