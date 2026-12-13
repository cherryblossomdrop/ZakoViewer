import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import '../../../../core/player/player_api.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_motion.dart';
import '../../../../core/theme/app_tokens.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/player_gesture_surface.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../../../player/player_api.dart';
import '../application/video_detail_notifier.dart';

/// 16:9 inline player viewport for [VideoDetailPage] backed by [videoDetailSessionProvider].
class DetailInlinePlayerSection extends ConsumerWidget {
  const DetailInlinePlayerSection({super.key, required this.video});

  final VideoItem video;

  void _handleBack(BuildContext context) {
    context.canPop() ? context.pop() : context.go('/home');
  }

  Future<void> _openFullscreenPlayer(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final notifier = ref.read(videoDetailSessionProvider(video.id).notifier);
    final session = ref.read(videoDetailSessionProvider(video.id));
    final wasPlaying = session.isPlaying;
    notifier.prepareFullscreenHandoff();
    final node = session.selectedCdnNode ?? session.activeNodeLabel;
    final queryParams = <String, String>{
      if (session.currentSeconds > 0)
        'startSec': session.currentSeconds.toStringAsFixed(2),
      if (node != null && node.isNotEmpty) 'node': node,
      'speed': session.speed.toString(),
      'aspect': session.aspectIndex.toString(),
      'playing': wasPlaying.toString(),
    };
    final target = Uri(
      path: '/player/${video.id}',
      queryParameters: queryParams,
    ).toString();
    final returned = await context.push<Object?>(target);
    if (!context.mounted) return;
    if (returned is PlayerFullscreenReturnPayload &&
        returned.videoId != null &&
        returned.videoId != video.id) {
      notifier.cancelFullscreenHandoffIfUnclaimed();
      context.pushReplacement('/video/${returned.videoId}');
      return;
    }
    notifier.syncFromFullscreen(returned);
  }

  void _switchToNeighbor(
    BuildContext context,
    WidgetRef ref,
    PlaybackQueueItem target,
  ) {
    final related = ref.read(relatedVideosProvider(video.id));
    final completed = ref.read(completedDownloadsProvider);
    ref.read(playbackQueueProvider.notifier).activateRelatedFallbackIfNeeded(
      video.id,
      related,
      completedDownloads: completed,
    );
    final nextVideo = ref.read(videosByIdProvider)[target.videoId];
    if (nextVideo != null && !ref.read(settingsProvider).incognitoMode) {
      ref.read(watchHistoryStoreProvider.notifier).recordWatch(nextVideo);
    }
    context.pushReplacement('/video/${target.videoId}');
  }

  Future<void> _handleMoreAction(
    BuildContext context,
    WidgetRef ref,
    VideoDetailSessionState session,
    String action,
  ) async {
    final notifier = ref.read(videoDetailSessionProvider(video.id).notifier);
    notifier.cancelOverlayAutoHide();
    try {
      switch (action) {
        case 'favorite':
          final folders = ref.read(favoritesStoreProvider).folders;
          final folderId = await showFolderTreeDialog(
            context: context,
            folders: folders,
            onCreateFolder: (name, parentId) async => ref
                .read(favoritesStoreProvider.notifier)
                .createFolder(name, parentId: parentId),
          );
          if (folderId != null && context.mounted) {
            ref
                .read(favoritesStoreProvider.notifier)
                .addVideoToFolder(video.id, folderId);
            ZakoToast.show(context, '已加入收藏夹');
          }
        case 'watch_later':
          ref.read(watchLaterStoreProvider.notifier).add(video);
          ZakoToast.show(context, '已加入稍后再看');
        case 'external':
          notifier.pauseForFullscreen();
          await launchExternalVideoPlayer(
            context: context,
            ref: ref,
            videoId: video.id,
            video: video,
            selectedCdnNode: session.selectedCdnNode ?? session.activeNodeLabel,
          );
        case 'cdn_speed_test':
          final lines = PlaybackSourceCoordinator.collectCandidateLines(video);
          final sourceId = resolveVideoSourceId(
            video,
            videoId: video.id,
            fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
          );
          if (lines.isEmpty) {
            ZakoToast.show(context, '当前视频暂无可测速在线线路');
          } else {
            ZakoToast.show(context, '正在测速选线...');
            final best = await ref.read(cdnProbeProvider.notifier).runSpeedTest(
              isLocalPlayback: session.isLocalPlayback,
              candidateLines: lines,
              sourceId: sourceId,
            );
            if (best != null && context.mounted) {
              notifier.selectCdnNode(best);
              ZakoToast.show(context, '已优选最快线路: $best');
            }
          }
        case 'cdn_select':
          final sourceId = resolveVideoSourceId(
            video,
            videoId: video.id,
            fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
          );
          final selected = await showCdnNodeSelectorDialog(
            context: context,
            ref: ref,
            isLocalPlayback: session.isLocalPlayback,
            candidateLines: PlaybackSourceCoordinator.collectCandidateLines(video),
            currentSelectedNode:
                session.selectedCdnNode ?? session.activeNodeLabel,
            sourceId: sourceId,
          );
          if (selected != null && context.mounted) {
            notifier.selectCdnNode(selected);
            ZakoToast.show(context, '已切换线路: $selected');
          }
        case 'engine':
          await showPlayerEngineDialog(context: context, ref: ref);
        case 'hwdec':
          await showPlayerHwDecDialog(context: context, ref: ref);
      }
    } finally {
      if (context.mounted) notifier.scheduleOverlayAutoHide();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final coverBlur = ref.watch(coverBlurEnabledProvider);
    final neighbors = ref.watch(playbackNeighborsProvider(video.id));
    final session = ref.watch(videoDetailSessionProvider(video.id));
    final notifier = ref.read(videoDetailSessionProvider(video.id).notifier);
    final videoSourceId = resolveVideoSourceId(
      video,
      videoId: video.id,
      fallbackActiveSourceId: ref.read(settingsProvider).activeSourceId,
    );
    final (defaultEngine, preferredCdnNode, hwDecMode, swipeBrightnessVolume) =
        ref.watch(
          settingsProvider.select(
            (s) => (
              s.defaultEngine,
              s.preferredNodeForSource(videoSourceId),
              s.hwDecMode,
              s.swipeBrightnessVolume,
            ),
          ),
        );
    final isCdnTesting = ref.watch(cdnProbeProvider.select((p) => p.isTesting));
    final activeNode = session.activeNodeLabel ?? preferredCdnNode;
    final sourceBadge = session.isLocalPlayback
        ? '本地缓存 · $defaultEngine'
        : '在线线路 · $activeNode · $hwDecMode';
    final moreMenuItems = buildPlayerMoreMenuItems(
      icons: icons,
      isCdnTesting: isCdnTesting,
      defaultEngine: defaultEngine,
      hwDecMode: hwDecMode,
      isLocalPlayback: session.isLocalPlayback,
    );

    final showStatusOverlay =
        session.isVipLocked || session.playbackError != null;
    final showTopBar =
        showStatusOverlay || (session.showOverlay && !session.isLocked);
    final showBottomControls =
        !showStatusOverlay && session.showOverlay && !session.isLocked;
    final opaqueBlack = tokens.badgeBgColor.withValues(alpha: 1.0);
    return AspectRatio(
      aspectRatio: 16.0 / 9.0,
      child: ColoredBox(
        color: opaqueBlack,
        child: PlayerGestureSurface(
          isLocked: session.isLocked,
          swipeBrightnessVolumeEnabled: swipeBrightnessVolume,
          autofocus: false,
          onTap: notifier.toggleOverlay,
          onDoubleTapLeft: () => notifier.seekBySeconds(-10.0),
          onDoubleTapCenter: notifier.handleDoubleTap,
          onDoubleTapRight: () => notifier.seekBySeconds(10.0),
          onMouseDoubleClick: () {
            if (!session.isLocked) {
              unawaited(_openFullscreenPlayer(context, ref));
            }
          },
          onLongPressStart: notifier.startLongPressSpeed,
          onLongPressEnd: notifier.stopLongPressSpeed,
          onVerticalDragStart: notifier.beginVerticalAdjust,
          onVerticalDragUpdate: notifier.updateVerticalAdjust,
          onHorizontalDragStart: notifier.beginHorizontalSeek,
          onHorizontalDragUpdate: notifier.updateHorizontalSeek,
          onHorizontalDragEnd: notifier.endHorizontalSeek,
          onBrightnessStep: notifier.stepBrightness,
          onVolumeStep: notifier.stepVolume,
          onTogglePlayPause: notifier.togglePlayPause,
          onSeekStepSeconds: notifier.seekBySeconds,
          onPointerHover: notifier.onPointerHover,
          videoChild: PlayerViewportCanvas(
            aspectRatio: switch (session.aspectIndex) {
              0 => session.videoAspectRatio,
              3 => 4.0 / 3.0,
              _ => 16.0 / 9.0,
            },
            fillViewport: session.aspectIndex == 1,
            brightness: session.brightness,
            isPlaying: session.isPlaying,
            videoId: video.id,
            video: video,
            isLocalPlayback: session.isLocalPlayback,
            localPath: '',
            opaqueBlack: opaqueBlack,
            softwareBrightnessVeil: session.softwareBrightnessVeil,
            videoController: notifier.videoController,
            fit: playerBoxFitForAspect(session.aspectIndex),
            isBuffering: session.isBuffering,
            coverUrl: video.coverUrl,
            coverBlurEnabled: coverBlur,
            isVipLocked: session.isVipLocked,
            vipUnlockDays: video.vipUnlockDays,
            playbackError: session.playbackError,
            onRetry: notifier.retryPlayback,
            reserveTopBarSpace: true,
            useSafeArea: false,
          ),
          hudChild: session.hud == null
              ? null
              : GestureHudOverlay(
                  key: ValueKey(session.hud!.kind),
                  kind: session.hud!.kind,
                  icon: playerHudIconFor(
                    icons,
                    session.hud!.kind,
                    session.isPlaying,
                  ),
                  label: session.hud!.label,
                  progress: session.hud!.progress,
                  topBarVisible: showTopBar,
                  useSafeArea: false,
                ),
          overlayChild: Stack(
            fit: StackFit.expand,
            children: [
              if (!showStatusOverlay)
                AnimatedOpacity(
                  opacity: session.showOverlay ? 1.0 : 0.0,
                  duration: AppMotion.fast,
                  child: IgnorePointer(
                    ignoring: !session.showOverlay,
                    child: PlayerLockOverlayButton(
                      isLocked: session.isLocked,
                      onToggleLock: notifier.toggleLock,
                    ),
                  ),
                ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: AnimatedOpacity(
                  opacity: showTopBar ? 1.0 : 0.0,
                  duration: AppMotion.fast,
                  child: IgnorePointer(
                    ignoring: !showTopBar,
                    child: PlayerTopBar(
                      title: video.title,
                      sourceBadge: sourceBadge,
                      aspectRatioLabel: session.aspectLabel,
                      isLocalPlayback: session.isLocalPlayback,
                      isFullscreen: false,
                      useSafeArea: false,
                      onBack: () => _handleBack(context),
                      onCycleAspectRatio: () => ZakoToast.show(
                        context,
                        '画面比例: ${notifier.cycleAspectRatio()}',
                      ),
                      moreMenuItems: moreMenuItems,
                      onMoreAction: (action) =>
                          _handleMoreAction(context, ref, session, action),
                      onMenuOpened: notifier.cancelOverlayAutoHide,
                      onMenuClosed: notifier.scheduleOverlayAutoHide,
                    ),
                  ),
                ),
              ),
              if (!showStatusOverlay)
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: AnimatedOpacity(
                    opacity: showBottomControls ? 1.0 : 0.0,
                    duration: AppMotion.fast,
                    child: IgnorePointer(
                      ignoring: !showBottomControls,
                      child: PlayerBottomControls(
                        progress: session.progress,
                        bufferedProgress: session.bufferedProgress,
                        isPlaying: session.isPlaying,
                        currentLabel: session.formattedCurrent,
                        durationLabel: session.formattedDurationLabel(video.duration),
                        speed: session.speed,
                        isFullscreen: false,
                        useSafeArea: false,
                        onTogglePlayPause: notifier.togglePlayPause,
                        onSeekChanged: (ratio) {
                          if (session.totalSeconds <= 0) return;
                          final sec = ratio * session.totalSeconds;
                          session.scrubSeconds == null
                              ? notifier.beginScrub(sec)
                              : notifier.updateScrub(sec);
                        },
                        onSeekEnd: (ratio) {
                          if (session.totalSeconds <= 0) return;
                          notifier.commitScrub(ratio * session.totalSeconds);
                        },
                        onOpenSpeedDialog: () async {
                          notifier.cancelOverlayAutoHide();
                          final next = await showPlaybackSpeedDialog(
                            context: context,
                            currentSpeed: session.speed,
                          );
                          if (next != null && context.mounted) {
                            notifier.setSpeed(next);
                            ZakoToast.show(context, '已切换倍速: ${next}x');
                          } else if (context.mounted) {
                            notifier.scheduleOverlayAutoHide();
                          }
                        },
                        onToggleFullscreen: () =>
                            _openFullscreenPlayer(context, ref),
                        onSkipPrevious: neighbors.previous == null
                            ? null
                            : () => _switchToNeighbor(
                                  context,
                                  ref,
                                  neighbors.previous!,
                                ),
                        onSkipNext: neighbors.next == null
                            ? null
                            : () => _switchToNeighbor(
                                  context,
                                  ref,
                                  neighbors.next!,
                                ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
