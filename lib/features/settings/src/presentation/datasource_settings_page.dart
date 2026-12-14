import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/web_challenge_dialog.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'settings_tile_widgets.dart';

/// Data source & CDN node routing settings subpage.
class DataSourceSettingsPage extends ConsumerStatefulWidget {
  const DataSourceSettingsPage({super.key});

  @override
  ConsumerState<DataSourceSettingsPage> createState() =>
      _DataSourceSettingsPageState();
}

class _DataSourceSettingsPageState
    extends ConsumerState<DataSourceSettingsPage> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      final sourceId = ref.read(settingsProvider).activeSourceId;
      unawaited(ref.read(sourceLineLoaderProvider).ensureLinesLoaded(sourceId));
    });
  }

  Future<void> _openSourceVerification(
    BuildContext context,
    WidgetRef ref,
    VideoDataSource source,
  ) async {
    final entryUrl = source.webChallengeEntryUrl;
    if (entryUrl == null || entryUrl.isEmpty) return;
    final result = await showWebChallengeDialog(
      context: context,
      ref: ref,
      sourceId: source.id,
      initialUrl: entryUrl,
    );
    if (!context.mounted) return;
    if (result != null && result.hasClearance) {
      unawaited(
        ref
            .read(sourceLineLoaderProvider)
            .ensureLinesLoaded(source.id, forceRetry: true),
      );
      ZakoToast.show(context, '验证凭证已保存');
    }
  }

  Future<void> _confirmClearClearance(
    BuildContext context,
    AppSettingsNotifier notifier,
    VideoDataSource source,
  ) async {
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '清除会话凭证',
      message:
          '清除已保存的 ${source.displayName} Cookie 与 User-Agent 后，下次访问遇拦截时需重新完成人机验证。',
      cancelLabel: '取消操作',
      confirmLabel: '确认清除',
    );
    if (!confirmed || !context.mounted) return;
    notifier.clearSourceClearance(source.id);
    ZakoToast.show(context, '已清除会话凭证');
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final settings = ref.watch(settingsProvider);
    final lineOptions = ref.watch(dynamicCdnLineOptionsProvider);
    final isFetchingLines = ref.watch(
      fetchingSourceLinesProvider.select(
        (set) => set.contains(settings.activeSourceId),
      ),
    );
    final preferredNode = settings.preferredNodeForSource(settings.activeSourceId);
    final notifier = ref.read(settingsProvider.notifier);
    final bottomInset = ZakoShellInsets.bottomOf(context);
    final registry = ref.watch(dataSourceRegistryProvider);
    final availableSources = registry.allSources;
    final challengeSources = registry.webChallengeSources;
    final groupItemCount = 3 + challengeSources.length;
    final isNarrow = MediaQuery.sizeOf(context).width < tokens.sheetMaxWidth;

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: const ZakoPageTopBar(title: '源站设置'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.lg,
          tokens.md,
          tokens.lg,
          bottomInset + tokens.xl,
        ),
        children: [
          SettingsGroupColumn(
            title: '视频数据源',
            children: [
              SettingsOptionSelectorTile<String>(
                title: '当前激活数据源',
                subtitle: '切换首页推荐、搜索与详情页优先使用的数据源插件',
                borderRadius: segmentedSettingsRadius(tokens, 0, groupItemCount),
                selectedValue: settings.activeSourceId,
                options: availableSources.isNotEmpty
                    ? [
                        for (final source in availableSources)
                          SettingsChoiceOption(
                            value: source.id,
                            label: source.displayName,
                          ),
                      ]
                    : const [
                        SettingsChoiceOption(value: 'cosav', label: 'CosAV'),
                        SettingsChoiceOption(value: 'javguru', label: 'JavGuru'),
                      ],
                onSelected: (sourceId) {
                  notifier.setActiveSourceId(
                    sourceId,
                    cachedLines: ref.read(sourceLineCacheProvider)[sourceId] ?? const [],
                  );
                  unawaited(
                    ref.read(sourceLineLoaderProvider).ensureLinesLoaded(sourceId),
                  );
                },
              ),
              SettingsSwitchTile(
                title: 'CosAV 数据源',
                subtitle: '提供在线推荐、搜索与视频详情解析',
                value: settings.cosAvEnabled,
                borderRadius: segmentedSettingsRadius(tokens, 1, groupItemCount),
                onChanged: (enabled) {
                  notifier.setCosAvEnabled(enabled);
                  if (enabled && settings.activeSourceId == 'cosav') {
                    unawaited(
                      ref
                          .read(sourceLineLoaderProvider)
                          .ensureLinesLoaded('cosav', forceRetry: true),
                    );
                  }
                },
              ),
              SettingsSwitchTile(
                title: 'JavGuru 数据源',
                subtitle: '解析 JavGuru 站点目录、详情元数据与播放线路',
                value: settings.javGuruEnabled,
                borderRadius: segmentedSettingsRadius(tokens, 2, groupItemCount),
                onChanged: (enabled) {
                  notifier.setJavGuruEnabled(enabled);
                  if (enabled && settings.activeSourceId == 'javguru') {
                    unawaited(
                      ref
                          .read(sourceLineLoaderProvider)
                          .ensureLinesLoaded('javguru', forceRetry: true),
                    );
                  }
                },
              ),
              for (var i = 0; i < challengeSources.length; i++)
                Builder(
                  builder: (context) {
                    final source = challengeSources[i];
                    final hasClearance =
                        (settings.sourceCookies[source.id] ?? '').isNotEmpty;
                    return SettingsSegmentedCard(
                      borderRadius: segmentedSettingsRadius(
                        tokens,
                        3 + i,
                        groupItemCount,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '${source.displayName} 人机验证',
                                  style: theme.textTheme.bodyLarge?.copyWith(
                                    fontWeight: tokens.emphasisWeight,
                                  ),
                                ),
                                SizedBox(height: tokens.xxs),
                                Text(
                                  hasClearance
                                      ? '已保存会话凭证'
                                      : '未验证（遇拦截时需手动验证）',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          SizedBox(width: tokens.sm),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (hasClearance) ...[
                                ZakoButton(
                                  label: '清除凭证',
                                  variant: ZakoButtonVariant.outlined,
                                  compact: true,
                                  onPressed: () => _confirmClearClearance(
                                    context,
                                    notifier,
                                    source,
                                  ),
                                ),
                                SizedBox(width: tokens.xs),
                              ],
                              ZakoButton(
                                label: '手动验证',
                                icon: (hasClearance && isNarrow)
                                    ? null
                                    : icons.verified,
                                variant: ZakoButtonVariant.tonal,
                                compact: true,
                                onPressed: () => _openSourceVerification(
                                  context,
                                  ref,
                                  source,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
            ],
          ),
          SizedBox(height: tokens.sectionGap),
          SettingsGroupColumn(
            title: '流媒体线路',
            children: [
              SettingsSwitchTile(
                title: '自动测速选优',
                subtitle: settings.autoCdnRoute
                    ? '起播时自动测速并选择延迟最低的流媒体节点'
                    : '固定使用下方选定的默认优先节点',
                value: settings.autoCdnRoute,
                borderRadius: segmentedSettingsRadius(
                  tokens,
                  0,
                  settings.autoCdnRoute ? 1 : 2,
                ),
                onChanged: notifier.setAutoCdnRoute,
              ),
              if (!settings.autoCdnRoute)
                SettingsOptionSelectorTile<String>(
                  title: '默认优先节点',
                  subtitle: isFetchingLines
                      ? '正在从当前数据源获取可用线路并写入缓存…'
                      : (lineOptions.isNotEmpty
                            ? '关闭自动选优后优先使用的流媒体线路（随数据源缓存自动切换）'
                            : '暂未获取到该源线路，请检查网络或完成上方人机验证'),
                  borderRadius: segmentedSettingsRadius(tokens, 1, 2),
                  selectedValue: lineOptions.isNotEmpty
                      ? (lineOptions.contains(preferredNode)
                            ? preferredNode
                            : lineOptions.first)
                      : '',
                  options: lineOptions.isNotEmpty
                      ? [
                          for (final line in lineOptions)
                            SettingsChoiceOption(value: line, label: line),
                        ]
                      : const [
                          SettingsChoiceOption(value: '', label: '暂无缓存线路'),
                        ],
                  onSelected: (val) {
                    if (val.isEmpty) return;
                    notifier.setPreferredCdnNode(
                      val,
                      sourceId: settings.activeSourceId,
                    );
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }
}
