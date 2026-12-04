import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/config/app_settings_state.dart';
import '../../../core/platform/platform_providers.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../data/source/video_data_source.dart';
import '../../../shared/widgets/zako_button.dart';
import '../../../shared/widgets/zako_page_topbar.dart';
import '../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../shared/widgets/zako_toast.dart';
import '../../downloads/application/downloads_view_notifier.dart';
import '../../downloads/presentation/download_dir_picker_helper.dart';
import 'settings_tile_widgets.dart';

/// Download directory, portable path layout, and concurrency settings subpage.
class DownloadSettingsPage extends ConsumerStatefulWidget {
  const DownloadSettingsPage({super.key});

  @override
  ConsumerState<DownloadSettingsPage> createState() =>
      _DownloadSettingsPageState();
}

class _DownloadSettingsPageState extends ConsumerState<DownloadSettingsPage>
    with WidgetsBindingObserver {
  bool _hasStoragePermission = true;
  bool _checkingPermission = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refreshPermissionStatus());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshPermissionStatus());
    }
  }

  Future<void> _refreshPermissionStatus() async {
    final granted = await ref
        .read(platformCapabilitiesBridgeProvider)
        .checkStoragePermission();
    if (!mounted) return;
    if (_hasStoragePermission != granted) {
      setState(() => _hasStoragePermission = granted);
    }
  }

  Future<void> _requestStoragePermission() async {
    if (_checkingPermission) return;
    setState(() => _checkingPermission = true);
    final granted = await ref
        .read(platformCapabilitiesBridgeProvider)
        .requestStoragePermission();
    if (!mounted) return;
    setState(() {
      _hasStoragePermission = granted;
      _checkingPermission = false;
    });
    ZakoToast.show(
      context,
      granted ? '存储权限已授权' : '请在系统设置中授予存储权限',
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final storageBridge = ref.watch(storageBridgeProvider);
    final settings = ref.watch(settingsProvider);
    final sources = ref.watch(dataSourceRegistryProvider).allSources;
    final notifier = ref.read(settingsProvider.notifier);
    final bottomInset = ZakoShellInsets.bottomOf(context);

    final activeDownloadDir = ref.watch(resolvedDownloadDirProvider);
    final optimalBySource = settings.optimalDownloadThreadsBySource;
    final sourceHints = [
      for (final source in sources)
        optimalBySource[source.id] != null
            ? '${source.displayName} 实测最佳 ${optimalBySource[source.id]} 线程'
            : '${source.displayName} 建议 16 线程',
    ];
    final threadsSubtitle = sourceHints.isEmpty
        ? '单视频并发拉取线程数，支持限流自动降档探测'
        : '单视频并发拉取线程数（${sourceHints.join(' · ')}）';
    final threadOptions = [
      for (final n in const [2, 4, 8, 16, 32])
        _buildThreadOption(n, sources, optimalBySource),
    ];

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: const ZakoPageTopBar(title: '下载设置'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.lg,
          tokens.md,
          tokens.lg,
          bottomInset + tokens.xl,
        ),
        children: [
          SettingsGroupColumn(
            title: '存储权限',
            children: [
              SettingsSegmentedCard(
                borderRadius: segmentedSettingsRadius(tokens, 0, 1),
                child: Row(
                  children: [
                    Icon(
                      icons.storage,
                      size: tokens.iconLg,
                      color: colorScheme.primary,
                    ),
                    SizedBox(width: tokens.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            storageBridge.isPortableMode
                                ? '便携目录存储就绪'
                                : (_hasStoragePermission
                                      ? '外部存储权限已授权'
                                      : '需要存储访问权限'),
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          SizedBox(height: tokens.xxs),
                          Text(
                            storageBridge.isPortableMode
                                ? '所有数据严格隔离在可执行文件同级 ./data/ 下，零系统残留'
                                : (_hasStoragePermission
                                      ? '已具备读写公共目录及离线缓存目录权限'
                                      : '请授予外部存储权限以支持完整下载与公共目录导出'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: tokens.sm),
                    if (storageBridge.isPortableMode || _hasStoragePermission)
                      Icon(
                        icons.check,
                        size: tokens.iconMd,
                        color: colorScheme.primary,
                      )
                    else
                      ZakoButton(
                        label: '授权访问',
                        variant: ZakoButtonVariant.filled,
                        compact: true,
                        onPressed: _checkingPermission
                            ? null
                            : _requestStoragePermission,
                      ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.sectionGap),
          SettingsGroupColumn(
            title: '下载路径',
            children: [
              SettingsSegmentedCard(
                borderRadius: segmentedSettingsRadius(tokens, 0, 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '离线缓存与下载目录',
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          SizedBox(height: tokens.xxs),
                          Text(
                            activeDownloadDir,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: tokens.sm),
                    ZakoButton(
                      label: '浏览目录',
                      icon: icons.folderOpen,
                      variant: ZakoButtonVariant.outlined,
                      compact: true,
                      onPressed: () => pickAndMigrateDownloadDirectory(
                        context,
                        ref,
                        currentPath: activeDownloadDir,
                      ),
                    ),
                  ],
                ),
              ),
              SettingsOptionSelectorTile<int>(
                title: '并发下载分片',
                subtitle: threadsSubtitle,
                borderRadius: segmentedSettingsRadius(tokens, 1, 2),
                selectedValue: settings.downloadThreads,
                options: threadOptions,
                onSelected: notifier.setDownloadThreads,
              ),
            ],
          ),
        ],
      ),
    );
  }

  SettingsChoiceOption<int> _buildThreadOption(
    int count,
    List<VideoDataSource> sources,
    Map<String, int> optimalBySource,
  ) {
    final measuredNames = [
      for (final s in sources)
        if (optimalBySource[s.id] == count) s.displayName,
    ];
    final defaultNames = [
      if (count == 16)
        for (final s in sources)
          if (optimalBySource[s.id] == null) s.displayName,
    ];
    final parts = <String>[
      if (measuredNames.isNotEmpty) '${measuredNames.join(' / ')} 实测最佳',
      if (defaultNames.isNotEmpty) '${defaultNames.join(' / ')} 默认建议',
    ];
    return SettingsChoiceOption<int>(
      value: count,
      label: '$count 线程',
      buttonLabel: '$count 线程',
      subtitle: parts.isEmpty ? null : parts.join(' · '),
    );
  }
}
