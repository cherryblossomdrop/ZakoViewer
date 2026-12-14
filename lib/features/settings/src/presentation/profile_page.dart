import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_profile_widgets.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import 'settings_tile_widgets.dart';

/// Full Profile tab screen porting Compose `ProfileScreen` & WinUI `SettingsCard`.
class ProfilePage extends ConsumerWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final isUnlocked = ref.watch(isAppUnlockedProvider);
    final (
      longPressShareUnlocked,
      cosAvUnlocked,
      cacheSizeLabel,
      sfwBookmarksCount,
      sfwHistoryCount,
    ) = ref.watch(
      settingsProvider.select(
        (s) => (
          s.longPressShareUnlocked,
          s.cosAvUnlocked,
          s.cacheSizeLabel,
          s.sfwBookmarkedArticleIds.length,
          s.sfwReadHistoryIds.length,
        ),
      ),
    );
    final historyCount =
        ref.watch(watchHistoryStoreProvider.select((l) => l.length));
    final downloadCount =
        ref.watch(downloadsStoreProvider.select((s) => s.tasks.length));
    final watchLaterCount =
        ref.watch(watchLaterStoreProvider.select((l) => l.length));
    final bottomInset = ZakoShellInsets.bottomOf(context);

    return Scaffold(
      backgroundColor: tokens.transparent,
      appBar: const ZakoPageTopBar(
        title: '我的',
        showBackButton: false,
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.lg,
          tokens.md,
          tokens.lg,
          bottomInset + tokens.xl,
        ),
        children: [
          ZakoProfileHeroRow(
            actions: isUnlocked
                ? [
                    ZakoProfileHeroAction(
                      icon: icons.history,
                      title: '历史记录',
                      subtitle: '$historyCount 条足迹',
                      onTap: () => context.push('/watch-history'),
                    ),
                    ZakoProfileHeroAction(
                      icon: icons.download,
                      title: '离线下载',
                      subtitle: '$downloadCount 项内容',
                      onTap: () => context.push('/downloads'),
                    ),
                  ]
                : [
                    ZakoProfileHeroAction(
                      icon: icons.history,
                      title: '阅读历史',
                      subtitle: '$sfwHistoryCount 篇足迹',
                      onTap: () => context.push('/watch-history'),
                    ),
                    ZakoProfileHeroAction(
                      icon: icons.favorites,
                      title: '资讯收藏',
                      subtitle: '$sfwBookmarksCount 篇收藏',
                      onTap: () {
                        final shell = StatefulNavigationShell.maybeOf(context);
                        if (shell != null) {
                          shell.goBranch(1);
                        } else {
                          context.go('/favorites');
                        }
                      },
                    ),
                  ],
          ),
          SizedBox(height: tokens.sectionGap),
          ZakoSettingsGroup(
            title: '内容与偏好',
            items: [
              if (isUnlocked)
                ZakoSettingsItem(
                  icon: icons.watchLater,
                  title: '稍后再看',
                  trailingText:
                      watchLaterCount > 0 ? '$watchLaterCount' : null,
                  onTap: () => context.push('/watch-later'),
                ),
              ZakoSettingsItem(
                icon: icons.palette,
                title: '外观设置',
                trailingText: tokens.visualStyle.displayName,
                onTap: () => context.push('/settings/appearance'),
              ),
              if (isUnlocked)
                ZakoSettingsItem(
                  icon: icons.playCircle,
                  title: '播放设置',
                  onTap: () => context.push('/settings/player'),
                ),
              ZakoSettingsItem(
                icon: icons.security,
                title: '隐私设置',
                onTap: () => context.push('/settings/privacy'),
              ),
              if (isUnlocked && longPressShareUnlocked)
                ZakoSettingsItem(
                  icon: icons.share,
                  title: '分享设置',
                  onTap: () => context.push('/settings/share'),
                ),
            ],
          ),
          SizedBox(height: tokens.sectionGap),
          ZakoSettingsGroup(
            title: '数据与应用',
            items: [
              if (isUnlocked)
                ZakoSettingsItem(
                  icon: icons.download,
                  title: '下载设置',
                  onTap: () => context.push('/settings/download'),
                ),
              if (isUnlocked && cosAvUnlocked)
                ZakoSettingsItem(
                  icon: icons.dataSource,
                  title: '源站设置',
                  onTap: () => context.push('/settings/datasource'),
                ),
              if (isUnlocked)
                ZakoSettingsItem(
                  icon: icons.backup,
                  title: '备份还原',
                  onTap: () => context.push('/backup-restore'),
                ),
              ZakoSettingsItem(
                icon: icons.clearCache,
                title: '清理缓存',
                onTap: () => confirmClearAppCache(
                  context,
                  ref,
                  cacheSizeLabel,
                  isUnlocked: isUnlocked,
                ),
              ),
              ZakoSettingsItem(
                icon: icons.settings,
                title: '全部设置',
                onTap: () => context.push('/settings'),
              ),
              ZakoSettingsItem(
                icon: icons.info,
                title: '关于应用',
                onTap: () => context.push('/about'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
