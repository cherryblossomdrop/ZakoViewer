import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_profile_widgets.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_style_selector_group.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/app_cache_size_notifier.dart';
import 'settings_tile_widgets.dart';

/// Redesigned Profile tab implementing Scheme A:
/// brand header, 3-column neutral library overview, unlocked source status bar,
/// and streamlined common tools.
class ProfilePage extends ConsumerStatefulWidget {
  const ProfilePage({super.key});

  @override
  ConsumerState<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends ConsumerState<ProfilePage>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(
      () => ref.read(appCacheSizeProvider.notifier).ensureLoaded(),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(ref.read(appCacheSizeProvider.notifier).refreshIfStale());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final activeSource = ref.watch(activeContentSourceProvider);
    final isArticleMode = activeSource.isArticle;
    final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
    final externalPluginsUnlocked = ref.watch(externalPluginsUnlockedProvider);
    final enabledSourcesCount = ref.watch(
      enabledContentSourcesProvider.select((list) => list.length),
    );
    final effectiveEnabledPluginCount = enabledSourcesCount > 0
        ? enabledSourcesCount
        : (!activeSource.isNone && activeSource.isJsPlugin ? 1 : 0);
    final activeSourceName = activeSource.displayName.trim().isNotEmpty
        ? activeSource.displayName.trim()
        : '未选择';

    final (sfwHistoryCount, sfwBookmarkCount) = ref.watch(
      settingsProvider.select(
        (s) => (
          s.sfwReadHistoryIds.length,
          s.sfwBookmarkedArticleIds.length,
        ),
      ),
    );
    final effectiveCacheLabel = ref.watch(
      appCacheSizeProvider.select((s) => s.formattedLabel),
    );
    final historyCount = ref.watch(
      watchHistoryStoreProvider.select(
        (l) => sfwOnly ? l.where((e) => !e.isNsfw).length : l.length,
      ),
    );
    final downloadCount = ref.watch(
      downloadsStoreProvider.select(
        (s) => sfwOnly
            ? s.tasks.where((t) => !t.isNsfw).length
            : s.tasks.length,
      ),
    );
    final watchLaterCount = ref.watch(
      watchLaterStoreProvider.select(
        (l) => sfwOnly ? l.where((v) => !v.isNsfw).length : l.length,
      ),
    );

    final cacheTrailingText = effectiveCacheLabel.isNotEmpty
        ? '已缓存 $effectiveCacheLabel'
        : null;
    final bottomInset = ZakoShellInsets.bottomOf(context);

    final metrics = isArticleMode
        ? [
            ZakoProfileMetricItem(
              value: '$sfwHistoryCount',
              label: '阅读历史',
              onTap: () => context.push('/watch-history'),
            ),
            ZakoProfileMetricItem(
              value: '$sfwBookmarkCount',
              label: '资讯书签',
              onTap: () => context.go('/favorites'),
            ),
            ZakoProfileMetricItem(
              value: '$downloadCount',
              label: '离线下载',
              onTap: () => context.push('/downloads'),
            ),
          ]
        : [
            ZakoProfileMetricItem(
              value: '$historyCount',
              label: '观看历史',
              onTap: () => context.push('/watch-history'),
            ),
            ZakoProfileMetricItem(
              value: '$downloadCount',
              label: '离线下载',
              onTap: () => context.push('/downloads'),
            ),
            ZakoProfileMetricItem(
              value: '$watchLaterCount',
              label: '稍后再看',
              onTap: () => context.push('/watch-later'),
            ),
          ];

    return ZakoAmbientHaloBackdrop(
      child: Scaffold(
        backgroundColor: tokens.transparent,
        body: SafeArea(
          bottom: false,
          child: ListView(
            scrollCacheExtent: ScrollCacheExtent.pixels(
              tokens.scrollCacheExtent,
            ),
            padding: EdgeInsets.only(bottom: bottomInset + tokens.xl),
            children: [
              SizedBox(
                height: kToolbarHeight,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: tokens.sm),
                  child: Row(
                    children: [
                      SizedBox(width: tokens.sm),
                      Expanded(
                        child: Text(
                          '我的',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: tokens.headingWeight,
                          ),
                        ),
                      ),
                      ZakoIconButton(
                        tooltip: sfwOnly ? '关闭仅 SFW 模式' : '开启仅 SFW 模式',
                        icon: sfwOnly ? icons.verified : icons.security,
                        active: sfwOnly,
                        tonal: sfwOnly,
                        iconSize: tokens.iconMd,
                        onPressed: () {
                          final next = !sfwOnly;
                          final settings = ref.read(settingsProvider);
                          final plan = resolveSfwOnlyTogglePlan(
                            ref.read(jsPluginManagerProvider).records,
                            settings.activeSourceId,
                          );
                          ref.read(settingsProvider.notifier).setSfwOnly(
                            next,
                            currentSourceIsNsfw: plan.currentSourceIsNsfw,
                            fallbackSfwSourceId: plan.fallbackSfwSourceId,
                          );
                          ZakoToast.show(
                            context,
                            next ? '已开启仅 SFW 模式' : '已关闭仅 SFW 模式',
                          );
                        },
                      ),
                      const ZakoThemeModeToggleButton(),
                      ZakoIconButton(
                        tooltip: '设置',
                        icon: icons.settings,
                        iconSize: tokens.iconMd,
                        onPressed: () => context.push('/settings'),
                      ),
                      SizedBox(width: tokens.xs),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.lg,
                  tokens.md,
                  tokens.lg,
                  0,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: tokens.dialogMaxWidth * 2,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ZakoProfileBrandHeader(
                          appName: 'ZakoViewer',
                          versionBadge: 'v$kAppVersionName',
                          subtitle: isArticleMode
                              ? '轻量化媒体播放器 · 本地与在线内容库'
                              : '轻量化媒体播放器 · 本地与在线媒体库',
                        ),
                        SizedBox(height: tokens.sectionGap),
                        ZakoProfileMetricsCard(title: '片库概览', metrics: metrics),
                        SizedBox(height: tokens.sectionGap),
                        if (externalPluginsUnlocked) ...[
                          ZakoProfileSourceStatusCard(
                            sourceName: activeSourceName,
                            enabledPluginCount: effectiveEnabledPluginCount,
                            onManageTap: () =>
                                context.push('/settings/datasource'),
                          ),
                          SizedBox(height: tokens.sectionGap),
                        ],
                        ZakoSettingsGroup(
                          title: '常用工具',
                          items: [
                            ZakoSettingsItem(
                              icon: icons.palette,
                              title: '外观风格',
                              trailingText: tokens.visualStyle.displayName,
                              onTap: () => context.push('/settings/appearance'),
                            ),
                            ZakoSettingsItem(
                              icon: icons.backup,
                              title: '备份与还原',
                              onTap: () => context.push('/backup-restore'),
                            ),
                            ZakoSettingsItem(
                              icon: icons.clearCache,
                              title: '清理缓存',
                              trailingText: cacheTrailingText,
                              onTap: () => unawaited(
                                confirmClearAppCache(
                                  context,
                                  ref,
                                  effectiveCacheLabel,
                                ),
                              ),
                            ),
                            ZakoSettingsItem(
                              icon: icons.log,
                              title: '运行日志',
                              onTap: () => context.push('/logs'),
                            ),
                            ZakoSettingsItem(
                              icon: icons.info,
                              title: '关于 ZakoViewer',
                              trailingText: 'v$kAppVersionName',
                              onTap: () => context.push('/about'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
