import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart' show StreamQualityOption;
import '../../../../shared/widgets/download_confirm_dialog.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_select_tile.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'cdn_node_selector_dialog.dart';
import 'player_more_menu.dart';

export 'cdn_node_selector_dialog.dart';

const List<double> kPlaybackSpeedOptions = [
  0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0,
];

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
  PlayerHudKind.quality => icons.tune,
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

/// Builds the 7-item (inline) or 8-item (fullscreen) player overflow menu,
/// optionally appending a quality selector item when the active stream offers >1 variant.
List<PlayerMoreMenuItem> buildPlayerMoreMenuItems({
  required AppIconSet icons,
  required bool isCdnTesting,
  required String defaultEngine,
  required String hwDecMode,
  bool isLocalPlayback = false,
  bool includeVideoDetail = false,
  String? activeQualityLabel,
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
  if (!isLocalPlayback && activeQualityLabel != null)
    PlayerMoreMenuItem(
      id: 'quality',
      label: '画质选择',
      subtitle: '当前: $activeQualityLabel',
      icon: icons.tune,
    ),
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

/// Executes the 7 shared overflow menu actions used by both inline & fullscreen players.
Future<void> executeSharedPlayerMoreAction({
  required BuildContext context,
  required WidgetRef ref,
  required String action,
  required String videoId,
  required VideoItem? video,
  required bool isLocalPlayback,
  required String? currentSelectedCdnNode,
  required ValueChanged<String> onSelectCdnNode,
  required VoidCallback onCancelAutoHide,
  required VoidCallback onScheduleAutoHide,
  List<StreamQualityOption> availableQualities = const [],
  String? selectedQualityId,
  ValueChanged<String>? onSelectQuality,
  String localPath = '',
  bool forceOnline = false,
  VoidCallback? onBeforeExternalLaunch,
}) async {
  onCancelAutoHide();
  try {
    switch (action) {
      case 'favorite':
        final favIds = <String>{
          if (videoId.trim().isNotEmpty) videoId.trim(),
          if (video != null && video.id.trim().isNotEmpty) video.id.trim(),
        };
        final existingFavId = ref
            .read(favoritesStoreProvider)
            .items
            .where((i) => favIds.contains(i.videoId))
            .firstOrNull
            ?.videoId;
        await pickFavoriteFolderId(
          context: context,
          folders: ref.read(favoritesStoreProvider).folders,
          onCreateFolder: (name, parentId) => ref
              .read(favoritesStoreProvider.notifier)
              .createFolder(name, parentId: parentId),
          onSelected: (folderId) => ref
              .read(favoritesStoreProvider.notifier)
              .addVideoToFolder(existingFavId ?? videoId, folderId),
          successToast: '已加入收藏夹',
        );
      case 'watch_later':
        if (video != null) {
          ref.read(watchLaterStoreProvider.notifier).add(video);
          ZakoToast.show(context, '已加入稍后再看');
        }
      case 'external':
        onBeforeExternalLaunch?.call();
        await launchExternalVideoPlayer(
          context: context,
          ref: ref,
          videoId: videoId,
          video: video,
          localPath: localPath,
          forceOnline: forceOnline,
          selectedCdnNode: currentSelectedCdnNode,
        );
      case 'cdn_speed_test':
        final lines = PlaybackSourceCoordinator.collectCandidateLines(video);
        final sourceId = resolveVideoSourceId(
          video,
          videoId: videoId,
          fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
        );
        if (lines.isEmpty) {
          ZakoToast.show(context, '当前视频暂无可测速在线线路');
        } else {
          ZakoToast.show(context, '正在测速选线...');
          final best = await ref.read(cdnProbeProvider.notifier).runSpeedTest(
            isLocalPlayback: isLocalPlayback,
            candidateLines: lines,
            sourceId: sourceId,
          );
          if (best != null && context.mounted) {
            onSelectCdnNode(best);
            ZakoToast.show(context, '已优选最快线路: $best');
          }
        }
      case 'cdn_select':
        final sourceId = resolveVideoSourceId(
          video,
          videoId: videoId,
          fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
        );
        final selected = await showCdnNodeSelectorDialog(
          context: context,
          ref: ref,
          isLocalPlayback: isLocalPlayback,
          candidateLines: PlaybackSourceCoordinator.collectCandidateLines(video),
          currentSelectedNode: currentSelectedCdnNode,
          sourceId: sourceId,
        );
        if (selected != null && context.mounted) {
          onSelectCdnNode(selected);
          ZakoToast.show(context, '已切换线路: $selected');
        }
      case 'quality':
        if (availableQualities.length > 1 && onSelectQuality != null) {
          final picked = await showStreamQualityDialog(
            context: context,
            qualities: availableQualities,
            selectedQualityId: selectedQualityId,
          );
          if (picked != null && context.mounted) {
            onSelectQuality(picked);
          }
        }
      case 'engine':
        await showPlayerEngineDialog(context: context, ref: ref);
      case 'hwdec':
        await showPlayerHwDecDialog(context: context, ref: ref);
    }
  } finally {
    if (context.mounted) onScheduleAutoHide();
  }
}

/// Prompts source-driven quality/size confirmation and enqueues [video] for offline download.
Future<void> promptAndEnqueueVideoDownload({
  required BuildContext context,
  required WidgetRef ref,
  required VideoItem video,
  ResolvedPlaybackSource? preResolvedSource,
  String? aliasVideoId,
}) async {
  final existing = findMatchingDownloadTask(
    ref.read(downloadsStoreProvider).tasks,
    [video.id, if (aliasVideoId != null && aliasVideoId.trim().isNotEmpty) aliasVideoId],
    aliasIndex: ref.read(videoIdAliasIndexProvider),
    sourceId: video.sourceId,
  );
  // A completed record whose physical file is missing is re-downloadable:
  // fall through to the confirm/enqueue flow instead of dead-ending.
  final existingFileMissing =
      existing != null &&
      existing.isCompleted &&
      !localFileExistsSync(existing.savePath.trim());
  if (existing != null && !existingFileMissing) {
    ZakoToast.show(
      context,
      existing.isCompleted ? '该视频已下载完成' : '视频正在下载队列中',
    );
    return;
  }

  final probeService = ref.read(downloadProbeServiceProvider);
  final supportsQuality = probeService.supportsQualitySelectionFor(video);
  final preQualities =
      (preResolvedSource != null && !preResolvedSource.isLocalFile)
      ? preResolvedSource.qualities
      : const <StreamQualityOption>[];
  final preUrl = (preResolvedSource != null && !preResolvedSource.isLocalFile)
      ? (preResolvedSource.selectedNode?.url ?? preResolvedSource.uriOrPath)
      : null;
  final preHeaders =
      (preResolvedSource != null && !preResolvedSource.isLocalFile)
      ? preResolvedSource.headers
      : const <String, String>{};
  final preBytes =
      (preResolvedSource != null && !preResolvedSource.isLocalFile)
      ? preResolvedSource.estimatedBytes
      : null;

  ZakoDownloadProbeSnapshot toSnapshot(DownloadProbeResult r) =>
      ZakoDownloadProbeSnapshot(
        supportsQualitySelection: r.supportsQualitySelection,
        qualities: [
          for (final q in r.qualities)
            ZakoDownloadQualityChoice(
              id: q.id,
              label: q.label,
              url: q.url,
              headers: q.headers,
              estimatedBytes: q.estimatedBytes,
              isAuto: q.isAuto,
            ),
        ],
        resolvedUrl: r.resolvedUrl,
        headers: r.headers,
        estimatedBytes: r.estimatedBytes,
      );

  ZakoDownloadProbeSnapshot? initialSnapshot;
  final preConcrete = [for (final q in preQualities) if (!q.isAuto) q];
  if ((supportsQuality && preConcrete.length > 1) ||
      (!supportsQuality && preBytes != null && preBytes > 0)) {
    initialSnapshot = toSnapshot(
      DownloadProbeResult(
        supportsQualitySelection: supportsQuality && preConcrete.length > 1,
        qualities: preQualities,
        resolvedUrl: preConcrete.firstOrNull?.url ?? preUrl,
        headers: preHeaders,
        estimatedBytes: preConcrete.firstOrNull?.estimatedBytes ?? preBytes,
      ),
    );
  }

  VideoItem? detailVideo;
  final confirmed = await showZakoDownloadConfirmDialog(
    context: context,
    videoTitle: video.title,
    supportsQualitySelection: supportsQuality,
    initialSnapshot: initialSnapshot,
    onProbe: () async {
      final probed = await probeService.probeForDownload(
        video: video,
        preResolvedQualities: preQualities,
        preResolvedUrl: preUrl,
        preResolvedHeaders: preHeaders,
        preResolvedEstimatedBytes: preBytes,
      );
      detailVideo = probed.resolvedVideo;
      return toSnapshot(probed);
    },
  );
  if (confirmed == null || !context.mounted) return;
  ref.read(downloadsStoreProvider.notifier).addDownload(
    detailVideo ?? video,
    qualityLabel: confirmed.qualityLabel,
    selectedQualityUrl: confirmed.selectedUrl,
    extraHeaders: confirmed.headers,
    estimatedBytes: confirmed.estimatedBytes,
  );
  ZakoToast.show(context, '已加入下载队列');
}

/// Opens the stream quality selector dialog and returns the selected quality ID.
Future<String?> showStreamQualityDialog({
  required BuildContext context,
  required List<StreamQualityOption> qualities,
  required String? selectedQualityId,
}) {
  final tokens = AppTokens.of(context);
  final effectiveId = selectedQualityId ?? qualities.firstOrNull?.id;
  return showDialog<String>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => ZakoDialogShell(
      title: '选择画质',
      content: ZakoDialogScrollableList(
        itemCount: qualities.length,
        itemBuilder: (context, index) {
          final quality = qualities[index];
          return ZakoDialogOptionTile(
            title: quality.label,
            subtitle: quality.isAuto
                ? '根据网络自动选择'
                : (quality.estimatedBytes != null && quality.estimatedBytes! > 0
                    ? '约 ${StorageByteFormatter.formatBytes(quality.estimatedBytes!)}'
                    : null),
            selected: quality.id == effectiveId,
            onTap: () => Navigator.of(dialogContext).pop(quality.id),
          );
        },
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
      content: ZakoDialogScrollableList(
        itemCount: kPlaybackSpeedOptions.length,
        itemBuilder: (context, index) {
          final speed = kPlaybackSpeedOptions[index];
          return ZakoDialogOptionTile(
            title: '${speed}x',
            selected: (speed - currentSpeed).abs() < 0.05,
            onTap: () => Navigator.of(dialogContext).pop(speed),
          );
        },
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
        final engines = ref.watch(effectivePlayerEnginesProvider);
        final isSystemEngine = isSystemPlayerEngine(currentEngine);
        final icons = AppIcons.of(context);
        final theme = Theme.of(context);

        return ZakoDialogShell(
          title: '播放内核设置',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                engines.length > 1
                    ? 'libmpv 内核支持跨端硬解与精准寻道；系统内核基于 Android Media3 ExoPlayer：'
                    : '当前平台仅支持 libmpv 内核，提供跨端硬解与精准寻道：',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              SizedBox(height: tokens.sm),
              Flexible(
                child: ZakoDialogScrollableList(
                  itemCount: engines.length + 1,
                  itemBuilder: (context, index) {
                    if (index < engines.length) {
                      final engine = engines[index];
                      return ZakoDialogOptionTile(
                        leadingIcon: icons.hwDec,
                        title: engine,
                        selected: engine == currentEngine,
                        onTap: () => ref
                            .read(settingsProvider.notifier)
                            .setDefaultEngine(engine),
                      );
                    }
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Divider(color: tokens.borderColor),
                        ZakoDialogOptionTile(
                          leadingIcon: icons.settings,
                          title: '硬件解码模式',
                          subtitle: isSystemEngine
                              ? '当前: $currentHwDec（仅 libmpv 生效）'
                              : '当前: $currentHwDec',
                          trailing: Icon(icons.chevronRight, size: tokens.iconSm),
                          onTap: () {
                            Navigator.of(dialogContext).pop();
                            showPlayerHwDecDialog(context: context, ref: ref);
                          },
                        ),
                      ],
                    );
                  },
                ),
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
        final currentEngine =
            ref.watch(settingsProvider.select((s) => s.defaultEngine));
        final isSystemEngine = isSystemPlayerEngine(currentEngine);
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
                isSystemEngine
                    ? '仅对 libmpv 生效（系统内核由 Android Media3 自动调度硬解）：'
                    : '建议开启硬件解码以降低设备发热并维持高帧率：',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              SizedBox(height: tokens.sm),
              Flexible(
                child: ZakoDialogScrollableList(
                  itemCount: modes.length,
                  itemBuilder: (context, index) {
                    final mode = modes[index];
                    return ZakoDialogOptionTile(
                      leadingIcon: icons.hwDec,
                      title: mode,
                      selected: mode == currentMode,
                      onTap: () =>
                          ref.read(settingsProvider.notifier).setHwDecMode(mode),
                    );
                  },
                ),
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
