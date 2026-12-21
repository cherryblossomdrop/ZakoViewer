import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import '../../../../shared/widgets/app_update_dialog.dart';
import '../../../../shared/widgets/log_export_result_dialog.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_profile_widgets.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/diagnostics_and_unlock_notifier.dart';
import 'settings_tile_widgets.dart';

const String _kRepoUrl = 'https://github.com/cherryblossomdrop/ZakoViewer';

class _LicenseSpec {
  const _LicenseSpec({
    required this.name,
    required this.license,
    required this.description,
  });

  final String name;
  final String license;
  final String description;
}

const List<_LicenseSpec> _kLicenses = [
  _LicenseSpec(
    name: 'Flutter & Dart SDK',
    license: 'BSD-3-Clause',
    description: 'Cross-platform declarative UI framework',
  ),
  _LicenseSpec(
    name: 'flutter_riverpod',
    license: 'MIT',
    description: 'Unidirectional reactive state management',
  ),
  _LicenseSpec(
    name: 'go_router',
    license: 'BSD-3-Clause',
    description: 'Declarative URL-based navigation router',
  ),
  _LicenseSpec(
    name: 'fluent_ui & flutter_acrylic',
    license: 'BSD / MIT',
    description: 'WinUI 3 visuals and native Mica / Acrylic surfaces',
  ),
  _LicenseSpec(
    name: 'libmpv / media_kit',
    license: 'GPLv2 / MIT',
    description: 'Hardware-accelerated cross-platform video engine',
  ),
];

/// About screen with 5-tap version gesture to unlock external plugin import
/// and manual/opt-in startup update checking.
class AboutPage extends ConsumerStatefulWidget {
  const AboutPage({super.key});

  @override
  ConsumerState<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends ConsumerState<AboutPage> {
  bool _checkingUpdate = false;

  void _onVersionCardTapped(BuildContext context) {
    final outcome = ref.read(aboutUnlockProvider.notifier).registerTap();
    switch (outcome) {
      case AboutVersionTapOutcome.alreadyUnlocked:
        ZakoToast.show(context, '外部插件安装权限已开启');
      case AboutVersionTapOutcome.unlockedNow:
        ZakoToast.show(context, '已开启外部插件安装权限');
      case AboutVersionTapOutcome.counting:
        break;
    }
  }

  Future<void> _handleManualUpdateCheck() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final result = await ref.read(appUpdateServiceProvider).checkForUpdate(
        currentVersion: kAppVersionName,
        respectIgnored: false,
        silent: false,
      );
      if (!mounted) return;
      switch (result.status) {
        case AppUpdateCheckStatus.updateAvailable:
          final info = result.updateInfo;
          if (info == null) return;
          final action = await showAppUpdateDialog(context: context, info: info);
          if (!mounted || action == null) return;
          if (action == AppUpdateDialogAction.ignore) {
            ref
                .read(settingsProvider.notifier)
                .setIgnoredUpdateVersion(info.version);
            ZakoToast.show(context, '已忽略 v${info.version}');
          } else if (action == AppUpdateDialogAction.download) {
            final opened = await ref
                .read(platformCapabilitiesBridgeProvider)
                .openExternalUrl(info.downloadUrl);
            if (!mounted) return;
            if (!opened) {
              await Clipboard.setData(ClipboardData(text: info.downloadUrl));
              if (mounted) {
                ZakoToast.show(context, '无法打开浏览器，已复制下载链接');
              }
            }
          }
        case AppUpdateCheckStatus.upToDate:
        case AppUpdateCheckStatus.ignored:
          ZakoToast.show(context, '当前已是最新版本');
        case AppUpdateCheckStatus.error:
          ZakoToast.show(
            context,
            result.errorMessage ?? '检查更新失败，请检查网络连接后重试',
          );
      }
    } finally {
      if (mounted) {
        setState(() => _checkingUpdate = false);
      }
    }
  }

  Future<void> _showLicenseDialog(BuildContext context) async {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    await showDialog<void>(
      context: context,
      barrierColor: tokens.overlayScrimColor,
      builder: (dialogContext) => ZakoDialogShell(
        icon: icons.license,
        title: '许可声明',
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < _kLicenses.length; i++) ...[
                if (i > 0) SizedBox(height: tokens.sm),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        _kLicenses[i].name,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: tokens.headingWeight,
                        ),
                      ),
                    ),
                    SizedBox(width: tokens.sm),
                    Text(
                      _kLicenses[i].license,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.primary,
                      ),
                    ),
                  ],
                ),
                Text(
                  _kLicenses[i].description,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          ZakoButton(
            label: '我知道了',
            variant: ZakoButtonVariant.filled,
            onPressed: () => Navigator.of(dialogContext).pop(),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final autoCheckUpdate = ref.watch(
      settingsProvider.select((s) => s.autoCheckUpdateOnStartup),
    );

    return SettingsPageScaffold(
      title: '关于应用',
      children: [
        SettingsSegmentedCard(
            borderRadius: BorderRadius.circular(tokens.heroCardRadius),
            colorOverride: tokens.heroCardColor,
            padding: EdgeInsets.all(tokens.xl),
            onTap: () => _onVersionCardTapped(context),
            child: Column(
              children: [
                Text(
                  'ZakoViewer',
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: colorScheme.primary,
                  ),
                ),
                SizedBox(height: tokens.xs),
                Text(
                  '轻量跨平台插件化媒体客户端',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                SizedBox(height: tokens.sm),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: tokens.md,
                    vertical: tokens.xs,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.controlFillColor,
                    borderRadius: BorderRadius.circular(tokens.controlRadius),
                    border: Border.all(
                      color: tokens.borderColor,
                      width: tokens.borderWidth,
                    ),
                  ),
                  child: Text(
                    kAppDisplayVersion,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          SettingsGroupColumn(
            title: '版本更新',
            children: [
              SettingsSegmentedCard(
                borderRadius: segmentedSettingsRadius(tokens, 0, 2),
                onTap: _checkingUpdate ? null : _handleManualUpdateCheck,
                child: Row(
                  children: [
                    Icon(
                      icons.refresh,
                      size: tokens.iconMediumLarge,
                      color: tokens.settingsIconColor,
                    ),
                    SizedBox(width: tokens.lg),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '检查更新',
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontWeight: tokens.emphasisWeight,
                            ),
                          ),
                          SizedBox(height: tokens.xxs),
                          Text(
                            '当前版本 v$kAppVersionName，点击检查 GitHub 新版本',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: tokens.sm),
                    if (_checkingUpdate)
                      Text(
                        '正在检查…',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      )
                    else
                      Icon(
                        icons.chevronRight,
                        size: tokens.iconChevron,
                        color: colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.6,
                        ),
                      ),
                  ],
                ),
              ),
              SettingsSwitchTile(
                leadingIcon: icons.autoUpdate,
                title: '自动更新',
                subtitle: '启动应用时静默检查 GitHub 新版本',
                value: autoCheckUpdate,
                borderRadius: segmentedSettingsRadius(tokens, 1, 2),
                onChanged: ref
                    .read(settingsProvider.notifier)
                    .setAutoCheckUpdateOnStartup,
              ),
            ],
          ),
          ZakoSettingsGroup(
            title: '项目信息',
            items: [
              ZakoSettingsItem(
                icon: icons.codeRepo,
                title: '开源仓库',
                subtitle: '点击复制链接，长按在浏览器中打开',
                onTap: () async {
                  await Clipboard.setData(const ClipboardData(text: _kRepoUrl));
                  if (context.mounted) {
                    ZakoToast.show(context, '已复制开源仓库链接');
                  }
                },
                onLongPress: () async {
                  final bridge = ref.read(platformCapabilitiesBridgeProvider);
                  final opened = await bridge.openExternalUrl(_kRepoUrl);
                  if (!context.mounted) return;
                  if (opened) {
                    ZakoToast.show(context, '正在浏览器中打开开源仓库');
                  } else {
                    await Clipboard.setData(const ClipboardData(text: _kRepoUrl));
                    if (context.mounted) {
                      ZakoToast.show(context, '无法打开浏览器，已复制开源仓库链接');
                    }
                  }
                },
              ),
              ZakoSettingsItem(
                icon: icons.license,
                title: '许可声明',
                subtitle: '查看第三方开源组件许可协议',
                onTap: () => _showLicenseDialog(context),
              ),
            ],
          ),
          ZakoSettingsGroup(
            title: '诊断与排错',
            items: [
              ZakoSettingsItem(
                icon: icons.log,
                title: '运行日志',
                subtitle: '实时检索并筛选 INFO / WARN / ERROR 日志',
                onTap: () => context.push('/logs'),
              ),
              ZakoSettingsItem(
                icon: icons.exportFile,
                title: '导出日志',
                subtitle: '导出当前版本诊断日志并复制',
                onTap: () => unawaited(
                  exportDiagnosticLogsWithDialog(
                    context: context,
                    ref: ref,
                    contextSummary: buildDiagnosticContextSummary(ref),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }
}
