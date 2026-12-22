import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_profile_widgets.dart';
import '../application/app_cache_size_notifier.dart';
import 'settings_tile_widgets.dart';

/// All-settings hub with uniform dual-line rhythm and dynamic status pills.
class SettingsHubPage extends ConsumerStatefulWidget {
  const SettingsHubPage({super.key});

  @override
  ConsumerState<SettingsHubPage> createState() => _SettingsHubPageState();
}

class _SettingsHubPageState extends ConsumerState<SettingsHubPage>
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

  String _formatEnginePill(String engine) {
    if (isSystemPlayerEngine(engine)) return '系统内核';
    if (engine.startsWith('libmpv')) return 'libmpv';
    return engine;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final (defaultEngine, downloadThreads, proxyPillLabel) = ref.watch(
      settingsProvider.select(
        (s) => (
          s.defaultEngine,
          s.downloadThreads,
          s.networkProxyConfig.statusPillLabel,
        ),
      ),
    );
    final effectiveCacheLabel = ref.watch(
      appCacheSizeProvider.select((s) => s.formattedLabel),
    );
    final externalPluginsUnlocked = ref.watch(externalPluginsUnlockedProvider);
    final engineOptions = ref.watch(effectivePlayerEnginesProvider);
    final effectiveEngine = normalizePlayerEngineForPlatform(
      defaultEngine,
      engineOptions,
    );
    final activeSource = ref.watch(activeContentSourceProvider);
    final enabledSourcesCount = ref.watch(
      enabledContentSourcesProvider.select((list) => list.length),
    );
    final effectiveEnabledPluginCount = enabledSourcesCount > 0
        ? enabledSourcesCount
        : (!activeSource.isNone && activeSource.isJsPlugin ? 1 : 0);

    return SettingsPageScaffold(
      title: '设置',
      children: [
        ZakoSettingsGroup(
          title: '个性化与隐私',
          items: [
            ZakoSettingsItem(
              icon: icons.palette,
              title: '外观设置',
              subtitle: '主题、配色与双视觉风格',
              trailingText: tokens.visualStyle.displayName,
              onTap: () => context.push('/settings/appearance'),
            ),
            ZakoSettingsItem(
              icon: icons.security,
              title: '隐私设置',
              subtitle: '封面模糊、无痕浏览与防扫描',
              onTap: () => context.push('/settings/privacy'),
            ),
            ZakoSettingsItem(
              icon: icons.share,
              title: '分享设置',
              subtitle: '链接分享与暗号口令配置',
              onTap: () => context.push('/settings/share'),
            ),
          ],
        ),
        ZakoSettingsGroup(
          title: '播放与下载',
          items: [
            ZakoSettingsItem(
              icon: icons.playCircle,
              title: '播放设置',
              subtitle: '解码内核、硬解与手势控制',
              trailingText: _formatEnginePill(effectiveEngine),
              onTap: () => context.push('/settings/player'),
            ),
            ZakoSettingsItem(
              icon: icons.download,
              title: '下载设置',
              subtitle: '并发线程、保存目录与权限',
              trailingText: '$downloadThreads 线程',
              onTap: () => context.push('/settings/download'),
            ),
            ZakoSettingsItem(
              icon: icons.globe,
              title: '网络代理',
              subtitle: '直连、系统代理与自定义路由',
              subtitleMaxLines: 1,
              trailingText: proxyPillLabel,
              onTap: () => context.push('/settings/network'),
            ),
            if (externalPluginsUnlocked)
              ZakoSettingsItem(
                icon: icons.dataSource,
                title: '插件管理',
                subtitle: '插件启停、数据源与线路',
                subtitleMaxLines: 1,
                trailingText: '已启用 $effectiveEnabledPluginCount 个',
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
              trailingText:
                  effectiveCacheLabel.isNotEmpty ? effectiveCacheLabel : null,
              onTap: () => unawaited(
                confirmClearAppCache(context, ref, effectiveCacheLabel),
              ),
            ),
            ZakoSettingsItem(
              icon: icons.backup,
              title: '备份还原',
              subtitle: '导入导出 ZIP 数据与跨端备份',
              onTap: () => context.push('/backup-restore'),
            ),
            ZakoSettingsItem(
              icon: icons.log,
              title: '导出日志',
              subtitle: '查看与导出应用诊断日志',
              onTap: () => context.push('/logs'),
            ),
          ],
        ),
      ],
    );
  }
}
