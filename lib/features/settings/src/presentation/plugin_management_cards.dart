import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_controls.dart';
import 'settings_tile_widgets.dart';

/// Compact type pill badge (`视频` / `资讯`) shared between plugin list cards
/// and the plugin detail overlay.
class PluginTypeBadge extends StatelessWidget {
  const PluginTypeBadge({
    super.key,
    required this.label,
  });

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final color = theme.colorScheme.primary;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.compact,
        vertical: tokens.xxs / 2,
      ),
      decoration: BoxDecoration(
        color: tokens.controlFillColor,
        borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
        border: Border.all(
          color: color.withValues(alpha: 0.45),
          width: tokens.borderWidth,
        ),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: tokens.emphasisWeight,
        ),
      ),
    );
  }
}

/// Read-only content rating badge (`SFW` / `NSFW`) derived strictly from the
/// plugin manifest declaration (never user-editable).
class PluginRatingBadge extends StatelessWidget {
  const PluginRatingBadge({
    super.key,
    required this.rating,
  });

  final JsPluginContentRating rating;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final isNsfw = rating.isNsfw;
    final color = isNsfw ? tokens.dangerColor : theme.colorScheme.secondary;
    final label = isNsfw ? 'NSFW' : 'SFW';
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.compact,
        vertical: tokens.xxs / 2,
      ),
      decoration: BoxDecoration(
        color: isNsfw
            ? tokens.dangerColor.withValues(alpha: 0.10)
            : tokens.controlFillColor,
        borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
        border: Border.all(
          color: color.withValues(alpha: 0.45),
          width: tokens.borderWidth,
        ),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: tokens.emphasisWeight,
        ),
      ),
    );
  }
}

/// Slimmed-down installed JS plugin card displaying only:
/// 1) plugin name + single content-type badge,
/// 2) one-line summary (`v<version> · <N> 个域名`),
/// 3) right-side enable switch + lightweight `⋮` detail trigger.
class InstalledPluginCard extends StatelessWidget {
  const InstalledPluginCard({
    super.key,
    required this.record,
    required this.borderRadius,
    required this.busy,
    required this.onToggleEnabled,
    required this.onOpenDetails,
  });

  final JsPluginRecord record;
  final BorderRadius borderRadius;
  final bool busy;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onOpenDetails;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final manifest = record.manifest;
    final typeLabel = manifest.contentType == JsPluginContentType.video
        ? '视频'
        : '资讯';
    final summary = record.quarantined
        ? 'v${manifest.version} · ${manifest.allowedDomains.length} 个域名 · 已熔断'
        : 'v${manifest.version} · ${manifest.allowedDomains.length} 个域名';

    return SettingsSegmentedCard(
      borderRadius: borderRadius,
      onTap: onOpenDetails,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        manifest.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontWeight: tokens.emphasisWeight,
                        ),
                      ),
                    ),
                    SizedBox(width: tokens.xs),
                    PluginTypeBadge(label: typeLabel),
                    SizedBox(width: tokens.xxs),
                    PluginRatingBadge(rating: manifest.contentRating),
                  ],
                ),
                SizedBox(height: tokens.xxs),
                Text(
                  summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: tokens.sm),
          ZakoSwitch(
            value: record.enabled && !record.quarantined,
            onChanged: (!busy && !record.quarantined) ? onToggleEnabled : null,
          ),
          SizedBox(width: tokens.xxs),
          ZakoIconButton(
            tooltip: '插件详情',
            icon: icons.moreVert,
            iconSize: tokens.iconSm,
            onPressed: onOpenDetails,
          ),
        ],
      ),
    );
  }
}

/// Action card restoring the bundled default MSN news plugin when uninstalled.
class RestoreDefaultNewsCard extends StatelessWidget {
  const RestoreDefaultNewsCard({
    super.key,
    required this.borderRadius,
    required this.busy,
    required this.onRestore,
  });

  final BorderRadius borderRadius;
  final bool busy;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return SettingsSegmentedCard(
      borderRadius: borderRadius,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '默认资讯插件已卸载',
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: tokens.emphasisWeight,
                  ),
                ),
                SizedBox(height: tokens.xxs),
                Text(
                  '可随时一键恢复内置的默认 MSN 资讯插件',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: tokens.md),
          ZakoButton(
            label: '恢复默认资讯',
            icon: icons.restore,
            variant: ZakoButtonVariant.tonal,
            compact: true,
            onPressed: busy ? null : onRestore,
          ),
        ],
      ),
    );
  }
}
