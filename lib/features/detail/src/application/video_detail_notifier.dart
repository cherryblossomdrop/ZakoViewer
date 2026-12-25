import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import '../../../../core/player/player_api.dart' show hasPlayablePlayerStreams;
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

/// Immutable detail-page metadata & UI state (decoupled from player kernel).
@immutable
class VideoDetailState {
  const VideoDetailState({
    required this.videoId,
    this.isLoadingDetail = false,
    this.detailError,
    this.resolvedVideo,
    this.offlineNotice,
    this.offlineChallenge,
    this.hasOfflineRemoteFailure = false,
    this.areCommentsExpanded = false,
  });

  final String videoId;
  final bool isLoadingDetail;
  final String? detailError;
  final VideoItem? resolvedVideo;
  final String? offlineNotice;

  /// Pending human-verification challenge behind [offlineNotice], if any.
  final CloudflareChallengeException? offlineChallenge;

  /// Whether [offlineNotice] reports a failed remote refresh (vs. plain
  /// offline display), so the banner can offer an explicit retry action.
  final bool hasOfflineRemoteFailure;
  final bool areCommentsExpanded;

  VideoDetailState copyWith({
    bool? isLoadingDetail,
    String? detailError,
    bool clearDetailError = false,
    VideoItem? resolvedVideo,
    bool clearResolvedVideo = false,
    String? offlineNotice,
    bool clearOfflineNotice = false,
    CloudflareChallengeException? offlineChallenge,
    bool clearOfflineChallenge = false,
    bool? hasOfflineRemoteFailure,
    bool? areCommentsExpanded,
  }) {
    return VideoDetailState(
      videoId: videoId,
      isLoadingDetail: isLoadingDetail ?? this.isLoadingDetail,
      detailError: clearDetailError ? null : (detailError ?? this.detailError),
      resolvedVideo: clearResolvedVideo ? null : (resolvedVideo ?? this.resolvedVideo),
      offlineNotice: clearOfflineNotice ? null : (offlineNotice ?? this.offlineNotice),
      offlineChallenge:
          clearOfflineChallenge ? null : (offlineChallenge ?? this.offlineChallenge),
      hasOfflineRemoteFailure:
          hasOfflineRemoteFailure ?? this.hasOfflineRemoteFailure,
      areCommentsExpanded: areCommentsExpanded ?? this.areCommentsExpanded,
    );
  }
}

/// Pure detail-page state machine owning remote metadata refresh, offline
/// local-download metadata fallback, and comment section expansion state.
///
/// All playback kernel, timeline, gesture, and audio-exclusion state lives in
/// `playerSessionProvider`.
class VideoDetailNotifier extends Notifier<VideoDetailState> {
  VideoDetailNotifier(this.videoId);

  static const String _tag = 'VideoDetail';

  final String videoId;
  RequestCancelToken? _detailCancelToken;
  Future<void>? _inFlightDetail;
  VideoItem? _activeVideo;
  int _detailRequestSeq = 0;
  bool _isDisposed = false;

  void _log(ZakoLogLevel level, String message) => Future.microtask(() {
    if (ref.mounted) {
      ref.read(logsProvider.notifier).appendLog(level.label, _tag, message);
    }
  });

  DownloadTask? _findValidLocalDownloadTask([String? altId, VideoItem? video]) {
    final aliasIndex = ref.read(videoIdAliasIndexProvider);
    final tasks = ref.read(downloadsStoreProvider).tasks;
    final sourceId = video?.sourceId ?? _activeVideo?.sourceId ?? '';
    final targetVideo = video ?? _activeVideo;
    final candidates = <String>{
      videoId,
      if (altId != null && altId.trim().isNotEmpty) altId,
      if (targetVideo != null)
        ...discoverOfflineAliasIdsForVideo(
          video: targetVideo,
          downloadTasks: tasks,
        ),
    };
    final task = findMatchingDownloadTask(
      tasks,
      candidates,
      aliasIndex: aliasIndex,
      sourceId: sourceId,
    );
    return hasValidCompletedDownloadFile(task) ? task : null;
  }

  @override
  VideoDetailState build() {
    _isDisposed = false;
    _detailRequestSeq = 0;
    ref.onDispose(_cleanup);

    final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
    final catalogVideo = ref.read(videosByIdProvider)[videoId];
    final localTask = _findValidLocalDownloadTask(catalogVideo?.id, catalogVideo);
    if (catalogVideo != null) {
      _log(
        ZakoLogLevel.info,
        'hit=cache: ${formatLogFields({'videoId': videoId, 'canonicalId': catalogVideo.id})}',
      );
    } else if (localTask != null) {
      _log(
        ZakoLogLevel.info,
        'hit=offline_download_fallback: ${formatLogFields({'videoId': videoId, 'taskId': localTask.videoId})}',
      );
    }
    final existing = catalogVideo ??
        (localTask != null
            ? buildVideoItemFromDownloadTask(localTask)
            : resolveVideoForWatchHistory(ref, videoId));
    if (sfwOnly && (existing?.isNsfw ?? false)) {
      _activeVideo = null;
      return VideoDetailState(
        videoId: videoId,
        detailError: '当前已开启仅 SFW 模式，该内容已隐藏',
      );
    }
    _activeVideo = existing;

    final liveMode = ref.watch(liveNetworkModeProvider);
    final dataSource = ref.read(activeDataSourceProvider);
    final hasStreams = hasPlayablePlayerStreams(existing);
    final needsRemoteDetail = liveMode &&
        dataSource != null &&
        (catalogVideo == null ||
            !hasStreams ||
            catalogVideo.sections.isEmpty);
    final initialResolvedVideo = catalogVideo ?? (localTask != null ? existing : null);
    final initialOfflineNotice =
        (catalogVideo == null && localTask != null && !needsRemoteDetail)
            ? kOfflineDownloadDetailNotice
            : null;
    if (needsRemoteDetail) {
      Future.microtask(() {
        if (!_isDisposed && ref.mounted) unawaited(refreshRemoteDetail());
      });
    }

    return VideoDetailState(
      videoId: videoId,
      isLoadingDetail: needsRemoteDetail,
      resolvedVideo: initialResolvedVideo,
      offlineNotice: initialOfflineNotice,
    );
  }

  void _cleanup() {
    _isDisposed = true;
    _detailRequestSeq++;
    _detailCancelToken?.cancel('VideoDetailNotifier disposed');
    _detailCancelToken = null;
  }

  Future<void> refreshRemoteDetail() {
    final active = _inFlightDetail;
    if (active != null) return active;
    final future = _performRefreshRemoteDetail();
    _inFlightDetail = future;
    return future.whenComplete(() {
      if (identical(_inFlightDetail, future)) _inFlightDetail = null;
    });
  }

  Future<void> _performRefreshRemoteDetail() async {
    if (_isDisposed || !ref.mounted || !ref.read(liveNetworkModeProvider)) return;
    _detailCancelToken?.cancel('superseded_detail_refresh');
    final token = _detailCancelToken = RequestCancelToken();
    final reqSeq = ++_detailRequestSeq;
    final existing = ref.read(videosByIdProvider)[videoId] ?? state.resolvedVideo;
    state = state.copyWith(isLoadingDetail: true, clearDetailError: true);
    final res = await fetchAndCacheRemoteVideoDetail(
      ref: ref,
      videoId: videoId,
      hasExistingVideo: existing != null,
      cancelToken: token,
    );
    if (_isDisposed || !ref.mounted || token.isCancelled || reqSeq != _detailRequestSeq) {
      return;
    }
    final normalized = res.video;
    if (normalized == null) {
      final localTask = _findValidLocalDownloadTask(_activeVideo?.id, _activeVideo);
      if (localTask != null) {
        final fallback = _activeVideo = buildVideoItemFromDownloadTask(
          localTask,
          fallbackSourceId: ref.read(settingsProvider).activeSourceId,
        );
        _log(
          ZakoLogLevel.warn,
          'hit=offline_download_fallback: ${formatLogFields({'videoId': videoId, 'canonicalId': fallback.id, 'reason': res.errorCategory ?? res.errorMessage ?? 'remote_unavailable'})}',
        );
        state = state.copyWith(
          isLoadingDetail: false,
          clearDetailError: true,
          resolvedVideo: fallback,
          offlineNotice: _offlineFailureNotice(res),
          offlineChallenge: res.challenge,
          clearOfflineChallenge: res.challenge == null,
          hasOfflineRemoteFailure: true,
        );
        return;
      }
      state = state.copyWith(
        isLoadingDetail: false,
        detailError: res.errorMessage,
        clearOfflineNotice: true,
        offlineChallenge: res.challenge,
        clearOfflineChallenge: res.challenge == null,
        hasOfflineRemoteFailure: false,
      );
      return;
    }
    _activeVideo = normalized;
    state = state.copyWith(
      isLoadingDetail: false,
      clearDetailError: true,
      resolvedVideo: normalized,
      clearOfflineNotice: true,
      clearOfflineChallenge: true,
      hasOfflineRemoteFailure: false,
    );
  }

  /// Honest banner copy for a failed remote refresh with local fallback:
  /// the concrete reason first, then that only local info is shown.
  String _offlineFailureNotice(
    ({
      VideoItem? video,
      String? errorMessage,
      String? errorCategory,
      String? preferredNodeName,
      CloudflareChallengeException? challenge,
    }) res,
  ) {
    if (res.challenge != null) {
      return '站点要求人机验证，当前仅显示本地信息';
    }
    var reason = (res.errorMessage ?? '').trim();
    while (reason.endsWith('。') || reason.endsWith('；') || reason.endsWith(';')) {
      reason = reason.substring(0, reason.length - 1).trim();
    }
    if (reason.isEmpty) return '远程详情加载失败，当前仅显示本地信息';
    if (reason.contains('当前仅显示本地')) return reason;
    if (reason.length > 48) reason = '${reason.substring(0, 48)}…';
    return '$reason，当前仅显示本地信息';
  }

  void toggleCommentsExpanded() =>
      state = state.copyWith(areCommentsExpanded: !state.areCommentsExpanded);
}

final videoDetailSessionProvider = NotifierProvider.autoDispose
    .family<VideoDetailNotifier, VideoDetailState, String>(
      VideoDetailNotifier.new,
    );
