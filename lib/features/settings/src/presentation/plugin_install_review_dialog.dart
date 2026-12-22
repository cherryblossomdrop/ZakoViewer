import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_text_field.dart';
import 'plugin_management_cards.dart';

/// Human-readable Chinese label for a [JsPluginPermission].
String pluginPermissionLabel(JsPluginPermission permission) =>
    switch (permission) {
      JsPluginPermission.network => '网络访问',
      JsPluginPermission.webviewChallenge => '人机验证网页',
      JsPluginPermission.kvStorage => '本地隔离存储',
    };

/// Clear security explanation shown to users before authorizing [permission].
String pluginPermissionDescription(JsPluginPermission permission) =>
    switch (permission) {
      JsPluginPermission.network => '仅允许向声明的授权域名发起受限网络请求',
      JsPluginPermission.webviewChallenge => '允许在站点拦截时唤起内置网页完成验证',
      JsPluginPermission.kvStorage => '允许在 256 KiB 插件专属隔离空间读写键值数据',
    };

/// Opens a zero-execution permission and update diff review dialog before
/// committing [preview] to disk or running QuickJS-NG.
Future<bool> showPluginInstallReviewDialog({
  required BuildContext context,
  required JsPluginInstallPreview preview,
  bool sfwOnlyEnabled = false,
}) async {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final manifest = preview.manifest;
  final diff = preview.diffReport;
  final nonCriticalWarnings = preview.auditReport.findings
      .where((f) => f.severity != JsAuditSeverity.critical)
      .toList(growable: false);

  final confirmed = await showDialog<bool>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      final colorScheme = theme.colorScheme;
      final sortedDomains = manifest.allowedDomains.toList()..sort();
      final sortedPerms = manifest.permissions.toList()
        ..sort((a, b) => a.wireValue.compareTo(b.wireValue));
      final addedDomains = diff.addedDomains.toList()..sort();
      final addedPerms = diff.addedPermissions.toList()
        ..sort((a, b) => a.wireValue.compareTo(b.wireValue));

      return ZakoDialogShell(
        icon: diff.hasPrivilegeEscalation ? icons.warning : icons.security,
        title: diff.isUpdate ? '插件更新审查' : '插件权限审查',
        maxWidth: tokens.dialogMaxWidth + tokens.xl,
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ReviewInfoBox(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          manifest.name,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: tokens.headingWeight,
                          ),
                        ),
                      ),
                      SizedBox(width: tokens.sm),
                      _TypePill(
                        label: manifest.contentType == JsPluginContentType.video
                            ? '视频插件'
                            : '资讯插件',
                      ),
                      SizedBox(width: tokens.xxs),
                      PluginRatingBadge(rating: manifest.contentRating),
                    ],
                  ),
                  SizedBox(height: tokens.xs),
                  Text(
                    diff.isUpdate
                        ? 'ID: ${manifest.id} · 版本 ${diff.previousVersion ?? ''} -> ${diff.nextVersion}'
                        : 'ID: ${manifest.id} · 版本 v${manifest.version}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (manifest.author.isNotEmpty) ...[
                    SizedBox(height: tokens.xxs),
                    Text(
                      '作者：${manifest.author}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (manifest.description.isNotEmpty) ...[
                    SizedBox(height: tokens.xs),
                    Text(
                      manifest.description,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
              if (sfwOnlyEnabled && manifest.contentRating.isNsfw) ...[
                SizedBox(height: tokens.md),
                _ReviewInfoBox(
                  children: [
                    Text(
                      '当前处于仅 SFW 模式，安装后将默认隐藏直至关闭该模式',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
              if (diff.isUpdate && diff.hasPrivilegeEscalation) ...[
                SizedBox(height: tokens.md),
                _PrivilegeEscalationBanner(
                  addedDomains: addedDomains,
                  addedPermissions: addedPerms,
                ),
              ],
              SizedBox(height: tokens.md),
              _ReviewSectionLabel(label: '完整性指纹 (SHA-256)'),
              SizedBox(height: tokens.xs),
              _ReviewInfoBox(
                children: [
                  if (diff.isUpdate && diff.previousSha256 != null) ...[
                    Text(
                      '旧 SHA-256: ${diff.previousSha256}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    SizedBox(height: tokens.xxs),
                    Text(
                      '新 SHA-256: ${diff.nextSha256}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ] else
                    Text(
                      manifest.sha256,
                      style: theme.textTheme.bodySmall,
                    ),
                ],
              ),
              SizedBox(height: tokens.md),
              _ReviewSectionLabel(
                label: '授权访问域名 (${sortedDomains.length})',
              ),
              SizedBox(height: tokens.xs),
              _ReviewInfoBox(
                children: [
                  for (var i = 0; i < sortedDomains.length; i++) ...[
                    if (i > 0) SizedBox(height: tokens.xxs),
                    Text(
                      '• ${sortedDomains[i]}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
              SizedBox(height: tokens.md),
              _ReviewSectionLabel(label: '申请的能力权限'),
              SizedBox(height: tokens.xs),
              _ReviewInfoBox(
                children: sortedPerms.isEmpty
                    ? [
                        Text(
                          '未申请额外敏感权限（纯离线解析）',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ]
                    : [
                        for (var i = 0; i < sortedPerms.length; i++) ...[
                          if (i > 0) SizedBox(height: tokens.xs),
                          Text(
                            '• ${pluginPermissionLabel(sortedPerms[i])}',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: tokens.emphasisWeight,
                            ),
                          ),
                          Text(
                            pluginPermissionDescription(sortedPerms[i]),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
              ),
              if (nonCriticalWarnings.isNotEmpty) ...[
                SizedBox(height: tokens.md),
                _ReviewSectionLabel(
                  label: '静态体检提示 (${nonCriticalWarnings.length})',
                ),
                SizedBox(height: tokens.xs),
                _ReviewInfoBox(
                  children: [
                    for (var i = 0; i < nonCriticalWarnings.length; i++) ...[
                      if (i > 0) SizedBox(height: tokens.xxs),
                      Text(
                        '• ${nonCriticalWarnings[i].message}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
        actions: [
          ZakoButton(
            label: diff.isUpdate ? '取消更新' : '取消安装',
            variant: ZakoButtonVariant.ghost,
            onPressed: () => Navigator.of(dialogContext).pop(false),
          ),
          ZakoButton(
            label: diff.isUpdate ? '确认更新' : '确认安装',
            variant: diff.hasPrivilegeEscalation
                ? ZakoButtonVariant.danger
                : ZakoButtonVariant.filled,
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      );
    },
  );
  return confirmed ?? false;
}

/// Prompts for an HTTPS URL to fetch and audit an external JS plugin.
Future<String?> showPluginUrlInputDialog({required BuildContext context}) {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final controller = TextEditingController();
  String? errorText;

  return showDialog<String>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => StatefulBuilder(
      builder: (_, setState) {
        void submit() {
          final raw = controller.text.trim();
          final uri = Uri.tryParse(raw);
          if (raw.isEmpty ||
              uri == null ||
              uri.scheme.toLowerCase() != 'https' ||
              uri.host.isEmpty) {
            setState(() => errorText = '请输入有效的 https:// 插件脚本链接');
            return;
          }
          Navigator.of(dialogContext).pop(raw);
        }

        return ZakoDialogShell(
          icon: icons.globe,
          title: '从链接安装插件',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ZakoTextField(
                controller: controller,
                autofocus: true,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.done,
                labelText: '插件脚本链接',
                hintText: 'https://example.com/plugin.js',
                helperText: '仅支持 HTTPS 链接；下载后先做零执行安全审查再由您确认安装',
                errorText: errorText,
                onChanged: (_) {
                  if (errorText != null) setState(() => errorText = null);
                },
                onSubmitted: (_) => submit(),
              ),
            ],
          ),
          actions: [
            ZakoButton(
              label: '取消操作',
              variant: ZakoButtonVariant.ghost,
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
            ZakoButton(
              label: '拉取审查',
              variant: ZakoButtonVariant.filled,
              onPressed: submit,
            ),
          ],
        );
      },
    ),
  ).whenComplete(controller.dispose);
}

class _ReviewSectionLabel extends StatelessWidget {
  const _ReviewSectionLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      label,
      style: theme.textTheme.labelLarge?.copyWith(
        fontWeight: AppTokens.of(context).headingWeight,
      ),
    );
  }
}

class _ReviewInfoBox extends StatelessWidget {
  const _ReviewInfoBox({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    return Container(
      padding: EdgeInsets.all(tokens.md),
      decoration: BoxDecoration(
        color: tokens.controlFillColor,
        borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
        border: Border.all(
          color: tokens.borderColor,
          width: tokens.borderWidth,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

class _TypePill extends StatelessWidget {
  const _TypePill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.sm,
        vertical: tokens.xxs,
      ),
      decoration: BoxDecoration(
        color: tokens.cardColor,
        borderRadius: BorderRadius.circular(tokens.controlRadius),
        border: Border.all(
          color: tokens.borderColor,
          width: tokens.borderWidth,
        ),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: tokens.emphasisWeight,
        ),
      ),
    );
  }
}

class _PrivilegeEscalationBanner extends StatelessWidget {
  const _PrivilegeEscalationBanner({
    required this.addedDomains,
    required this.addedPermissions,
  });

  final List<String> addedDomains;
  final List<JsPluginPermission> addedPermissions;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);

    return Container(
      padding: EdgeInsets.all(tokens.md),
      decoration: BoxDecoration(
        color: tokens.dangerColor.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
        border: Border.all(
          color: tokens.dangerColor,
          width: tokens.borderWidth,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                icons.warning,
                size: tokens.iconSm,
                color: tokens.dangerColor,
              ),
              SizedBox(width: tokens.xs),
              Expanded(
                child: Text(
                  '检测到权限或域名升级，请谨慎确认',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: tokens.dangerColor,
                    fontWeight: tokens.headingWeight,
                  ),
                ),
              ),
            ],
          ),
          if (addedDomains.isNotEmpty) ...[
            SizedBox(height: tokens.xs),
            Text(
              '新增域名：${addedDomains.join('、')}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.dangerColor,
              ),
            ),
          ],
          if (addedPermissions.isNotEmpty) ...[
            SizedBox(height: tokens.xxs),
            Text(
              '新增权限：${addedPermissions.map(pluginPermissionLabel).join('、')}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.dangerColor,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
