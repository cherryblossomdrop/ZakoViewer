import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/web_challenge_dialog.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'plugin_batch_install_dialog.dart';
import 'plugin_detail_sheet.dart';
import 'plugin_install_review_dialog.dart';
import 'plugin_management_cards.dart';
import 'settings_tile_widgets.dart';

/// Plugin management, content source selector, and CDN routing settings page.
class DataSourceSettingsPage extends ConsumerStatefulWidget {
  const DataSourceSettingsPage({super.key});

  @override
  ConsumerState<DataSourceSettingsPage> createState() =>
      _DataSourceSettingsPageState();
}

class _DataSourceSettingsPageState
    extends ConsumerState<DataSourceSettingsPage> {
  bool _busy = false;
  bool _pickingPlugins = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      if (!mounted) return;
      await ref.read(jsPluginManagerProvider.notifier).ensureInitialized();
      if (!mounted) return;
      final active = ref.read(activeContentSourceProvider);
      if (active.isVideo && active.sourceId != null) {
        unawaited(
          ref.read(sourceLineLoaderProvider).ensureLinesLoaded(active.sourceId!),
        );
      }
    });
  }

  String _formatPluginError(Object error) {
    if (error is JsSandboxException) return error.message;
    if (error is DataSourceException) return error.message;
    return error.toString();
  }

  Future<void> _runPluginTask(Future<void> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await task();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _prepareAndReviewLocalPluginFile(String filePath) async {
    final manager = ref.read(jsPluginManagerProvider.notifier);
    try {
      final preview = await manager.prepareInstallFromFile(filePath);
      if (!mounted) return;
      await _reviewAndCommitPreview(preview);
    } catch (e) {
      if (mounted) {
        ZakoToast.show(context, '插件预检失败：${_formatPluginError(e)}');
      }
    }
  }

  Future<void> _prepareAndReviewBatchLocalPluginFiles(
    List<String> filePaths,
  ) async {
    final manager = ref.read(jsPluginManagerProvider.notifier);
    final rawItems = <PluginBatchPreflightItem>[];
    for (final filePath in filePaths) {
      final fileName = extractBatchFileName(filePath);
      try {
        final preview = await manager.prepareInstallFromFile(filePath);
        rawItems.add(
          PluginBatchPreflightItem.ready(
            filePath: filePath,
            fileName: fileName,
            preview: preview,
          ),
        );
      } catch (e) {
        rawItems.add(
          PluginBatchPreflightItem.failed(
            filePath: filePath,
            fileName: fileName,
            errorMessage: _formatPluginError(e),
          ),
        );
      }
    }
    if (!mounted) return;

    final resolvedItems = resolveBatchPreflightDuplicates(rawItems);
    final approvedPreviews = await showPluginBatchInstallReviewDialog(
      context: context,
      items: resolvedItems,
      sfwOnlyEnabled: ref.read(sfwOnlyEnabledProvider),
    );
    if (approvedPreviews == null || approvedPreviews.isEmpty || !mounted) {
      return;
    }

    var successCount = 0;
    final failures = <String>[];
    for (final preview in approvedPreviews) {
      try {
        await manager.commitInstall(preview);
        successCount++;
      } catch (e) {
        failures.add('${preview.manifest.name}：${_formatPluginError(e)}');
      }
    }
    if (!mounted) return;

    if (failures.isEmpty) {
      ZakoToast.show(context, '批量安装完成：成功 $successCount 个');
    } else {
      ZakoToast.show(
        context,
        '批量安装完成：成功 $successCount 个，失败 ${failures.length} 个（${failures.join('；')}）',
      );
    }
  }

  Future<void> _importLocalPlugin() async {
    if (_pickingPlugins || _busy) return;
    setState(() => _pickingPlugins = true);

    final storagePaths = ref.read(storagePathsProvider);
    final pluginsDir = storagePaths.pluginsDir.trim();
    var pickedPaths = const <String>[];
    try {
      try {
        pickedPaths = await ref
            .read(storageBridgeProvider)
            .pickFiles(
              allowedExtensions: const ['.js'],
              initialDirectory: pluginsDir.isEmpty ? null : pluginsDir,
              dialogTitle: '选择插件脚本',
            );
      } on PlatformException catch (e) {
        if (e.code == 'already_active') return;
        if (mounted) {
          ZakoToast.show(context, '无法打开系统文件选择器，请重试');
        }
        return;
      } catch (_) {
        if (mounted) {
          ZakoToast.show(context, '无法打开系统文件选择器，请重试');
        }
        return;
      }

      if (pickedPaths.isEmpty || !mounted) return;

      if (pickedPaths.length == 1) {
        await _runPluginTask(
          () => _prepareAndReviewLocalPluginFile(pickedPaths.first),
        );
        return;
      }
      await _runPluginTask(
        () => _prepareAndReviewBatchLocalPluginFiles(pickedPaths),
      );
    } finally {
      if (pickedPaths.isNotEmpty) {
        unawaited(
          cleanupStagedPickedFiles(
            pickedPaths,
            cacheDir: storagePaths.cacheDir,
          ),
        );
      }
      if (mounted) {
        setState(() => _pickingPlugins = false);
      }
    }
  }

  Future<void> _importFromClipboard() {
    return _runPluginTask(() async {
      final manager = ref.read(jsPluginManagerProvider.notifier);
      try {
        await manager.runWithClipboardPluginFile(
          _prepareAndReviewLocalPluginFile,
        );
      } catch (e) {
        if (mounted) {
          ZakoToast.show(context, _formatPluginError(e));
        }
      }
    });
  }

  Future<void> _installFromUrl() async {
    final url = await showPluginUrlInputDialog(context: context);
    if (url == null || !mounted) return;

    await _runPluginTask(() async {
      final manager = ref.read(jsPluginManagerProvider.notifier);
      try {
        final preview = await manager.fetchAndPrepareFromUrl(url);
        if (!mounted) return;
        await _reviewAndCommitPreview(preview);
      } catch (e) {
        if (mounted) {
          ZakoToast.show(context, '拉取或预检失败：${_formatPluginError(e)}');
        }
      }
    });
  }

  Future<void> _reviewAndCommitPreview(JsPluginInstallPreview preview) async {
    final approved = await showPluginInstallReviewDialog(
      context: context,
      preview: preview,
      sfwOnlyEnabled: ref.read(sfwOnlyEnabledProvider),
    );
    if (!approved || !mounted) return;

    final manager = ref.read(jsPluginManagerProvider.notifier);
    try {
      final record = await manager.commitInstall(preview);
      if (!mounted) return;
      ZakoToast.show(
        context,
        preview.diffReport.isUpdate
            ? '已更新插件「${record.manifest.name}」'
            : '已安装插件「${record.manifest.name}」',
      );
    } catch (e) {
      if (mounted) {
        ZakoToast.show(context, _formatPluginError(e));
      }
    }
  }

  Future<void> _openPluginDetail(JsPluginRecord record) async {
    final action = await showPluginDetailSheet(
      context: context,
      record: record,
      busy: _busy,
    );
    if (!mounted || action == null) return;
    switch (action) {
      case PluginDetailAction.reload:
        await _reloadPlugin(record);
      case PluginDetailAction.uninstall:
        await _confirmDeletePlugin(record);
    }
  }

  Future<void> _openInstallPluginMenu() async {
    final method = await showPluginInstallMenuSheet(context: context);
    if (!mounted || method == null) return;
    switch (method) {
      case PluginInstallMethod.local:
        await _importLocalPlugin();
      case PluginInstallMethod.clipboard:
        await _importFromClipboard();
      case PluginInstallMethod.url:
        await _installFromUrl();
    }
  }

  Future<void> _reloadPlugin(JsPluginRecord record) {
    return _runPluginTask(() async {
      try {
        await ref
            .read(jsPluginManagerProvider.notifier)
            .reloadPlugin(record.id);
        if (mounted) {
          ZakoToast.show(context, '已重载插件「${record.manifest.name}」');
        }
      } catch (e) {
        if (mounted) {
          ZakoToast.show(context, '重载失败：${_formatPluginError(e)}');
        }
      }
    });
  }

  Future<void> _confirmDeletePlugin(JsPluginRecord record) async {
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '确认卸载插件',
      message:
          '确定要卸载插件「${record.manifest.name}」(${record.id}) 吗？将同时清除其脚本文件与隔离缓存数据。',
      cancelLabel: '取消删除',
      confirmLabel: '确认删除',
    );
    if (!confirmed || !mounted) return;

    await _runPluginTask(() async {
      await ref
          .read(jsPluginManagerProvider.notifier)
          .uninstallPlugin(record.id);
      if (mounted) {
        ZakoToast.show(context, '已卸载插件「${record.manifest.name}」');
      }
    });
  }

  Future<void> _restoreDefaultNews() {
    return _runPluginTask(() async {
      try {
        final restored = await ref
            .read(jsPluginManagerProvider.notifier)
            .restoreBundledDefaultNewsPlugin();
        if (!mounted) return;
        ZakoToast.show(
          context,
          restored != null ? '已恢复默认资讯插件' : '未找到内置默认资讯插件',
        );
      } catch (e) {
        if (mounted) {
          ZakoToast.show(context, '恢复失败：${_formatPluginError(e)}');
        }
      }
    });
  }

  Future<void> _openSourceVerification(
    BuildContext context,
    VideoDataSource source,
  ) async {
    final entryUrl = source.webChallengeEntryUrl;
    if (entryUrl == null || entryUrl.isEmpty) return;
    final result = await showWebChallengeDialog(
      context: context,
      ref: ref,
      sourceId: source.id,
      initialUrl: entryUrl,
      allowedDomains: source.webChallengeAllowedDomains,
    );
    if (!context.mounted) return;
    if (result != null && result.hasClearance) {
      await ref
          .read(jsPluginManagerProvider.notifier)
          .applyWebChallengeResult(source.id, result, targetUrl: entryUrl);
      if (!context.mounted) return;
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
          '清除已保存的 ${source.displayName} Cookie 与 User-Agent 后，下次访问遇拦截时需重新通过人机验证。',
      cancelLabel: '取消操作',
      confirmLabel: '确认清除',
    );
    if (!confirmed || !context.mounted) return;
    ref.read(jsPluginManagerProvider.notifier).clearWebChallengeResult(source.id);
    ZakoToast.show(context, '已清除会话凭证');
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final externalUnlocked = ref.watch(externalPluginsUnlockedProvider);
    final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
    final pluginState = ref.watch(jsPluginManagerProvider);
    final pluginNotifier = ref.read(jsPluginManagerProvider.notifier);
    final enabledSources = ref.watch(enabledContentSourcesProvider);
    final activeSource = ref.watch(activeContentSourceProvider);
    final registry = ref.watch(dataSourceRegistryProvider);
    final challengeSources = registry.webChallengeSources;

    final visibleRecords = [
      for (final record in pluginState.records)
        if (!sfwOnly || !record.isNsfw) record,
    ];
    final hasBundledNews = pluginState.findById(kBundledMsnPluginId) != null;
    final pluginCardsCount = visibleRecords.length + (hasBundledNews ? 0 : 1);
    final isNarrow = MediaQuery.sizeOf(context).width < tokens.sheetMaxWidth;

    final selectedSourceValue = activeSource.sourceId ?? '';
    final sourceOptions = enabledSources.isNotEmpty
        ? [
            for (final src in enabledSources)
              SettingsChoiceOption(
                value: src.id,
                label:
                    '${src.displayName} (${src.kind == ActiveContentSourceKind.video ? "视频" : "资讯"})',
                buttonLabel: src.displayName,
              ),
          ]
        : const [
            SettingsChoiceOption(value: '', label: '暂无已启用数据源'),
          ];

    return SettingsPageScaffold(
      title: '插件与数据源',
      sectionSpacing: tokens.xl,
      actions: [
        if (externalUnlocked)
          ZakoIconButton(
            tooltip: '安装插件',
            icon: icons.add,
            iconSize: tokens.iconMd,
            onPressed: (_busy || _pickingPlugins)
                ? null
                : () => unawaited(_openInstallPluginMenu()),
          ),
      ],
      children: [
        SettingsGroupColumn(
          title: '活跃数据源',
          children: [
            SettingsOptionSelectorTile<String>(
              title: '当前活跃数据源',
              subtitle: '按启用数据源的内容形态（资讯 / 视频）自动切换首页、收藏与历史视图',
              borderRadius: segmentedSettingsRadius(tokens, 0, 1),
              selectedValue: selectedSourceValue,
              options: sourceOptions,
              onSelected: (sourceId) {
                if (sourceId.isEmpty) return;
                notifier.setActiveSourceId(
                  sourceId,
                  cachedLines:
                      ref.read(sourceLineCacheProvider)[sourceId] ?? const [],
                );
                final picked = enabledSources
                    .where((e) => e.id == sourceId)
                    .firstOrNull;
                if (picked?.kind == ActiveContentSourceKind.video) {
                  unawaited(
                    ref.read(sourceLineLoaderProvider).ensureLinesLoaded(sourceId),
                  );
                }
              },
            ),
          ],
        ),
        if (pluginCardsCount > 0)
          SettingsGroupColumn(
            title: '已安装插件',
            children: [
              for (var i = 0; i < visibleRecords.length; i++)
                InstalledPluginCard(
                  record: visibleRecords[i],
                  borderRadius: segmentedSettingsRadius(
                    tokens,
                    i,
                    pluginCardsCount,
                  ),
                  busy: _busy,
                  onToggleEnabled: (enabled) => unawaited(
                    pluginNotifier.setEnabled(visibleRecords[i].id, enabled),
                  ),
                  onOpenDetails: () => unawaited(
                    _openPluginDetail(visibleRecords[i]),
                  ),
                ),
              if (!hasBundledNews)
                RestoreDefaultNewsCard(
                  borderRadius: segmentedSettingsRadius(
                    tokens,
                    pluginCardsCount - 1,
                    pluginCardsCount,
                  ),
                  busy: _busy,
                  onRestore: () => unawaited(_restoreDefaultNews()),
                ),
            ],
          ),
        if (challengeSources.isNotEmpty)
          SettingsGroupColumn(
            title: '数据源验证',
            children: [
              for (var i = 0; i < challengeSources.length; i++)
                Builder(
                  builder: (context) {
                    final source = challengeSources[i];
                    final hasClearance =
                        (settings.sourceCookies[source.id] ?? '').isNotEmpty;
                    return SettingsSegmentedCard(
                      borderRadius: segmentedSettingsRadius(
                        tokens,
                        i,
                        challengeSources.length,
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
                                onPressed: () =>
                                    _openSourceVerification(context, source),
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
        if (activeSource.isVideo) _buildCdnSection(context, settings, notifier),
      ],
    );
  }

  Widget _buildCdnSection(
    BuildContext context,
    AppSettingsState settings,
    AppSettingsNotifier notifier,
  ) {
    final tokens = AppTokens.of(context);
    final lineOptions = ref.watch(dynamicCdnLineOptionsProvider);
    final isFetchingLines = ref.watch(
      fetchingSourceLinesProvider.select(
        (set) => set.contains(settings.activeSourceId),
      ),
    );
    final preferredNode = settings.preferredNodeForSource(
      settings.activeSourceId,
    );

    return SettingsGroupColumn(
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
    );
  }
}
