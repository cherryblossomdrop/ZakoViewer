import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/config/app_settings_state.dart';
import '../../../core/share/share_cipher_codec.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../shared/widgets/zako_button.dart';
import '../../../shared/widgets/zako_page_topbar.dart';
import '../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../shared/widgets/zako_toast.dart';
import 'settings_tile_widgets.dart';

/// Hidden SFW Chinese steganography share protocol settings subpage.
class ShareSettingsPage extends ConsumerWidget {
  const ShareSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final bottomInset = ZakoShellInsets.bottomOf(context);

    final sampleText = ShareCipherCodec.formatShareText(
      videoId: 'ZK-2026-001',
      title: 'WinUI 3 原生 Mica 与亚克力合成体验演示',
      sfwCipherShare: settings.sfwCipherShare,
      shareIncludeTitle: settings.shareIncludeTitle,
    );

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: const ZakoPageTopBar(title: '分享设置'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.lg,
          tokens.md,
          tokens.lg,
          bottomInset + tokens.xl,
        ),
        children: [
          SettingsGroupColumn(
            title: '分享协议',
            children: [
              SettingsSwitchTile(
                title: '汉字隐写暗号分享',
                subtitle: '将视频编号编码为常见汉字短语，粘贴至搜索框自动解码',
                value: settings.sfwCipherShare,
                borderRadius: segmentedSettingsRadius(tokens, 0, 3),
                onChanged: notifier.setSfwCipherShare,
              ),
              SettingsSwitchTile(
                title: '复制时附带视频标题',
                subtitle: '分享文本首行自动附带视频标题便于辨识',
                value: settings.shareIncludeTitle,
                borderRadius: segmentedSettingsRadius(tokens, 1, 3),
                onChanged: notifier.setShareIncludeTitle,
              ),
              SettingsSegmentedCard(
                borderRadius: segmentedSettingsRadius(tokens, 2, 3),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '分享文本预览',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        ZakoButton(
                          label: '复制示例',
                          icon: icons.copy,
                          variant: ZakoButtonVariant.ghost,
                          compact: true,
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: sampleText),
                            );
                            if (context.mounted) {
                              ZakoToast.show(context, '已复制示例分享口令');
                            }
                          },
                        ),
                      ],
                    ),
                    SizedBox(height: tokens.xs),
                    Container(
                      width: double.infinity,
                      padding: EdgeInsets.all(tokens.md),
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
                        sampleText,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
