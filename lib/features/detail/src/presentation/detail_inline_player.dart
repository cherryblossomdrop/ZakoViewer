import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../player/player_api.dart';
import '../application/video_detail_notifier.dart';

/// 16:9 inline player viewport for [VideoDetailPage] backed by [videoDetailSessionProvider].
class DetailInlinePlayerSection extends ConsumerWidget {
  const DetailInlinePlayerSection({
    super.key,
    required this.video,
    this.sessionVideoId,
  });

  final VideoItem video;
  final String? sessionVideoId;

  String get _sessionId {
    final trimmed = sessionVideoId?.trim() ?? '';
    return trimmed.isNotEmpty ? trimmed : video.id;
  }

  void _handleBack(BuildContext context) {
    context.canPop() ? context.pop() : context.go('/home');
  }

  Future<void> _openFullscreenPlayer(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final sid = _sessionId;
    final notifier = ref.read(videoDetailSessionProvider(sid).notifier);
    final session = ref.read(videoDetailSessionProvider(sid));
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
      path: '/player/$sid',
      queryParameters: queryParams,
    ).toString();
    final returned = await context.push<Object?>(target);
    if (!context.mounted) return;
    if (returned is PlayerFullscreenReturnPayload &&
        returned.videoId != null &&
        returned.videoId != sid &&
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
    final sid = _sessionId;
    final related = ref.read(relatedVideosProvider(sid));
    final completed = ref.read(completedDownloadsProvider);
    ref.read(playbackQueueProvider.notifier).activateRelatedFallbackIfNeeded(
      sid,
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
  ) {
    final sid = _sessionId;
    final notifier = ref.read(videoDetailSessionProvider(sid).notifier);
    return executeSharedPlayerMoreAction(
      context: context,
      ref: ref,
      action: action,
      videoId: sid,
      video: video,
      isLocalPlayback: session.isLocalPlayback,
      currentSelectedCdnNode: session.selectedCdnNode ?? session.activeNodeLabel,
      onSelectCdnNode: notifier.selectCdnNode,
      availableQualities: session.availableQualities,
      selectedQualityId: session.selectedQualityId,
      onSelectQuality: notifier.selectQuality,
      onCancelAutoHide: notifier.cancelOverlayAutoHide,
      onScheduleAutoHide: notifier.scheduleOverlayAutoHide,
      onBeforeExternalLaunch: notifier.pauseForFullscreen,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sid = _sessionId;
    final neighbors = ref.watch(playbackNeighborsProvider(sid));
    final session = ref.watch(videoDetailSessionProvider(sid));
    final notifier = ref.read(videoDetailSessionProvider(sid).notifier);

    return AspectRatio(
      aspectRatio: 16.0 / 9.0,
      child: ZakoPlayerStage(
        isFullscreen: false,
        useSafeArea: false,
        autofocus: false,
        data: ZakoPlayerStageData(
          videoId: sid,
          video: video,
          title: video.title,
          isLocalPlayback: session.isLocalPlayback,
          activeNodeLabel: session.activeNodeLabel,
          videoController: notifier.videoController,
          isPlaying: session.isPlaying,
          isBuffering: session.isBuffering,
          isLocked: session.isLocked,
          showControls: session.showOverlay,
          aspectIndex: session.aspectIndex,
          aspectLabel: session.aspectLabel,
          videoAspectRatio: session.videoAspectRatio,
          speed: session.speed,
          brightness: session.brightness,
          softwareBrightnessVeil: session.softwareBrightnessVeil,
          totalSeconds: session.totalSeconds,
          progress: session.progress,
          bufferedProgress: session.bufferedProgress,
          currentLabel: session.formattedCurrent,
          durationLabel: session.formattedDurationLabel(video.duration),
          hud: session.hud,
          isVipLocked: session.isVipLocked,
          playbackError: session.playbackError,
          availableQualities: session.availableQualities,
          selectedQualityId: session.selectedQualityId,
          bufferingSpeedBytesPerSec: session.bufferingSpeedBytesPerSec,
          playbackCompletedSeq: session.playbackCompletedSeq,
        ),
        callbacks: ZakoPlayerStageCallbacks(
          onTap: notifier.toggleOverlay,
          onDoubleTapCenter: notifier.handleDoubleTap,
          onSeekBySeconds: notifier.seekBySeconds,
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
          onPointerHover: notifier.onPointerHover,
          onToggleLock: notifier.toggleLock,
          onRetry: notifier.retryPlayback,
          onBack: () => _handleBack(context),
          onCycleAspectRatio: notifier.cycleAspectRatio,
          onBeginScrub: notifier.beginScrub,
          onCommitScrub: notifier.commitScrub,
          onSelectSpeed: notifier.setSpeed,
          onSelectQuality: notifier.selectQuality,
          onSelectPlaylistEntry: (entry) {
            if (entry.id == sid || entry.id == video.id) return;
            final completed = ref.read(completedDownloadsProvider);
            _switchToNeighbor(
              context,
              ref,
              PlaybackQueueItem(
                videoId: entry.id,
                localPath: completed[entry.id]?.savePath ?? '',
              ),
            );
          },
          onToggleFullscreen: () => _openFullscreenPlayer(context, ref),
          onMoreAction: (action) =>
              _handleMoreAction(context, ref, session, action),
          onCancelAutoHide: notifier.cancelOverlayAutoHide,
          onScheduleAutoHide: notifier.scheduleOverlayAutoHide,
          onSkipPrevious: neighbors.previous == null
              ? null
              : () => _switchToNeighbor(context, ref, neighbors.previous!),
          onSkipNext: neighbors.next == null
              ? null
              : () => _switchToNeighbor(context, ref, neighbors.next!),
        ),
      ),
    );
  }
}
