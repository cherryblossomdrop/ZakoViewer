import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals;

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'download_resolve_diagnostics.dart';
import 'download_runtime_helpers.dart';

/// Extracts trimmed, deduplicated candidate stream URLs from [video].
List<String> extractVideoCandidateUrls(
  VideoItem video, {
  bool httpOnly = false,
}) {
  final raw = video.mp4Lines.isNotEmpty
      ? video.mp4Lines
      : (video.videoLines.isNotEmpty
            ? video.videoLines
            : [for (final l in video.namedLines) l.url]);
  return _normalizeCandidateUrls(raw, httpOnly: httpOnly);
}

List<String> _normalizeCandidateUrls(
  List<String> urls, {
  bool httpOnly = false,
}) {
  final seen = <String>{};
  final normalized = <String>[];
  for (final raw in urls) {
    final url = raw.trim();
    if (url.isEmpty) continue;
    if (httpOnly && !isHttpUrl(url)) continue;
    if (seen.add(url)) normalized.add(url);
  }
  return normalized;
}

/// Returns `true` when [failure] qualifies for a single stale-line refresh
/// via `getVideoDetail` during a forced stream refresh.
bool shouldRefreshStaleCandidateLines({
  required bool forceRefresh,
  required bool alreadyRefreshed,
  required bool hasSource,
  required StreamResolveFailureSummary failure,
}) =>
    forceRefresh &&
    !alreadyRefreshed &&
    hasSource &&
    failure.category != StreamResolveFailureCategory.challengeRequired &&
    failure.category != StreamResolveFailureCategory.pluginQuarantined;

/// Returns `true` when [refreshedUrls] contains non-empty candidates that
/// differ from normalized [previousUrls].
bool haveCandidateUrlsChanged(
  List<String> previousUrls,
  List<String> refreshedUrls,
) =>
    refreshedUrls.isNotEmpty &&
    !listEquals(_normalizeCandidateUrls(previousUrls), refreshedUrls);

/// Resolves candidate lines with at most one automatic `getVideoDetail`
/// fallback refresh when `forceRefresh == true` and all stale lines fail
/// (excluding human challenges and quarantined plugins).
Future<
  ({
    FastWinResolveOutcome outcome,
    List<String> effectiveCdnUrls,
    List<VideoStreamLine> effectiveOrderedLines,
    bool candidateDetailRefreshed,
  })
>
resolveDownloadStreamWithCandidateRefresh({
  required VideoDataSource? source,
  required String videoId,
  required String effectiveSourceId,
  required List<String> currentCdnUrls,
  required List<VideoStreamLine> orderedLines,
  required String preferredNode,
  required StreamLineResolver resolver,
  required String targetQuality,
  required bool forceRefresh,
  required bool alreadyRefreshed,
  required int? durationSeconds,
  required CancelToken cancelToken,
  required bool Function() isStillCurrent,
  required void Function(String message) onPersistLogInfo,
  required void Function(String message) onPersistLogWarn,
  required void Function(List<String> refreshedUrls) onPersistCandidateUrls,
}) async {
  final initialOutcome = await resolveStreamLineFastWin(
    lines: orderedLines,
    resolver: resolver,
    targetQuality: targetQuality,
    forceRefresh: forceRefresh,
    durationSeconds: durationSeconds,
    cancelToken: cancelToken,
  );
  if (!isStillCurrent() || initialOutcome.stream != null) {
    return (
      outcome: initialOutcome,
      effectiveCdnUrls: currentCdnUrls,
      effectiveOrderedLines: orderedLines,
      candidateDetailRefreshed: alreadyRefreshed,
    );
  }
  final failure =
      initialOutcome.failure ??
      classifyStreamResolveFailure(
        candidateCount: orderedLines.length,
        errors: const [],
      );
  if (!shouldRefreshStaleCandidateLines(
    forceRefresh: forceRefresh,
    alreadyRefreshed: alreadyRefreshed,
    hasSource: source != null,
    failure: failure,
  )) {
    return (
      outcome: initialOutcome,
      effectiveCdnUrls: currentCdnUrls,
      effectiveOrderedLines: orderedLines,
      candidateDetailRefreshed: alreadyRefreshed,
    );
  }

  onPersistLogInfo(
    'Refreshing stale candidate lines via getVideoDetail: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'prevCandidates': orderedLines.length, 'prevCategory': failure.categoryLabel})}',
  );

  VideoItem? detail;
  try {
    detail = await source!.getVideoDetail(videoId, cancelToken: cancelToken);
  } on CloudflareChallengeException catch (e) {
    return (
      outcome: FastWinResolveOutcome(
        failure: classifyStreamResolveFailure(
          candidateCount: orderedLines.length,
          errors: [e],
          challenge: e,
        ),
      ),
      effectiveCdnUrls: currentCdnUrls,
      effectiveOrderedLines: orderedLines,
      candidateDetailRefreshed: true,
    );
  } on JsSandboxException catch (e) {
    if (isJsPluginQuarantineError(e)) {
      return (
        outcome: FastWinResolveOutcome(
          failure: classifyStreamResolveFailure(
            candidateCount: orderedLines.length,
            errors: [e],
          ),
        ),
        effectiveCdnUrls: currentCdnUrls,
        effectiveOrderedLines: orderedLines,
        candidateDetailRefreshed: true,
      );
    }
    if (!isRequestCancelledError(e)) {
      onPersistLogWarn(
        'Failed to refresh candidate lines via getVideoDetail: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'error': redactLogMessage(e.toString())})}',
      );
    }
    return (
      outcome: initialOutcome,
      effectiveCdnUrls: currentCdnUrls,
      effectiveOrderedLines: orderedLines,
      candidateDetailRefreshed: true,
    );
  } catch (e) {
    if (!isRequestCancelledError(e)) {
      onPersistLogWarn(
        'Failed to refresh candidate lines via getVideoDetail: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'error': redactLogMessage(e.toString())})}',
      );
    }
    return (
      outcome: initialOutcome,
      effectiveCdnUrls: currentCdnUrls,
      effectiveOrderedLines: orderedLines,
      candidateDetailRefreshed: true,
    );
  }
  if (!isStillCurrent()) {
    return (
      outcome: initialOutcome,
      effectiveCdnUrls: currentCdnUrls,
      effectiveOrderedLines: orderedLines,
      candidateDetailRefreshed: true,
    );
  }

  final refreshedUrls = detail == null
      ? const <String>[]
      : extractVideoCandidateUrls(detail, httpOnly: true);
  if (!haveCandidateUrlsChanged(currentCdnUrls, refreshedUrls)) {
    onPersistLogInfo(
      'Candidate line refresh returned no newer URLs: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'prevCount': currentCdnUrls.length, 'nextCount': refreshedUrls.length})}',
    );
    return (
      outcome: initialOutcome,
      effectiveCdnUrls: currentCdnUrls,
      effectiveOrderedLines: orderedLines,
      candidateDetailRefreshed: true,
    );
  }

  onPersistLogInfo(
    'Updated download candidate lines from detail: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'prevCount': currentCdnUrls.length, 'nextCount': refreshedUrls.length})}',
  );
  onPersistCandidateUrls(refreshedUrls);
  final nextOrderedLines = buildOrderedCandidateLines(
    refreshedUrls,
    preferredNode: preferredNode,
  );
  final retryOutcome = await resolveStreamLineFastWin(
    lines: nextOrderedLines,
    resolver: resolver,
    targetQuality: targetQuality,
    forceRefresh: forceRefresh,
    durationSeconds: durationSeconds,
    cancelToken: cancelToken,
  );
  return (
    outcome: retryOutcome,
    effectiveCdnUrls: refreshedUrls,
    effectiveOrderedLines: nextOrderedLines,
    candidateDetailRefreshed: true,
  );
}
