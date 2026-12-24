import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_controls.dart';
import 'plugin_install_review_dialog.dart';
import 'plugin_management_cards.dart';

/// Preflight outcome status for a single file in a batch local plugin import.
enum PluginBatchPreflightStatus { ready, failed, duplicateSkipped }

/// Result of zero-execution preflight auditing for one local `.js` file.
@immutable
class PluginBatchPreflightItem {
  const PluginBatchPreflightItem.ready({
    required this.filePath,
    required this.fileName,
    required JsPluginInstallPreview this.preview,
  }) : status = PluginBatchPreflightStatus.ready,
       errorMessage = null;

  const PluginBatchPreflightItem.failed({
    required this.filePath,
    required this.fileName,
    required String this.errorMessage,
  }) : status = PluginBatchPreflightStatus.failed,
       preview = null;

  const PluginBatchPreflightItem.duplicateSkipped({
    required this.filePath,
    required this.fileName,
    required String this.errorMessage,
  }) : status = PluginBatchPreflightStatus.duplicateSkipped,
       preview = null;

  final String filePath;
  final String fileName;
  final PluginBatchPreflightStatus status;
  final JsPluginInstallPreview? preview;
  final String? errorMessage;

  bool get isSelectable =>
      status == PluginBatchPreflightStatus.ready && preview != null;
}

/// Extracts a display file name from a POSIX or Windows file path without
/// importing `dart:io`.
String extractBatchFileName(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return 'unknown.js';
  final normalized = trimmed.replaceAll('\\', '/');
  final slashIndex = normalized.lastIndexOf('/');
  if (slashIndex < 0 || slashIndex == normalized.length - 1) {
    return normalized;
  }
  return normalized.substring(slashIndex + 1);
}

/// Deduplicates multiple preflight-passed files sharing the same `manifest.id`
/// within one batch: keeps the last selected file as installable and marks
/// earlier duplicates as skipped conflicts so files never silently overwrite
/// each other within the same batch.
List<PluginBatchPreflightItem> resolveBatchPreflightDuplicates(
  List<PluginBatchPreflightItem> items,
) {
  final lastIndexById = <String, int>{};
  for (var i = 0; i < items.length; i++) {
    final preview = items[i].preview;
    if (items[i].isSelectable && preview != null) {
      lastIndexById[preview.manifest.id] = i;
    }
  }

  final resolved = <PluginBatchPreflightItem>[];
  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    final preview = item.preview;
    if (item.isSelectable && preview != null) {
      final keptIndex = lastIndexById[preview.manifest.id];
      if (keptIndex != null && keptIndex != i) {
        final keptName = items[keptIndex].fileName;
        resolved.add(
          PluginBatchPreflightItem.duplicateSkipped(
            filePath: item.filePath,
            fileName: item.fileName,
            errorMessage:
                '同批次存在重复插件 ID（${preview.manifest.id}），已保留后选文件 $keptName',
          ),
        );
        continue;
      }
    }
    resolved.add(item);
  }
  return List<PluginBatchPreflightItem>.unmodifiable(resolved);
}

/// Opens a scrollable batch zero-execution security review dialog for multiple
/// local `.js` plugin files. Returns the user-selected [JsPluginInstallPreview]
/// list on confirmation, or `null` when cancelled.
Future<List<JsPluginInstallPreview>?> showPluginBatchInstallReviewDialog({
  required BuildContext context,
  required List<PluginBatchPreflightItem> items,
  bool sfwOnlyEnabled = false,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<List<JsPluginInstallPreview>>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (_) => _PluginBatchInstallReviewDialog(
      items: items,
      sfwOnlyEnabled: sfwOnlyEnabled,
    ),
  );
}

class _PluginBatchInstallReviewDialog extends StatefulWidget {
  const _PluginBatchInstallReviewDialog({
    required this.items,
    required this.sfwOnlyEnabled,
  });

  final List<PluginBatchPreflightItem> items;
  final bool sfwOnlyEnabled;

  @override
  State<_PluginBatchInstallReviewDialog> createState() =>
      _PluginBatchInstallReviewDialogState();
}

class _PluginBatchInstallReviewDialogState
    extends State<_PluginBatchInstallReviewDialog> {
  late final Set<int> _selectedIndices = {
    for (var i = 0; i < widget.items.length; i++)
      if (widget.items[i].isSelectable) i,
  };
  final Set<int> _expandedIndices = <int>{};

  void _setSelected(int index, bool selected) {
    if (!widget.items[index].isSelectable) return;
    setState(() {
      if (selected) {
        _selectedIndices.add(index);
      } else {
        _selectedIndices.remove(index);
      }
    });
  }

  void _toggleExpanded(int index) {
    if (!widget.items[index].isSelectable) return;
    setState(() {
      if (!_expandedIndices.add(index)) {
        _expandedIndices.remove(index);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final readyCount = widget.items.where((e) => e.isSelectable).length;
    final totalCount = widget.items.length;
    final hasNsfwReady = widget.items.any(
      (e) => e.isSelectable && e.preview!.manifest.contentRating.isNsfw,
    );
    final selectedPreviews = <JsPluginInstallPreview>[
      for (var i = 0; i < widget.items.length; i++)
        if (_selectedIndices.contains(i) && widget.items[i].preview != null)
          widget.items[i].preview!,
    ];
    final hasSelectedEscalation = selectedPreviews.any(
      (p) => p.diffReport.hasPrivilegeEscalation,
    );
    final hasAnyAlert =
        readyCount == 0 ||
        widget.items.any(
          (e) =>
              e.isSelectable &&
              (e.preview!.diffReport.hasPrivilegeEscalation ||
                  e.preview!.manifest.permissions.contains(
                    JsPluginPermission.webviewChallenge,
                  )),
        );

    return ZakoDialogShell(
      icon: hasAnyAlert ? icons.warning : icons.security,
      title: '批量安装插件（可安装 $readyCount / 共 $totalCount）',
      maxWidth: tokens.dialogMaxWidth + tokens.xl,
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.sfwOnlyEnabled && hasNsfwReady) ...[
              _BatchBannerBox(
                text: '当前处于仅 SFW 模式，批次中的 NSFW 插件安装后将默认隐藏直至关闭该模式',
                color: colorScheme.onSurfaceVariant,
                borderColor: tokens.borderColor,
                backgroundColor: tokens.controlFillColor,
              ),
              SizedBox(height: tokens.sm),
            ],
            if (readyCount == 0) ...[
              _BatchBannerBox(
                text: '所选文件均未通过安全预检，请检查下方失败原因后重试',
                color: tokens.dangerColor,
                borderColor: tokens.dangerColor,
                backgroundColor: tokens.dangerColor.withValues(alpha: 0.10),
              ),
              SizedBox(height: tokens.sm),
            ],
            for (var i = 0; i < widget.items.length; i++) ...[
              if (i > 0) SizedBox(height: tokens.sm),
              _BatchPluginItemCard(
                item: widget.items[i],
                selected: _selectedIndices.contains(i),
                expanded: _expandedIndices.contains(i),
                onChanged: widget.items[i].isSelectable
                    ? (val) => _setSelected(i, val)
                    : null,
                onToggleExpand: widget.items[i].isSelectable
                    ? () => _toggleExpanded(i)
                    : null,
              ),
            ],
          ],
        ),
      ),
      actions: [
        ZakoButton(
          label: '取消操作',
          variant: ZakoButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        ZakoButton(
          label: '确认安装',
          variant: hasSelectedEscalation
              ? ZakoButtonVariant.danger
              : ZakoButtonVariant.filled,
          onPressed: selectedPreviews.isEmpty
              ? null
              : () => Navigator.of(context).pop(selectedPreviews),
        ),
      ],
    );
  }
}

class _BatchBannerBox extends StatelessWidget {
  const _BatchBannerBox({
    required this.text,
    required this.color,
    required this.borderColor,
    required this.backgroundColor,
  });

  final String text;
  final Color color;
  final Color borderColor;
  final Color backgroundColor;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    return Container(
      padding: EdgeInsets.all(tokens.sm),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
        border: Border.all(color: borderColor, width: tokens.borderWidth),
      ),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(color: color),
      ),
    );
  }
}

class _BatchPluginItemCard extends StatelessWidget {
  const _BatchPluginItemCard({
    required this.item,
    required this.selected,
    required this.expanded,
    required this.onChanged,
    required this.onToggleExpand,
  });

  final PluginBatchPreflightItem item;
  final bool selected;
  final bool expanded;
  final ValueChanged<bool>? onChanged;
  final VoidCallback? onToggleExpand;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final preview = item.preview;

    if (!item.isSelectable || preview == null) {
      final isDuplicate =
          item.status == PluginBatchPreflightStatus.duplicateSkipped;
      final badgeColor = isDuplicate
          ? colorScheme.onSurfaceVariant
          : tokens.dangerColor;
      return Container(
        padding: EdgeInsets.all(tokens.sm),
        decoration: BoxDecoration(
          color: tokens.controlFillColor,
          borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
          border: Border.all(
            color: isDuplicate
                ? tokens.borderColor
                : tokens.dangerColor.withValues(alpha: 0.45),
            width: tokens.borderWidth,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const ZakoCheckbox(value: false, onChanged: null),
            SizedBox(width: tokens.xs),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.fileName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: tokens.emphasisWeight,
                          ),
                        ),
                      ),
                      SizedBox(width: tokens.xs),
                      _CompactTag(
                        label: isDuplicate ? '同批冲突' : '预检失败',
                        color: badgeColor,
                      ),
                    ],
                  ),
                  SizedBox(height: tokens.xxs),
                  Text(
                    item.errorMessage ?? '预检未通过',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: badgeColor,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final manifest = preview.manifest;
    final diff = preview.diffReport;
    final sortedPerms = manifest.permissions.toList()
      ..sort((a, b) => a.wireValue.compareTo(b.wireValue));
    final permSummary = sortedPerms.isEmpty
        ? '无额外权限'
        : sortedPerms.map(pluginPermissionLabel).join('、');
    final versionLabel = diff.isUpdate
        ? 'v${diff.previousVersion ?? ''} -> v${diff.nextVersion}'
        : '新增 v${manifest.version}';
    final hasWebChallenge = manifest.permissions.contains(
      JsPluginPermission.webviewChallenge,
    );
    final warningText = _buildWarningText(diff, hasWebChallenge);

    return Container(
      padding: EdgeInsets.all(tokens.sm),
      decoration: BoxDecoration(
        color: tokens.controlFillColor,
        borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
        border: Border.all(
          color: diff.hasPrivilegeEscalation
              ? tokens.dangerColor.withValues(alpha: 0.65)
              : tokens.borderColor,
          width: tokens.borderWidth,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ZakoCheckbox(value: selected, onChanged: onChanged),
              SizedBox(width: tokens.xs),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onToggleExpand,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              manifest.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: tokens.headingWeight,
                              ),
                            ),
                          ),
                          SizedBox(width: tokens.xs),
                          PluginRatingBadge(rating: manifest.contentRating),
                        ],
                      ),
                      SizedBox(height: tokens.xxs),
                      Wrap(
                        spacing: tokens.xs,
                        runSpacing: tokens.xxs,
                        children: [
                          _CompactTag(
                            label: versionLabel,
                            color: diff.isUpdate
                                ? colorScheme.primary
                                : colorScheme.secondary,
                          ),
                          _CompactTag(
                            label:
                                manifest.contentType ==
                                    JsPluginContentType.video
                                ? '视频'
                                : '资讯',
                            color: colorScheme.primary,
                          ),
                        ],
                      ),
                      SizedBox(height: tokens.xxs),
                      Text(
                        '${manifest.allowedDomains.length} 个域名 · $permSummary',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (warningText != null) ...[
                        SizedBox(height: tokens.xxs),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              icons.warning,
                              size: tokens.iconXs,
                              color: tokens.dangerColor,
                            ),
                            SizedBox(width: tokens.xxs),
                            Expanded(
                              child: Text(
                                warningText,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: tokens.dangerColor,
                                  fontWeight: tokens.emphasisWeight,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (expanded) ...[
            SizedBox(height: tokens.sm),
            Divider(
              height: tokens.borderWidth,
              thickness: tokens.borderWidth,
              color: tokens.dividerColor,
            ),
            SizedBox(height: tokens.sm),
            _BatchPluginDetailPanel(
              preview: preview,
              onCollapse: onToggleExpand,
            ),
          ],
        ],
      ),
    );
  }

  String? _buildWarningText(JsPluginDiffReport diff, bool hasWebChallenge) {
    if (diff.hasPrivilegeEscalation) {
      final parts = <String>[];
      if (diff.addedDomains.isNotEmpty) {
        final domains = diff.addedDomains.toList()..sort();
        parts.add('新增域名：${domains.join('、')}');
      }
      if (diff.addedPermissions.isNotEmpty) {
        final perms = diff.addedPermissions.toList()
          ..sort((a, b) => a.wireValue.compareTo(b.wireValue));
        parts.add('新增权限：${perms.map(pluginPermissionLabel).join('、')}');
      }
      return '权限扩大（${parts.join('；')}）';
    }
    if (hasWebChallenge) {
      return '含高危权限：人机验证网页';
    }
    return null;
  }
}

class _BatchPluginDetailPanel extends StatelessWidget {
  const _BatchPluginDetailPanel({
    required this.preview,
    required this.onCollapse,
  });

  final JsPluginInstallPreview preview;
  final VoidCallback? onCollapse;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final manifest = preview.manifest;
    final diff = preview.diffReport;
    final sortedDomains = manifest.allowedDomains.toList()..sort();
    final sortedPerms = manifest.permissions.toList()
      ..sort((a, b) => a.wireValue.compareTo(b.wireValue));
    final nonCriticalWarnings = preview.auditReport.findings
        .where((f) => f.severity != JsAuditSeverity.critical)
        .toList(growable: false);
    final mutedStyle = theme.textTheme.bodySmall?.copyWith(
      color: colorScheme.onSurfaceVariant,
    );
    final labelStyle = theme.textTheme.labelSmall?.copyWith(
      color: colorScheme.onSurfaceVariant,
      fontWeight: tokens.headingWeight,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('ID: ${manifest.id}', style: mutedStyle),
        if (manifest.author.isNotEmpty) ...[
          SizedBox(height: tokens.xxs),
          Text('作者：${manifest.author}', style: mutedStyle),
        ],
        if (manifest.description.isNotEmpty) ...[
          SizedBox(height: tokens.xs),
          Text(manifest.description, style: theme.textTheme.bodySmall),
        ],
        SizedBox(height: tokens.sm),
        Text('完整性指纹 (SHA-256)', style: labelStyle),
        SizedBox(height: tokens.xxs),
        if (diff.isUpdate && diff.previousSha256 != null) ...[
          Text('旧：${diff.previousSha256}', style: mutedStyle),
          Text('新：${diff.nextSha256}', style: theme.textTheme.bodySmall),
        ] else
          Text(manifest.sha256, style: mutedStyle),
        SizedBox(height: tokens.sm),
        Text('授权访问域名 (${sortedDomains.length})', style: labelStyle),
        SizedBox(height: tokens.xxs),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: tokens.xl * 5),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final domain in sortedDomains)
                  Text('• $domain', style: theme.textTheme.bodySmall),
              ],
            ),
          ),
        ),
        SizedBox(height: tokens.sm),
        Text('申请的能力权限', style: labelStyle),
        SizedBox(height: tokens.xxs),
        if (sortedPerms.isEmpty)
          Text('未申请额外敏感权限（纯离线解析）', style: mutedStyle)
        else
          for (final perm in sortedPerms) ...[
            Text(
              '• ${pluginPermissionLabel(perm)}：${pluginPermissionDescription(perm)}',
              style: theme.textTheme.bodySmall,
            ),
          ],
        if (nonCriticalWarnings.isNotEmpty) ...[
          SizedBox(height: tokens.sm),
          Text('静态体检提示 (${nonCriticalWarnings.length})', style: labelStyle),
          SizedBox(height: tokens.xxs),
          for (final finding in nonCriticalWarnings)
            Text('• ${finding.message}', style: mutedStyle),
        ],
        SizedBox(height: tokens.sm),
        ZakoButton(
          label: '收起详情',
          variant: ZakoButtonVariant.ghost,
          foregroundColor: colorScheme.onSurfaceVariant,
          compact: true,
          expand: true,
          onPressed: onCollapse,
        ),
      ],
    );
  }
}

class _CompactTag extends StatelessWidget {
  const _CompactTag({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.compact,
        vertical: tokens.xxs / 2,
      ),
      decoration: BoxDecoration(
        color: tokens.cardColor,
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
