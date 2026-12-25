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

/// Extracts trimmed, deduplicated candidate stream URLs from [video.lines].
List<String> extractVideoCandidateUrls(
  VideoItem video, {
  bool httpOnly = false,
}) {
  return _normalizeCandidateUrls(
    [for (final l in video.lines) l.url],
    httpOnly: httpOnly,
  );
}

/// Extracts deduplicated HTTP candidate lines from [video.lines], preserving
/// each line's id, name, headers, and direct flag. Lines sharing a URL but
/// carrying distinct ids are all retained: a stale persisted candidate may
/// hold the URL itself as its id, while the detail response carries the
/// encoded id a forced stream resolve requires.
List<VideoStreamLine> extractVideoCandidateLines(VideoItem video) {
  final seen = <String>{};
  final lines = <VideoStreamLine>[];
  for (final line in video.lines) {
    final url = line.url.trim();
    if (!isHttpUrl(url)) continue;
    final id = line.id.trim();
    if (!seen.add('$id\n$url')) continue;
    final name = line.name.trim();
    lines.add(
      VideoStreamLine(
        id: id,
        name: name.isEmpty ? 'STREAM ${lines.length + 1}' : name,
        url: url,
        headers: line.headers,
        isDirect: line.isDirect,
      ),
    );
  }
  return lines;
}

/// Orders adopted detail [lines] with [preferredNode] first, matching by
/// line name or URL, without dropping any line's id or headers.
List<VideoStreamLine> orderCandidateLinesByPreferredNode(
  List<VideoStreamLine> lines, {
  String preferredNode = '',
}) {
  final preferred = preferredNode.trim();
  if (preferred.isEmpty) return lines;
  return [
    for (final l in lines)
      if (l.name == preferred || l.url == preferred) l,
    for (final l in lines)
      if (l.name != preferred && l.url != preferred) l,
  ];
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
    this.refreshedLines,
    this.terminalFailure,
  });

  /// Non-null when detail lines were adopted; their deduplicated URLs.
  final List<String>? refreshedUrls;

  /// Non-null when detail lines were adopted, with ids and headers intact.
  /// Adoption is unconditional for non-empty detail lines, even when every
  /// URL matches the stale candidates, because ids/headers may have changed.
  final List<VideoStreamLine>? refreshedLines;

  /// Non-null when `getVideoDetail` hit a human challenge or plugin quarantine.
  final StreamResolveFailureSummary? terminalFailure;
}

/// Fetches `getVideoDetail` once to refresh stale download candidates,
/// preserving terminal challenge/quarantine failures without swallowing them.
/// Non-empty detail lines are adopted unconditionally (ids and headers
/// included) via [onPersistCandidateLines], even when their URLs are
/// unchanged; empty detail lines adopt nothing and fail honestly upstream.
Future<CandidateDetailRefreshOutcome> refreshDownloadCandidateUrlsFromDetail({
  required VideoDataSource source,
  required String videoId,
  required String effectiveSourceId,
  required List<String> currentCdnUrls,
  List<VideoStreamLine> currentLines = const [],
  required int candidateCount,
  required String reasonLabel,
  required CancelToken cancelToken,
  required bool Function() isStillCurrent,
  required void Function(String message) onPersistLogInfo,
  required void Function(String message) onPersistLogWarn,
  required void Function(List<VideoStreamLine> refreshedLines)
  onPersistCandidateLines,
}) async {
  onPersistLogInfo(
    'Refreshing stale candidate lines via getVideoDetail: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'prevCandidates': candidateCount, 'prevCategory': reasonLabel})}',
  );

  VideoItem? detail;
  try {
    detail = await source.getDetail(videoId, cancelToken: cancelToken);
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

  final refreshedLines = detail == null
      ? const <VideoStreamLine>[]
      : extractVideoCandidateLines(detail);
  if (refreshedLines.isEmpty) {
    onPersistLogInfo(
      'Candidate refresh adopted no lines (detail returned empty): ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'prevCount': currentCdnUrls.length, 'nextCount': 0, 'adopted': false})}',
    );
    return const CandidateDetailRefreshOutcome();
  }

  // Adopt unconditionally: URL equality must not retain stale candidates,
  // whose id may be the URL itself while detail carries the encoded id (and
  // fresh headers) a forced resolve requires. Keeping the old lines here
  // would loop forever on the same resolve failure. Log only counts and
  // change booleans, never URL or id plaintext.
  final refreshedUrls = _normalizeCandidateUrls([
    for (final l in refreshedLines) l.url,
  ]);
  final prevIds = [for (final l in currentLines) l.effectiveId];
  final nextIds = [for (final l in refreshedLines) l.effectiveId];
  onPersistLogInfo(
    'Candidate refresh adopted detail lines: ${formatLogFields({'videoId': videoId, 'sourceId': effectiveSourceId, 'prevCount': currentCdnUrls.length, 'nextCount': refreshedUrls.length, 'adopted': true, 'adoptedCount': refreshedLines.length, 'idsChanged': !listEquals(prevIds, nextIds), 'urlsChanged': haveCandidateUrlsChanged(currentCdnUrls, refreshedUrls), 'headersPresent': refreshedLines.any((l) => l.headers.isNotEmpty)})}',
  );
  onPersistCandidateLines(refreshedLines);
  return CandidateDetailRefreshOutcome(
    refreshedUrls: refreshedUrls,
    refreshedLines: refreshedLines,
  );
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
  required void Function(List<VideoStreamLine> refreshedLines)
  onPersistCandidateLines,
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
    currentLines: activeLines,
    candidateCount: activeLines.length,
    reasonLabel: failure.categoryLabel,
    cancelToken: cancelToken,
    isStillCurrent: isStillCurrent,
    onPersistLogInfo: onPersistLogInfo,
    onPersistLogWarn: onPersistLogWarn,
    onPersistCandidateLines: onPersistCandidateLines,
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
  final refreshedLines = refreshOutcome.refreshedLines;
  if (refreshedUrls == null || refreshedLines == null) {
    return (
      outcome: initialOutcome,
      effectiveCdnUrls: currentCdnUrls,
      effectiveOrderedLines: activeLines,
      candidateDetailRefreshed: true,
    );
  }

  // Retry with the adopted detail lines themselves so the new ids/headers
  // reach the resolver; rebuilding lines from URLs would restore id=URL.
  final nextOrderedLines = orderCandidateLinesByPreferredNode(
    refreshedLines,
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
