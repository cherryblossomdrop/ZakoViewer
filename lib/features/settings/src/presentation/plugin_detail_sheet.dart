import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import 'plugin_install_review_dialog.dart';
import 'plugin_management_cards.dart';

/// Action returned from [showPluginDetailSheet].
enum PluginDetailAction { reload, uninstall }

/// Install method returned from [showPluginInstallMenuSheet].
enum PluginInstallMethod { local, clipboard, url }

/// Opens an adaptive overlay displaying technical details and maintenance
/// actions (`重载插件` / `卸载插件`) for an installed [record].
Future<PluginDetailAction?> showPluginDetailSheet({
  required BuildContext context,
  required JsPluginRecord record,
  required bool busy,
}) {
  return showZakoAdaptiveOverlay<PluginDetailAction>(
    context: context,
    builder: (overlayContext) => _PluginDetailContent(
      record: record,
      busy: busy,
    ),
  );
}

/// Opens a compact adaptive overlay offering equal-length install choices:
/// `本地导入` (normal), `剪贴板导入` (normal), and `链接安装` (danger warning
/// for remote code risk).
Future<PluginInstallMethod?> showPluginInstallMenuSheet({
  required BuildContext context,
}) {
  return showZakoAdaptiveOverlay<PluginInstallMethod>(
    context: context,
    builder: (overlayContext) => const _PluginInstallMenuContent(),
  );
}

class _PluginDetailContent extends StatelessWidget {
  const _PluginDetailContent({
    required this.record,
    required this.busy,
  });

  final JsPluginRecord record;
  final bool busy;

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
    final domains = manifest.allowedDomains.toList()..sort();
    final perms = manifest.permissions.toList()
      ..sort((a, b) => a.wireValue.compareTo(b.wireValue));
    final errorText = (record.lastError ?? '').trim();
    final hasAlert = record.quarantined || errorText.isNotEmpty;
    final alertMessage = errorText.isNotEmpty ? errorText : '插件连续异常，已触发熔断隔离';

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.all(tokens.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          manifest.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: tokens.headingWeight,
                          ),
                        ),
                      ),
                      SizedBox(width: tokens.xs),
                      PluginTypeBadge(label: typeLabel),
                      SizedBox(width: tokens.xxs),
                      PluginRatingBadge(rating: manifest.contentRating),
                    ],
                  ),
                ),
                ZakoIconButton(
                  tooltip: '关闭',
                  icon: icons.close,
                  iconSize: tokens.iconSm,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            if (hasAlert) ...[
              SizedBox(height: tokens.sm),
              Container(
                padding: EdgeInsets.all(tokens.sm),
                decoration: BoxDecoration(
                  color: tokens.dangerColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
                  border: Border.all(
                    color: tokens.dangerColor,
                    width: tokens.borderWidth,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      icons.warning,
                      size: tokens.iconSm,
                      color: tokens.dangerColor,
                    ),
                    SizedBox(width: tokens.xs),
                    Expanded(
                      child: Text(
                        alertMessage,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tokens.dangerColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            SizedBox(height: tokens.md),
            _DetailBox(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _DetailRow(label: '插件 ID', value: manifest.id),
                  SizedBox(height: tokens.xs),
                  _DetailRow(label: '版本号', value: 'v${manifest.version}'),
                  SizedBox(height: tokens.xs),
                  _DetailRow(
                    label: '内容分级',
                    value: manifest.contentRating.isNsfw
                        ? 'NSFW（只读）'
                        : 'SFW（只读）',
                  ),
                  SizedBox(height: tokens.xs),
                  _DetailRow(
                    label: '作者',
                    value: manifest.author.isNotEmpty ? manifest.author : '未知',
                  ),
                  if (manifest.description.isNotEmpty) ...[
                    SizedBox(height: tokens.xs),
                    _DetailRow(label: '简介', value: manifest.description),
                  ],
                  SizedBox(height: tokens.sm),
                  Text(
                    'SHA-256 指纹',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  SizedBox(height: tokens.xxs),
                  SelectableText(
                    record.sha256,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: tokens.md),
            Text(
              '声明权限',
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: tokens.emphasisWeight,
              ),
            ),
            SizedBox(height: tokens.xs),
            if (perms.isEmpty)
              Text(
                '无特殊权限',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              )
            else
              Wrap(
                spacing: tokens.xs,
                runSpacing: tokens.xs,
                children: [
                  for (final perm in perms)
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.sm,
                        vertical: tokens.xs,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.controlFillColor,
                        borderRadius: BorderRadius.circular(
                          tokens.cardInnerRadius,
                        ),
                        border: Border.all(
                          color: tokens.borderColor,
                          width: tokens.borderWidth,
                        ),
                      ),
                      child: Text(
                        pluginPermissionLabel(perm),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurface,
                          fontWeight: tokens.emphasisWeight,
                        ),
                      ),
                    ),
                ],
              ),
            SizedBox(height: tokens.md),
            Text(
              '域名白名单（${domains.length}）',
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: tokens.emphasisWeight,
              ),
            ),
            SizedBox(height: tokens.xs),
            _DetailBox(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final domain in domains)
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: tokens.xxs),
                      child: Text(
                        '• $domain',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                ],
              ),
            ),
            SizedBox(height: tokens.lg),
            Row(
              children: [
                Expanded(
                  child: ZakoButton(
                    label: '重载插件',
                    icon: icons.refresh,
                    variant: ZakoButtonVariant.tonal,
                    expand: true,
                    onPressed: (!busy && record.enabled && !record.quarantined)
                        ? () => Navigator.of(context).pop(
                            PluginDetailAction.reload,
                          )
                        : null,
                  ),
                ),
                SizedBox(width: tokens.sm),
                Expanded(
                  child: ZakoButton(
                    label: '卸载插件',
                    icon: icons.deleteFile,
                    variant: ZakoButtonVariant.danger,
                    expand: true,
                    onPressed: busy
                        ? null
                        : () => Navigator.of(context).pop(
                            PluginDetailAction.uninstall,
                          ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PluginInstallMenuContent extends StatelessWidget {
  const _PluginInstallMenuContent();

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.all(tokens.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '安装外部插件',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: tokens.headingWeight,
                    ),
                  ),
                ),
                ZakoIconButton(
                  tooltip: '关闭',
                  icon: icons.close,
                  iconSize: tokens.iconSm,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            SizedBox(height: tokens.xxs),
            Text(
              '安装或更新前会执行静态安全体检与权限审查',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            SizedBox(height: tokens.md),
            _InstallOptionTile(
              icon: icons.folderOpen,
              iconColor: colorScheme.primary,
              title: '本地导入',
              titleColor: colorScheme.onSurface,
              subtitle: '从本地设备选择 .js 插件脚本文件',
              borderColor: tokens.borderColor,
              onTap: () => Navigator.of(context).pop(PluginInstallMethod.local),
            ),
            SizedBox(height: tokens.sm),
            _InstallOptionTile(
              icon: icons.paste,
              iconColor: colorScheme.primary,
              title: '剪贴板导入',
              titleColor: colorScheme.onSurface,
              subtitle: '从剪贴板粘贴 .js 插件源码并执行安全体检',
              borderColor: tokens.borderColor,
              onTap: () =>
                  Navigator.of(context).pop(PluginInstallMethod.clipboard),
            ),
            SizedBox(height: tokens.sm),
            _InstallOptionTile(
              icon: icons.globe,
              iconColor: tokens.dangerColor,
              title: '链接安装',
              titleColor: tokens.dangerColor,
              subtitle: '从远程 HTTPS 链接拉取，存在远程代码风险',
              borderColor: tokens.dangerColor.withValues(alpha: 0.45),
              onTap: () => Navigator.of(context).pop(PluginInstallMethod.url),
            ),
          ],
        ),
      ),
    );
  }
}

class _InstallOptionTile extends StatelessWidget {
  const _InstallOptionTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.titleColor,
    required this.subtitle,
    required this.borderColor,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final Color titleColor;
  final String subtitle;
  final Color borderColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      backgroundColor: tokens.controlFillColor,
      borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
      borderColor: borderColor,
      borderWidth: tokens.borderWidth,
      shadows: const [],
      padding: EdgeInsets.symmetric(
        horizontal: tokens.md,
        vertical: tokens.md,
      ),
      onTap: onTap,
      child: Row(
        children: [
          Icon(icon, size: tokens.iconMd, color: iconColor),
          SizedBox(width: tokens.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: titleColor,
                    fontWeight: tokens.emphasisWeight,
                  ),
                ),
                SizedBox(height: tokens.xxs),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailBox extends StatelessWidget {
  const _DetailBox({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(tokens.md),
      decoration: BoxDecoration(
        color: tokens.controlFillColor,
        borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
        border: Border.all(
          color: tokens.borderColor,
          width: tokens.borderWidth,
        ),
      ),
      child: child,
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$label：',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        SizedBox(width: tokens.xxs),
        Expanded(
          child: Text(value, style: theme.textTheme.bodySmall),
        ),
      ],
    );
  }
}
