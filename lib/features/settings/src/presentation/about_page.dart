import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/config/app_settings_state.dart';
import '../../../../core/config/app_version.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import '../../../../core/platform/platform_providers.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_profile_widgets.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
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

/// About screen with 5-tap version unlock for hidden Share & DataSource settings.
class AboutPage extends ConsumerWidget {
  const AboutPage({super.key});

  void _onVersionCardTapped(BuildContext context, WidgetRef ref) {
    if (!ref.read(isAppUnlockedProvider)) return;
    final outcome = ref.read(aboutUnlockProvider.notifier).registerTap();
    switch (outcome) {
      case AboutVersionTapOutcome.alreadyUnlocked:
        ZakoToast.show(context, '隐藏功能已解锁');
      case AboutVersionTapOutcome.unlockedNow:
        ZakoToast.show(context, '已解锁隐藏分享与源站设置');
      case AboutVersionTapOutcome.counting:
        break;
    }
  }

  Future<void> _showLicenseDialog(
    BuildContext context, {
    required bool isUnlocked,
  }) async {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final visibleLicenses = isUnlocked
        ? _kLicenses
        : _kLicenses.where((l) => l.name != 'libmpv / media_kit').toList();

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
              for (var i = 0; i < visibleLicenses.length; i++) ...[
                if (i > 0) SizedBox(height: tokens.sm),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        visibleLicenses[i].name,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: tokens.headingWeight,
                        ),
                      ),
                    ),
                    SizedBox(width: tokens.sm),
                    Text(
                      visibleLicenses[i].license,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.primary,
                      ),
                    ),
                  ],
                ),
                Text(
                  visibleLicenses[i].description,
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
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isUnlocked = ref.watch(isAppUnlockedProvider);
    final bottomInset = ZakoShellInsets.bottomOf(context);

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: const ZakoPageTopBar(title: '关于应用'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.lg,
          tokens.md,
          tokens.lg,
          bottomInset + tokens.xl,
        ),
        children: [
          SettingsSegmentedCard(
            borderRadius: BorderRadius.circular(tokens.heroCardRadius),
            colorOverride: tokens.heroCardColor,
            padding: EdgeInsets.all(tokens.xl),
            onTap: () => _onVersionCardTapped(context, ref),
            child: Column(
              children: [
                Text(
                  'ZakoViewer',
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: colorScheme.primary,
                  ),
                ),
                if (!isUnlocked) ...[
                  SizedBox(height: tokens.xs),
                  Text(
                    '轻量跨平台资讯阅读客户端',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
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
          SizedBox(height: tokens.sectionGap),
          ZakoSettingsGroup(
            title: '项目信息',
            items: [
              if (isUnlocked)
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
                onTap: () => _showLicenseDialog(context, isUnlocked: isUnlocked),
              ),
            ],
          ),
          SizedBox(height: tokens.sectionGap),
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
                  exportDiagnosticLogs(context: context, ref: ref),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
