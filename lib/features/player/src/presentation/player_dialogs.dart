import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/config/app_settings_state.dart';
import '../../../../core/platform/platform_providers.dart';
import '../../../../core/player/playback_source_coordinator.dart';
import '../../../../core/player/player_kernel_adapter.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../data/models/video_models.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_select_tile.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'player_more_menu.dart';

export 'cdn_node_selector_dialog.dart';

const List<double> kPlaybackSpeedOptions = [
  0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0,
];

const List<String> kPlayerEngines = kPlayerEngineOptions;

/// Maps aspect index (`0..3`) to [BoxFit] for inline & fullscreen viewports.
BoxFit playerBoxFitForAspect(int aspectIndex) => switch (aspectIndex) {
  1 => BoxFit.cover,
  2 || 3 => BoxFit.fill,
  _ => BoxFit.contain,
};

/// Maps transient [PlayerHudKind] to the active style's [AppIconSet] glyph.
IconData playerHudIconFor(
  AppIconSet icons,
  PlayerHudKind kind,
  bool isPlaying,
) => switch (kind) {
  PlayerHudKind.play => icons.pause,
  PlayerHudKind.pause => icons.play,
  PlayerHudKind.lock => icons.lock,
  PlayerHudKind.unlock => icons.unlock,
  PlayerHudKind.seek => isPlaying ? icons.play : icons.pause,
  PlayerHudKind.brightness => icons.brightness,
  PlayerHudKind.volume => icons.volume,
  PlayerHudKind.speedBoost => icons.speed,
};

/// Resolves playable source and launches the user's preferred external player.
Future<void> launchExternalVideoPlayer({
  required BuildContext context,
  required WidgetRef ref,
  required String videoId,
  required VideoItem? video,
  String localPath = '',
  bool forceOnline = false,
  String? selectedCdnNode,
}) async {
  final resolved = await ref.read(playbackSourceCoordinatorProvider).resolve(
    videoId: videoId,
    localPath: localPath,
    forceOnline: forceOnline,
    video: video,
    useProxy: false,
    overrideCdnNode: selectedCdnNode,
  );
  if (!context.mounted) return;
  if (resolved == null) {
    ZakoToast.show(context, '当前视频暂无可播放源');
    return;
  }
  final capabilities = ref.read(platformCapabilitiesBridgeProvider);
  final players = await capabilities.queryExternalPlayers();
  final preferredName = ref.read(settingsProvider).externalPlayerName;
  final matched = players.where((p) => p.name == preferredName).firstOrNull;
  final launched = await capabilities.launchExternalPlayer(
    urlOrPath: resolved.uriOrPath,
    playerId: matched?.id,
    title: video?.title,
    headers: resolved.headers,
  );
  if (!context.mounted) return;
  ZakoToast.show(context, launched ? '已唤起外部播放器' : '未检测到可用的外部播放器');
}

/// Builds the 7-item (inline) or 8-item (fullscreen) player overflow menu.
List<PlayerMoreMenuItem> buildPlayerMoreMenuItems({
  required AppIconSet icons,
  required bool isCdnTesting,
  required String defaultEngine,
  required String hwDecMode,
  bool isLocalPlayback = false,
  bool includeVideoDetail = false,
}) => [
  PlayerMoreMenuItem(id: 'favorite', label: '加入收藏', icon: icons.addToFavorite),
  PlayerMoreMenuItem(id: 'watch_later', label: '稍后再看', icon: icons.watchLater),
  if (includeVideoDetail)
    PlayerMoreMenuItem(id: 'detail', label: '视频详情', icon: icons.videoDetail),
  PlayerMoreMenuItem(id: 'external', label: '外部播放', icon: icons.externalApp),
  if (!isLocalPlayback)
    PlayerMoreMenuItem(
      id: 'cdn_speed_test',
      label: isCdnTesting ? '正在测速' : '节点测速',
      icon: icons.speedTest,
    ),
  PlayerMoreMenuItem(id: 'cdn_select', label: '节点选择', icon: icons.cdnNode),
  PlayerMoreMenuItem(
    id: 'engine',
    label: '播放内核',
    subtitle: '当前: $defaultEngine',
    icon: icons.engine,
  ),
  PlayerMoreMenuItem(
    id: 'hwdec',
    label: '硬件解码',
    subtitle: '当前: $hwDecMode',
    icon: icons.hwDec,
  ),
];

/// Opens the playback speed selector dialog and returns the selected speed.
Future<double?> showPlaybackSpeedDialog({
  required BuildContext context,
  required double currentSpeed,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<double>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => ZakoDialogShell(
      title: '选择播放倍速',
      content: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: tokens.dialogMaxWidth * 0.9),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final speed in kPlaybackSpeedOptions)
                ZakoDialogOptionTile(
                  title: '${speed}x',
                  selected: (speed - currentSpeed).abs() < 0.05,
                  onTap: () => Navigator.of(dialogContext).pop(speed),
                ),
            ],
          ),
        ),
      ),
      actions: [
        ZakoButton(
          label: '关闭弹窗',
          variant: ZakoButtonVariant.ghost,
          onPressed: () => Navigator.of(dialogContext).pop(),
        ),
      ],
    ),
  );
}

/// Opens the player engine selector dialog (`libmpv` vs system fallback).
Future<void> showPlayerEngineDialog({
  required BuildContext context,
  required WidgetRef ref,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<void>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => Consumer(
      builder: (context, ref, _) {
        final currentEngine =
            ref.watch(settingsProvider.select((s) => s.defaultEngine));
        final currentHwDec =
            ref.watch(settingsProvider.select((s) => s.hwDecMode));
        final icons = AppIcons.of(context);
        final theme = Theme.of(context);

        return ZakoDialogShell(
          title: '播放内核设置',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'libmpv 内核支持跨端硬解与精准寻道；系统内核适合低功耗播放：',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              SizedBox(height: tokens.sm),
              for (final engine in kPlayerEngines)
                ZakoDialogOptionTile(
                  leadingIcon: icons.hwDec,
                  title: engine,
                  selected: engine == currentEngine,
                  onTap: () =>
                      ref.read(settingsProvider.notifier).setDefaultEngine(engine),
                ),
              Divider(color: tokens.borderColor),
              ZakoDialogOptionTile(
                leadingIcon: icons.settings,
                title: '硬件解码模式',
                subtitle: '当前: $currentHwDec',
                trailing: Icon(icons.chevronRight, size: tokens.iconSm),
                onTap: () {
                  Navigator.of(dialogContext).pop();
                  showPlayerHwDecDialog(context: context, ref: ref);
                },
              ),
            ],
          ),
          actions: [
            ZakoButton(
              label: '完成设置',
              variant: ZakoButtonVariant.filled,
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
          ],
        );
      },
    ),
  );
}

/// Opens the hardware decoding mode selector dialog.
Future<void> showPlayerHwDecDialog({
  required BuildContext context,
  required WidgetRef ref,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<void>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => Consumer(
      builder: (context, ref, _) {
        final currentMode =
            ref.watch(settingsProvider.select((s) => s.hwDecMode));
        final modes = ref.watch(effectiveHwDecModesProvider);
        final icons = AppIcons.of(context);
        final theme = Theme.of(context);

        return ZakoDialogShell(
          title: '硬件解码模式',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '建议开启硬件解码以降低设备发热并维持高帧率：',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              SizedBox(height: tokens.sm),
              for (final mode in modes)
                ZakoDialogOptionTile(
                  leadingIcon: icons.hwDec,
                  title: mode,
                  selected: mode == currentMode,
                  onTap: () =>
                      ref.read(settingsProvider.notifier).setHwDecMode(mode),
                ),
            ],
          ),
          actions: [
            ZakoButton(
              label: '完成设置',
              variant: ZakoButtonVariant.filled,
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
          ],
        );
      },
    ),
  );
}
