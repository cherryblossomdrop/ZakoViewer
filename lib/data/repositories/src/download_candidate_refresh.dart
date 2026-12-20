import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals;

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'download_line_backoff.dart';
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

/// Outcome returned by [refreshDownloadCandidateUrlsFromDetail].
class CandidateDetailRefreshOutcome {
  const CandidateDetailRefreshOutcome({
    this.refreshedUrls,
    this.terminalFailure,
  });

  /// Non-null when `getVideoDetail` yielded newer candidate URLs.
  final List<String>? refreshedUrls;

  /// Non-null when `getVideoDetail` hit a human challenge or plugin quarantine.
  final StreamResolveFailureSummary? terminalFailure;
}

/// Fetches `getVideoDetail` once to refresh stale download candidate URLs,
/// preserving terminal challenge/quarantine failures without swallowing them.
Future<CandidateDetailRefreshOutcome> refreshDownloadCandidateUrlsFromDetail({
  required VideoDataSource source,
  required String videoId,
  required String effectiveSourceId,
  required List<String> currentCdnUrls,
  required int candidateCount,
  required String reasonLabel,
  required CancelToken cancelToken,
  required bool Function() isStillCurrent,
  required void Function(String message) onPersistLogInfo,
  required void Function(String message) onPersistLogWarn,
  required void Function(List<String> refreshedUrls) onPersistCandidateUrls,
}) async {
  onPersistLogInfo(
    'Refreshing stale candidate lines via getVideoDetail: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'prevCandidates': candidateCount, 'prevCategory': reasonLabel})}',
  );

  VideoItem? detail;
  try {
    detail = await source.getVideoDetail(videoId, cancelToken: cancelToken);
  } on CloudflareChallengeException catch (e) {
    return CandidateDetailRefreshOutcome(
      terminalFailure: classifyStreamResolveFailure(
        candidateCount: candidateCount,
        errors: [e],
        challenge: e,
      ),
    );
  } on JsSandboxException catch (e) {
    if (isJsPluginQuarantineError(e)) {
      return CandidateDetailRefreshOutcome(
        terminalFailure: classifyStreamResolveFailure(
          candidateCount: candidateCount,
          errors: [e],
        ),
      );
    }
    if (!isRequestCancelledError(e)) {
      onPersistLogWarn(
        'Failed to refresh candidate lines via getVideoDetail: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'error': redactLogMessage(e.toString())})}',
      );
    }
    return const CandidateDetailRefreshOutcome();
  } catch (e) {
    if (!isRequestCancelledError(e)) {
      onPersistLogWarn(
        'Failed to refresh candidate lines via getVideoDetail: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'error': redactLogMessage(e.toString())})}',
      );
    }
    return const CandidateDetailRefreshOutcome();
  }
  if (!isStillCurrent()) {
    return const CandidateDetailRefreshOutcome();
  }

  final refreshedUrls = detail == null
      ? const <String>[]
      : extractVideoCandidateUrls(detail, httpOnly: true);
  if (!haveCandidateUrlsChanged(currentCdnUrls, refreshedUrls)) {
    onPersistLogInfo(
      'Candidate line refresh returned no newer URLs: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'prevCount': currentCdnUrls.length, 'nextCount': refreshedUrls.length})}',
    );
    return const CandidateDetailRefreshOutcome();
  }

  onPersistLogInfo(
    'Updated download candidate lines from detail: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'prevCount': currentCdnUrls.length, 'nextCount': refreshedUrls.length})}',
  );
  onPersistCandidateUrls(refreshedUrls);
  return CandidateDetailRefreshOutcome(refreshedUrls: refreshedUrls);
}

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
  VideoStreamLine? preferredResumeLine,
  DownloadLineBackoffTracker? backoff,
}) async {
  var activeLines = orderedLines;
  if (preferredResumeLine != null) {
    onPersistLogInfo(
      'Resolving stream (preferring lastLine=${preferredResumeLine.name} for resume): ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'lastLine': preferredResumeLine.name, 'candidates': orderedLines.length, 'quality': targetQuality, 'forceRefresh': forceRefresh})}',
    );
    if (orderedLines.length > 1) {
      final preferredOutcome = await resolveStreamLineFastWin(
        lines: [preferredResumeLine],
        resolver: resolver,
        targetQuality: targetQuality,
        forceRefresh: forceRefresh,
        durationSeconds: durationSeconds,
        cancelToken: cancelToken,
      );
      if (!isStillCurrent() || preferredOutcome.stream != null) {
        return (
          outcome: preferredOutcome,
          effectiveCdnUrls: currentCdnUrls,
          effectiveOrderedLines: orderedLines,
          candidateDetailRefreshed: alreadyRefreshed,
        );
      }
      final preferredFailure =
          preferredOutcome.failure ??
          classifyStreamResolveFailure(
            candidateCount: 1,
            errors: const [],
          );
      if (preferredFailure.category ==
              StreamResolveFailureCategory.challengeRequired ||
          preferredFailure.category ==
              StreamResolveFailureCategory.pluginQuarantined) {
        return (
          outcome: preferredOutcome,
          effectiveCdnUrls: currentCdnUrls,
          effectiveOrderedLines: orderedLines,
          candidateDetailRefreshed: alreadyRefreshed,
        );
      }
      backoff?.recordFailure(
        videoId,
        lineName: preferredResumeLine.name,
        candidateUrl: preferredResumeLine.url,
      );
      final preferredUrlKey = normalizeCandidateUrlKey(preferredResumeLine.url);
      final preferredName = preferredResumeLine.name.trim();
      final fallbackLines = [
        for (final l in orderedLines)
          if (l.name.trim() != preferredName &&
              normalizeCandidateUrlKey(l.url) != preferredUrlKey)
            l,
      ];
      onPersistLogWarn(
        'Preferred resume line failed to resolve, excluding and falling back: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'excludedLine': preferredResumeLine.name, 'remainingCandidates': fallbackLines.length, 'reason': preferredFailure.categoryLabel})}',
      );
      if (fallbackLines.isNotEmpty) {
        activeLines = fallbackLines;
      }
    }
  }

  final initialOutcome = await resolveStreamLineFastWin(
    lines: activeLines,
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
      effectiveOrderedLines: activeLines,
      candidateDetailRefreshed: alreadyRefreshed,
    );
  }
  final failure =
      initialOutcome.failure ??
      classifyStreamResolveFailure(
        candidateCount: activeLines.length,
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
      effectiveOrderedLines: activeLines,
      candidateDetailRefreshed: alreadyRefreshed,
    );
  }

  final refreshOutcome = await refreshDownloadCandidateUrlsFromDetail(
    source: source!,
    videoId: videoId,
    effectiveSourceId: effectiveSourceId,
    currentCdnUrls: currentCdnUrls,
    candidateCount: activeLines.length,
    reasonLabel: failure.categoryLabel,
    cancelToken: cancelToken,
    isStillCurrent: isStillCurrent,
    onPersistLogInfo: onPersistLogInfo,
    onPersistLogWarn: onPersistLogWarn,
    onPersistCandidateUrls: onPersistCandidateUrls,
  );
  if (refreshOutcome.terminalFailure != null) {
    return (
      outcome: FastWinResolveOutcome(failure: refreshOutcome.terminalFailure),
      effectiveCdnUrls: currentCdnUrls,
      effectiveOrderedLines: activeLines,
      candidateDetailRefreshed: true,
    );
  }
  final refreshedUrls = refreshOutcome.refreshedUrls;
  if (refreshedUrls == null) {
    return (
      outcome: initialOutcome,
      effectiveCdnUrls: currentCdnUrls,
      effectiveOrderedLines: activeLines,
      candidateDetailRefreshed: true,
    );
  }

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
