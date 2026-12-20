import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'download_runtime_helpers.dart';

/// Maximum automatic candidate switches performed inside a single launch/retry.
const int kMaxDownloadFailoverSwitches = 3;

final RegExp _kFailoverHttpStatusRe = RegExp(
  r'\bHTTP\s+(?:403|404|410)\b',
  caseSensitive: false,
);

/// Normalizes [rawUrl] for stable comparison across retries: lowercases scheme
/// and host, omits default HTTP(S) ports, strips fragments, keeps path/query.
String normalizeCandidateUrlKey(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return '';
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return trimmed;
  final scheme = uri.scheme.toLowerCase();
  final host = uri.host.toLowerCase();
  final isDefaultPort =
      (scheme == 'http' && uri.port == 80) ||
      (scheme == 'https' && uri.port == 443) ||
      !uri.hasPort;
  final normalized = Uri(
    scheme: scheme,
    userInfo: uri.userInfo,
    host: host,
    port: isDefaultPort ? null : uri.port,
    path: uri.path,
    query: uri.hasQuery ? uri.query : null,
  );
  return normalized.toString();
}

/// Finds the first line in [lines] matching [url] after URL normalization.
VideoStreamLine? findMatchingCandidateLine(
  List<VideoStreamLine> lines,
  String url,
) {
  final targetKey = normalizeCandidateUrlKey(url);
  if (targetKey.isEmpty) return null;
  for (final line in lines) {
    if (normalizeCandidateUrlKey(line.url) == targetKey) return line;
  }
  return null;
}

/// Returns `true` when [outputFile]'s HLS temp directory contains at least one
/// non-empty downloaded segment (`seg_*.bin`).
bool hasDownloadedHlsSegments(File outputFile, {required String videoId}) {
  try {
    final tmpDir = resolveHlsTempDirectory(outputFile, videoId: videoId);
    if (!tmpDir.existsSync()) return false;
    for (final entity in tmpDir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final name = path.basename(entity.path);
      if (name.startsWith('seg_') &&
          name.endsWith('.bin') &&
          entity.lengthSync() > 0) {
        return true;
      }
    }
  } catch (_) {
    // Ignore filesystem errors during best-effort resume asset probing.
  }
  return false;
}

/// Selects the persisted [lastLineName] from [eligibleLines] when resume assets
/// exist and that line has not been excluded by the backoff tracker.
VideoStreamLine? selectPreferredResumeLine({
  required bool hasResumeAssets,
  required String? lastLineName,
  required List<VideoStreamLine> eligibleLines,
}) {
  if (!hasResumeAssets) return null;
  final target = (lastLineName ?? '').trim();
  if (target.isEmpty) return null;
  for (final line in eligibleLines) {
    if (line.name.trim() == target) return line;
  }
  return null;
}

bool _isHtmlOrErrorContentType(String? contentType) {
  final lower = (contentType ?? '').trim().toLowerCase();
  if (lower.isEmpty) return false;
  return lower.contains('text/html') ||
      lower.contains('application/xhtml') ||
      lower.contains('application/json') ||
      lower.contains('text/xml') ||
      lower.contains('application/xml');
}

/// Returns `true` when [error] represents a dead/forbidden/non-media line
/// (HTTP 403/404/410 or HTML/non-media error page) eligible for line backoff.
///
/// Explicitly returns `false` for human challenges, plugin/executor quarantine,
/// security violations, and user cancellations so callers abort immediately.
bool isFailoverEligibleDownloadError(Object error) {
  if (error is CloudflareChallengeException ||
      isJsPluginQuarantineError(error) ||
      error is JsSecurityViolationException ||
      isRequestCancelledError(error)) {
    return false;
  }
  if (isNetworkTimeoutError(error) || error is TimeoutException) {
    return true;
  }
  if (error is DioException) {
    final status = error.response?.statusCode;
    if (status == 403 || status == 404 || status == 410) return true;
    final contentType = error.response?.headers.value('content-type');
    if (_isHtmlOrErrorContentType(contentType)) return true;
    return false;
  }
  if (error is InvalidDownloadContentException) {
    if (_kFailoverHttpStatusRe.hasMatch(error.detail)) return true;
    if (error.reason == '链接返回无效网页' ||
        error.reason == 'HLS 列表无效' ||
        error.reason == '文件校验失败（非视频内容）') {
      return true;
    }
    final detailLower = error.detail.toLowerCase();
    return detailLower.contains('text/html') ||
        detailLower.contains('application/xhtml') ||
        detailLower.contains('unexpected contenttype=') ||
        detailLower.contains('expected #extm3u') ||
        detailLower.contains('html/json magic');
  }
  return false;
}

class _ExcludedDownloadLine {
  const _ExcludedDownloadLine({
    required this.lineName,
    required this.normalizedUrl,
    required this.expiresAt,
  });

  final String lineName;
  final String normalizedUrl;
  final DateTime expiresAt;

  bool matchesLine(VideoStreamLine line) {
    if (normalizedUrl.isNotEmpty &&
        normalizedUrl == normalizeCandidateUrlKey(line.url)) {
      return true;
    }
    if (lineName.isNotEmpty && lineName == line.name.trim()) return true;
    return false;
  }
}

/// Partitioned candidates after applying per-task temporary line exclusions.
class FilteredDownloadCandidates {
  const FilteredDownloadCandidates({
    required this.eligible,
    required this.excluded,
    required this.resetAll,
  });

  final List<VideoStreamLine> eligible;
  final List<VideoStreamLine> excluded;
  final bool resetAll;
}

/// Lightweight in-memory TTL registry tracking recently failed download lines
/// per task so automatic and manual retries skip bad lines without starving
/// healthy ones.
class DownloadLineBackoffTracker {
  DownloadLineBackoffTracker({
    this.ttl = const Duration(minutes: 5),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration ttl;
  final DateTime Function() _clock;
  final Map<String, List<_ExcludedDownloadLine>> _entriesByTask = {};

  List<_ExcludedDownloadLine> _purgeAndGet(String taskKey, DateTime now) {
    final entries = _entriesByTask[taskKey];
    if (entries == null || entries.isEmpty) return const [];
    entries.removeWhere((e) => !now.isBefore(e.expiresAt));
    if (entries.isEmpty) {
      _entriesByTask.remove(taskKey);
      return const [];
    }
    return entries;
  }

  /// Marks a line as temporarily excluded for [taskKey].
  void recordFailure(
    String taskKey, {
    required String lineName,
    required String candidateUrl,
  }) {
    final now = _clock();
    final trimmedName = lineName.trim();
    final urlKey = normalizeCandidateUrlKey(candidateUrl);
    if (trimmedName.isEmpty && urlKey.isEmpty) return;

    final existing = _purgeAndGet(taskKey, now);
    final updated = existing.isEmpty ? <_ExcludedDownloadLine>[] : existing;
    updated.removeWhere(
      (e) =>
          (urlKey.isNotEmpty && e.normalizedUrl == urlKey) ||
          (trimmedName.isNotEmpty && e.lineName == trimmedName),
    );
    updated.add(
      _ExcludedDownloadLine(
        lineName: trimmedName,
        normalizedUrl: urlKey,
        expiresAt: now.add(ttl),
      ),
    );
    _entriesByTask[taskKey] = updated;
  }

  /// Filters out currently backed-off lines. If every candidate would be
  /// excluded, clears [taskKey] and returns all candidates with `resetAll=true`.
  FilteredDownloadCandidates filterCandidates(
    String taskKey,
    List<VideoStreamLine> candidates,
  ) {
    final now = _clock();
    final active = _purgeAndGet(taskKey, now);
    if (candidates.isEmpty || active.isEmpty) {
      return FilteredDownloadCandidates(
        eligible: List<VideoStreamLine>.of(candidates),
        excluded: const [],
        resetAll: false,
      );
    }

    final eligible = <VideoStreamLine>[];
    final excluded = <VideoStreamLine>[];
    for (final line in candidates) {
      if (active.any((e) => e.matchesLine(line))) {
        excluded.add(line);
      } else {
        eligible.add(line);
      }
    }
    if (eligible.isEmpty) {
      clear(taskKey);
      return FilteredDownloadCandidates(
        eligible: List<VideoStreamLine>.of(candidates),
        excluded: const [],
        resetAll: true,
      );
    }
    return FilteredDownloadCandidates(
      eligible: eligible,
      excluded: excluded,
      resetAll: false,
    );
  }

  /// Counts how many entries in [candidates] are not currently backed off.
  int countRemaining(String taskKey, List<VideoStreamLine> candidates) {
    final active = _purgeAndGet(taskKey, _clock());
    if (active.isEmpty) return candidates.length;
    var count = 0;
    for (final line in candidates) {
      if (!active.any((e) => e.matchesLine(line))) count++;
    }
    return count;
  }

  /// Returns `true` when [url] matches an active backoff entry for [taskKey].
  bool isUrlExcluded(String taskKey, String url) {
    final active = _purgeAndGet(taskKey, _clock());
    if (active.isEmpty) return false;
    final urlKey = normalizeCandidateUrlKey(url);
    if (urlKey.isEmpty) return false;
    return active.any((e) => e.normalizedUrl == urlKey);
  }

  /// Clears all temporary exclusions for [taskKey].
  void clear(String taskKey) {
    _entriesByTask.remove(taskKey);
  }

  /// Clears all tracked exclusions across every task.
  void clearAll() {
    _entriesByTask.clear();
  }
}

/// Next recovery action after a download attempt fails.
enum DownloadFailoverAction {
  switchCandidate,
  refreshSingleLineHls,
  refreshDetailCandidates,
  failExhausted,
  failKeepBackoff,
  failNonRetryable,
}

/// Records eligible download failures into [backoff] and selects the next
/// recovery action without looping endlessly or blinding security errors.
({
  DownloadFailoverAction action,
  int remainingCandidates,
  int maxFailoverSwitches,
  String excludedLabel,
})
evaluateDownloadFailover({
  required DownloadLineBackoffTracker backoff,
  required String taskKey,
  required List<VideoStreamLine> allCandidates,
  required VideoStreamLine? selectedLine,
  required String attemptedUrl,
  required Object error,
  required String streamKind,
  required bool hasResolver,
  required bool usedInitialUrl,
  required int failoverSwitchesUsed,
  required int hlsSingleLineRefreshCount,
  required bool canRefreshDetail,
}) {
  if (!isFailoverEligibleDownloadError(error)) {
    return (
      action: DownloadFailoverAction.failNonRetryable,
      remainingCandidates: backoff.countRemaining(taskKey, allCandidates),
      maxFailoverSwitches: 0,
      excludedLabel: '',
    );
  }

  final excludedLabel = selectedLine != null
      ? selectedLine.name
      : (attemptedUrl.isNotEmpty ? attemptedUrl : 'unknown');
  if (selectedLine != null) {
    backoff.recordFailure(
      taskKey,
      lineName: selectedLine.name,
      candidateUrl: selectedLine.url,
    );
  } else if (attemptedUrl.isNotEmpty) {
    backoff.recordFailure(
      taskKey,
      lineName: '',
      candidateUrl: attemptedUrl,
    );
  }

  final remaining = backoff.countRemaining(taskKey, allCandidates);
  final maxSwitches = math.min(
    math.max(0, allCandidates.length - 1),
    kMaxDownloadFailoverSwitches,
  );

  if (selectedLine != null &&
      remaining > 0 &&
      failoverSwitchesUsed < maxSwitches) {
    return (
      action: DownloadFailoverAction.switchCandidate,
      remainingCandidates: remaining,
      maxFailoverSwitches: maxSwitches,
      excludedLabel: excludedLabel,
    );
  }
  if (selectedLine == null &&
      usedInitialUrl &&
      allCandidates.length > 1 &&
      remaining > 0 &&
      failoverSwitchesUsed < maxSwitches) {
    return (
      action: DownloadFailoverAction.switchCandidate,
      remainingCandidates: remaining,
      maxFailoverSwitches: maxSwitches,
      excludedLabel: excludedLabel,
    );
  }
  if (allCandidates.length <= 1 &&
      streamKind == 'hls' &&
      hasResolver &&
      isHttp403DownloadError(error) &&
      hlsSingleLineRefreshCount < 2) {
    return (
      action: DownloadFailoverAction.refreshSingleLineHls,
      remainingCandidates: remaining,
      maxFailoverSwitches: maxSwitches,
      excludedLabel: excludedLabel,
    );
  }
  if (remaining == 0) {
    return (
      action: canRefreshDetail
          ? DownloadFailoverAction.refreshDetailCandidates
          : DownloadFailoverAction.failExhausted,
      remainingCandidates: 0,
      maxFailoverSwitches: maxSwitches,
      excludedLabel: excludedLabel,
    );
  }
  return (
    action: DownloadFailoverAction.failKeepBackoff,
    remainingCandidates: remaining,
    maxFailoverSwitches: maxSwitches,
    excludedLabel: excludedLabel,
  );
}
