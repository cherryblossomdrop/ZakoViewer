import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'settings_tile_widgets.dart';

/// Stream line routing section of the data source settings page:
/// automatic speed-test routing toggle and preferred node selector.
class DatasourceCdnSection extends ConsumerWidget {
  const DatasourceCdnSection({
    super.key,
    required this.settings,
    required this.notifier,
  });

  final AppSettingsState settings;
  final AppSettingsNotifier notifier;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
