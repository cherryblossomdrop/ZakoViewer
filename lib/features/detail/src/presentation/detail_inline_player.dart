import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../player/player_api.dart';
import '../application/video_detail_notifier.dart';

/// 16:9 inline player viewport for [VideoDetailPage] backed by the shared
/// [playerSessionProvider] (same session & kernel as fullscreen `PlayerPage`).
class DetailInlinePlayerSection extends ConsumerStatefulWidget {
  const DetailInlinePlayerSection({
    super.key,
    required this.video,
    this.sessionVideoId,
  });

  final VideoItem video;
  final String? sessionVideoId;

  @override
  ConsumerState<DetailInlinePlayerSection> createState() =>
      _DetailInlinePlayerSectionState();
}

class _DetailInlinePlayerSectionState
    extends ConsumerState<DetailInlinePlayerSection> {
  PlayerSessionNotifier? _attachedNotifier;
  late PlayerSessionArgs _attachedArgs;

  String get _sessionId {
    final trimmed = widget.sessionVideoId?.trim() ?? '';
    return trimmed.isNotEmpty ? trimmed : widget.video.id;
  }

  PlayerSessionArgs get _sessionArgs => PlayerSessionArgs(videoId: _sessionId);

  @override
  void initState() {
    super.initState();
    _attachedArgs = _sessionArgs;
    _attachInlineView(_attachedArgs);
  }

  @override
  void didUpdateWidget(covariant DetailInlinePlayerSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextArgs = _sessionArgs;
    if (nextArgs != _attachedArgs) {
      _attachedNotifier?.detachView(PlayerViewHost.inline);
      _attachedNotifier = null;
      _attachedArgs = nextArgs;
      _attachInlineView(nextArgs);
    }
  }

  void _attachInlineView(PlayerSessionArgs args) {
    Future.microtask(() {
      if (!mounted || args != _attachedArgs) return;
      final notifier = ref.read(playerSessionProvider(args).notifier);
      _attachedNotifier = notifier;
      notifier.attachView(PlayerViewHost.inline);
    });
  }

  @override
  void dispose() {
    final notifier = _attachedNotifier;
    _attachedNotifier = null;
    if (notifier != null) {
      Future.microtask(() => notifier.detachView(PlayerViewHost.inline));
    }
    super.dispose();
  }

  void _handleBack(BuildContext context) {
    context.canPop() ? context.pop() : context.go('/home');
  }

  Future<void> _openFullscreenPlayer(BuildContext context) async {
    final sid = _sessionId;
    final notifier = ref.read(playerSessionProvider(_sessionArgs).notifier);
    notifier.beginFullscreenTransition();
    final returned = await context.push<Object?>('/player/$sid');
    if (!context.mounted) return;
    notifier.cancelFullscreenTransition();
    if (returned is PlayerFullscreenReturnPayload &&
        returned.videoId != null &&
        returned.videoId != sid &&
        returned.videoId != widget.video.id) {
      context.pushReplacement('/video/${returned.videoId}');
    }
  }

  void _switchToNeighbor(BuildContext context, PlaybackQueueItem target) {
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
    PlayerSessionState session,
    String action,
  ) {
    final sid = _sessionId;
    final notifier = ref.read(playerSessionProvider(_sessionArgs).notifier);
    return executeSharedPlayerMoreAction(
      context: context,
      ref: ref,
      action: action,
      videoId: sid,
      video: widget.video,
      isLocalPlayback: session.isLocalPlayback,
      currentSelectedCdnNode: session.selectedCdnNode ?? session.activeNodeLabel,
      onSelectCdnNode: notifier.selectCdnNode,
      availableQualities: session.availableQualities,
      selectedQualityId: session.selectedQualityId,
      onSelectQuality: notifier.selectQuality,
      onCancelAutoHide: notifier.cancelControlsAutoHide,
      onScheduleAutoHide: notifier.scheduleControlsAutoHide,
      onBeforeExternalLaunch: notifier.pauseForExternalLaunch,
    );
  }

  @override
  Widget build(BuildContext context) {
    final sid = _sessionId;
    final args = _sessionArgs;
    ref.listen<String?>(
      videoDetailSessionProvider(sid).select((s) => s.detailError),
      (_, next) {
        if (next != null) {
          ref.read(playerSessionProvider(args).notifier).notifyDetailError(next);
        }
      },
    );

    final neighbors = ref.watch(playbackNeighborsProvider(sid));
    final session = ref.watch(playerSessionProvider(args));
    final notifier = ref.read(playerSessionProvider(args).notifier);
    final surfaceHandle = session.activeHost == PlayerViewHost.fullscreen
        ? null
        : notifier.videoController;

    return AspectRatio(
      aspectRatio: 16.0 / 9.0,
      child: ZakoPlayerStage(
        isFullscreen: false,
        useSafeArea: false,
        autofocus: false,
        data: ZakoPlayerStageData(
          videoId: sid,
          video: widget.video,
          title: widget.video.title,
          isLocalPlayback: session.isLocalPlayback,
          activeNodeLabel: session.activeNodeLabel,
          videoController: surfaceHandle,
          isPlaying: session.isPlaying,
          isBuffering: session.isBuffering,
          isLocked: session.isLocked,
          showControls: session.showControls,
          aspectIndex: session.aspectIndex,
          aspectLabel: session.aspectLabel,
          videoAspectRatio: session.videoAspectRatio,
          speed: session.playbackSpeed,
          brightness: session.brightness,
          softwareBrightnessVeil: session.softwareBrightnessVeil,
          totalSeconds: session.totalSeconds,
          progress: session.progress,
          bufferedProgress: session.bufferedProgress,
          currentLabel: session.formattedCurrent,
          durationLabel: session.formattedDurationLabel(widget.video.duration),
          hud: session.hud,
          isVipLocked: session.isVipLocked,
          playbackError: session.playbackError,
          availableQualities: session.availableQualities,
          selectedQualityId: session.selectedQualityId,
          bufferingSpeedBytesPerSec: session.bufferingSpeedBytesPerSec,
          playbackCompletedSeq: session.playbackCompletedSeq,
        ),
        callbacks: ZakoPlayerStageCallbacks(
          onTap: notifier.toggleControls,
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
          onSelectSpeed: notifier.setPlaybackSpeed,
          onSelectQuality: notifier.selectQuality,
          onSelectPlaylistEntry: (entry) {
            if (entry.id == sid || entry.id == widget.video.id) return;
            final completed = ref.read(completedDownloadsProvider);
            _switchToNeighbor(
              context,
              PlaybackQueueItem(
                videoId: entry.id,
                localPath: completed[entry.id]?.savePath ?? '',
              ),
            );
          },
          onToggleFullscreen: () => _openFullscreenPlayer(context),
          onMoreAction: (action) => _handleMoreAction(context, session, action),
          onCancelAutoHide: notifier.cancelControlsAutoHide,
          onScheduleAutoHide: notifier.scheduleControlsAutoHide,
          onSkipPrevious: neighbors.previous == null
              ? null
              : () => _switchToNeighbor(context, neighbors.previous!),
          onSkipNext: neighbors.next == null
              ? null
              : () => _switchToNeighbor(context, neighbors.next!),
        ),
      ),
    );
  }
}
