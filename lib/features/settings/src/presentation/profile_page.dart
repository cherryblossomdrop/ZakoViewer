import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_profile_widgets.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_style_selector_group.dart';
import 'settings_tile_widgets.dart';

/// Redesigned Profile tab implementing Scheme A:
/// brand header, 3-column neutral library overview, unlocked source status bar,
/// and streamlined common tools.
class ProfilePage extends ConsumerStatefulWidget {
  const ProfilePage({super.key});

  @override
  ConsumerState<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends ConsumerState<ProfilePage> {
  String? _measuredCacheLabel;

  @override
  void initState() {
    super.initState();
    Future.microtask(_refreshCacheSize);
  }

  Future<void> _refreshCacheSize() async {
    try {
      final bytes = await ref
          .read(coverCacheManagerProvider)
          .computeCacheBytes();
      if (!mounted) return;
      final currentSettingsLabel = ref.read(settingsProvider).cacheSizeLabel;
      if (bytes > 0 || currentSettingsLabel.isEmpty) {
        final formatted = StorageByteFormatter.formatBytes(bytes);
        if (_measuredCacheLabel != formatted) {
          setState(() => _measuredCacheLabel = formatted);
        }
      }
    } catch (_) {
      // Ignore transient cache directory read errors.
    }
  }

  Future<void> _handleClearCache(String currentLabel) async {
    final cleared = await confirmClearAppCache(context, ref, currentLabel);
    if (!cleared || !mounted) return;
    setState(() => _measuredCacheLabel = '0 B');
    unawaited(_refreshCacheSize());
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final activeSource = ref.watch(activeContentSourceProvider);
    final isArticleMode = activeSource.isArticle;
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

    final (cacheSizeLabel, sfwHistoryCount, sfwBookmarkCount) = ref.watch(
      settingsProvider.select(
        (s) => (
          s.cacheSizeLabel,
          s.sfwReadHistoryIds.length,
          s.sfwBookmarkedArticleIds.length,
        ),
      ),
    );
    final historyCount = ref.watch(
      watchHistoryStoreProvider.select((l) => l.length),
    );
    final downloadCount = ref.watch(
      downloadsStoreProvider.select((s) => s.tasks.length),
    );
    final watchLaterCount = ref.watch(
      watchLaterStoreProvider.select((l) => l.length),
    );

    final effectiveCacheLabel =
        (_measuredCacheLabel != null && _measuredCacheLabel!.isNotEmpty)
        ? _measuredCacheLabel!
        : cacheSizeLabel;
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
        appBar: ZakoPageTopBar(
          title: '我的',
          showBackButton: false,
          actions: [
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
        body: ListView(
          scrollCacheExtent: ScrollCacheExtent.pixels(tokens.scrollCacheExtent),
          padding: EdgeInsets.fromLTRB(
            tokens.lg,
            tokens.md,
            tokens.lg,
            bottomInset + tokens.xl,
          ),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: tokens.dialogMaxWidth * 2),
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
                        onManageTap: () => context.push('/settings/datasource'),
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
                          onTap: () =>
                              unawaited(_handleClearCache(effectiveCacheLabel)),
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
          ],
        ),
      ),
    );
  }
}
