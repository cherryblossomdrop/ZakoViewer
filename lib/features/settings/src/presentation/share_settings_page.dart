import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/config/app_settings_state.dart';
import '../../../../core/share/share_cipher_codec.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'settings_tile_widgets.dart';

/// Hidden SFW Chinese steganography & full-link share settings subpage.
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

    final sampleText = ShareCipherCodec.encode('55519');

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
            title: '链接分享',
            children: [
              SettingsSwitchTile(
                title: '开启长按分享复制完整链接',
                subtitle: '详情页长按（桌面端右键）暗号分享按钮时复制原始链接',
                value: settings.longPressShareEnabled,
                borderRadius: segmentedSettingsRadius(tokens, 0, 2),
                onChanged: notifier.setLongPressShareEnabled,
              ),
              SettingsSegmentedCard(
                borderRadius: segmentedSettingsRadius(tokens, 1, 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '暗号示例预览',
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
                              ZakoToast.show(context, '已复制示例分享暗号');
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
