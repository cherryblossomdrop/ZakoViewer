import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_profile_widgets.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import 'settings_tile_widgets.dart';

/// Full Profile tab screen adapting hero metrics to active content kind.
class ProfilePage extends ConsumerWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final isArticleMode =
        ref.watch(activeContentSourceKindProvider) ==
        ActiveContentSourceKind.article;
    final (cacheSizeLabel, sfwHistoryCount) = ref.watch(
      settingsProvider.select(
        (s) => (s.cacheSizeLabel, s.sfwReadHistoryIds.length),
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
            actions: [
              ZakoProfileHeroAction(
                icon: icons.history,
                title: isArticleMode ? '阅读历史' : '历史记录',
                subtitle: isArticleMode ? '$sfwHistoryCount 篇足迹' : '$historyCount 条足迹',
                onTap: () => context.push('/watch-history'),
              ),
              ZakoProfileHeroAction(
                icon: icons.download,
                title: '离线下载',
                subtitle: '$downloadCount 项内容',
                onTap: () => context.push('/downloads'),
              ),
            ],
          ),
          SizedBox(height: tokens.sectionGap),
          ZakoSettingsGroup(
            title: '内容与偏好',
            items: [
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
              ZakoSettingsItem(
                icon: icons.download,
                title: '下载设置',
                onTap: () => context.push('/settings/download'),
              ),
              ZakoSettingsItem(
                icon: icons.dataSource,
                title: '插件管理',
                onTap: () => context.push('/settings/datasource'),
              ),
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
