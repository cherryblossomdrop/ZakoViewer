import 'dart:async';
import 'dart:math' as math;

import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';

/// Unified duration string formatter compatible with Room v4 floating seconds,
/// integer seconds, milliseconds, and `mm:ss` / `hh:mm:ss` strings.
class DurationFormatter {
  DurationFormatter._();

  static String format(String? rawDuration) {
    if (rawDuration == null) return '';
    final trimmed = rawDuration.trim();
    if (trimmed.isEmpty ||
        trimmed == '0' ||
        trimmed == '00:00' ||
        trimmed == '0:00' ||
        trimmed == '00:00:00' ||
        trimmed == '--:--') {
      return '';
    }

    if (trimmed.contains(':')) {
      final parts = trimmed.split(':');
      if (parts.length == 2 || parts.length == 3) {
        final head = parts.take(parts.length - 1).map(int.tryParse).toList();
        final tail = double.tryParse(parts.last.trim());
        if (head.every((n) => n != null) && tail != null) {
          final tailSecs = tail.toInt();
          final totalSecs = parts.length == 2
              ? head[0]! * 60 + tailSecs
              : head[0]! * 3600 + head[1]! * 60 + tailSecs;
          if (totalSecs <= 0) return '';
          return formatSeconds(totalSecs);
        }
      }
      return '';
    }

    final parsedSeconds = double.tryParse(trimmed);
    if (parsedSeconds != null) {
      final totalSecs = parsedSeconds.toInt();
      if (totalSecs <= 0) return '';
      return formatSeconds(totalSecs);
    }

    final hmMatch = RegExp(
      r'(?:(\d+)\s*(?:h|hr|hrs|hour|hours|小时|時))?\s*(\d+)\s*(?:m|min|mins|minute|minutes|分|分钟)',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (hmMatch != null) {
      final hours = int.tryParse(hmMatch.group(1) ?? '0') ?? 0;
      final mins = int.tryParse(hmMatch.group(2) ?? '0') ?? 0;
      final totalSecs = hours * 3600 + mins * 60;
      return totalSecs > 0 ? formatSeconds(totalSecs) : '';
    }

    final secUnitMatch = RegExp(
      r'^(\d+(?:\.\d+)?)\s*(?:s|sec|secs|second|seconds|秒)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (secUnitMatch != null) {
      final secs = double.tryParse(secUnitMatch.group(1)!)?.toInt() ?? 0;
      return secs > 0 ? formatSeconds(secs) : '';
    }

    return '';
  }

  static String formatMs(int durationMs) {
    if (durationMs <= 0) return '';
    return formatSeconds(durationMs ~/ 1000);
  }

  static String formatSeconds(int totalSeconds) {
    if (totalSeconds <= 0) return '';
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    if (hours > 0) {
      final hh = hours.toString().padLeft(2, '0');
      return '$hh:$mm:$ss';
    }
    return '$mm:$ss';
  }
}

/// Returns `true` when [probedSeconds] is invalid or suspiciously shorter
/// than an established [knownSeconds] duration (e.g., partial stream collapse).
bool isSuspiciousDurationCollapse({
  required double probedSeconds,
  required double knownSeconds,
}) {
  if (!probedSeconds.isFinite || probedSeconds <= 0) return true;
  if (knownSeconds >= 30.0 &&
      probedSeconds < math.max(15.0, knownSeconds * 0.20)) {
    return true;
  }
  return false;
}

/// Parses `mm:ss`, `hh:mm:ss`, or numeric seconds into integer seconds,
/// returning [fallbackSeconds] (default `0`) when empty or invalid.
int parsePlaybackDurationSeconds(String duration, {int fallbackSeconds = 0}) {
  final trimmed = duration.trim();
  if (trimmed.isEmpty) return fallbackSeconds;
  final parts = trimmed.split(':');
  if (parts.length == 2 || parts.length == 3) {
    final nums = [for (final p in parts) int.tryParse(p.trim())];
    if (nums.every((n) => n != null)) {
      final total = parts.length == 2
          ? nums[0]! * 60 + nums[1]!
          : nums[0]! * 3600 + nums[1]! * 60 + nums[2]!;
      return total > 0 ? total : fallbackSeconds;
    }
  }
  final secs = double.tryParse(trimmed);
  return (secs != null && secs > 0) ? secs.round() : fallbackSeconds;
}

/// Callback type for diagnostic logging inside [VideoDurationManager].
typedef DurationDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

/// 3-tier self-healing duration coordinator across all 4 video tables in
/// [ZakoDatabase] (`favorite_items`, `watch_history`, `watch_later`, `downloads`).
class VideoDurationManager {
  VideoDurationManager(this._db, {this.onLog});

  static const String _tag = 'VideoDurationManager';

  final ZakoDatabase _db;
  final DurationDiagnosticLogger? onLog;
  bool _isSyncing = false;

  static bool isInvalidDuration(String? duration) {
    if (duration == null || duration.trim().isEmpty) return true;
    return DurationFormatter.format(duration).isEmpty;
  }

  void _log(ZakoLogLevel level, String message) {
    onLog?.call(level, _tag, message);
  }

  /// Writes a valid formatted [duration] across all 4 tables for [videoId].
  Future<void> updateDurationAcrossAllTables(
    String videoId,
    String duration,
  ) async {
    if (videoId.trim().isEmpty || isInvalidDuration(duration)) return;
    final formatted = DurationFormatter.format(duration);
    if (formatted.isEmpty) return;

    await _db.favoriteDao.updateDuration(videoId, formatted);
    await _db.watchLaterDao.updateDuration(videoId, formatted);
    await _db.watchHistoryDao.updateDuration(videoId, formatted);
    await _db.downloadDao.updateDuration(videoId, formatted);
  }

  /// Scans all 4 tables for missing/invalid durations and heals them via:
  /// 1. Cross-table lookup (including `watch_history.totalDurationMs`)
  /// 2. Optional [localMetadataProbe] for completed downloads
  /// 3. Optional [remoteDurationFetcher] throttled to max 2 concurrent calls
  ///    with 200ms spacing between dispatches.
  Future<int> syncMissingDurations({
    Future<String?> Function(String localPath)? localMetadataProbe,
    Future<String?> Function(String videoId)? remoteDurationFetcher,
  }) async {
    if (_isSyncing) {
      _log(ZakoLogLevel.debug, 'syncMissingDurations already running, skipped');
      return 0;
    }
    _isSyncing = true;
    try {
      final favs = await _db.favoriteDao.getAllItems();
      final dls = await _db.downloadDao.getAll();
      final later = await _db.watchLaterDao.getAll();
      final hist = await _db.watchHistoryDao.getAll();

      final validDurations = <String, String>{};
      final missingVideoIds = <String>{};

      void inspect(String videoId, String duration, {int fallbackMs = 0}) {
        if (videoId.trim().isEmpty) return;
        if (!isInvalidDuration(duration)) {
          validDurations[videoId] = DurationFormatter.format(duration);
        } else {
          missingVideoIds.add(videoId);
          if (fallbackMs > 0 && !validDurations.containsKey(videoId)) {
            final formatted = DurationFormatter.formatMs(fallbackMs);
            if (formatted.isNotEmpty) {
              validDurations[videoId] = formatted;
            }
          }
        }
      }

      for (final f in favs) {
        inspect(f.videoId, f.duration);
      }
      for (final d in dls) {
        inspect(d.videoId, d.duration);
      }
      for (final w in later) {
        inspect(w.videoId, w.duration);
      }
      for (final h in hist) {
        inspect(h.videoId, h.duration, fallbackMs: h.totalDurationMs);
      }

      if (missingVideoIds.isEmpty) {
        _log(ZakoLogLevel.debug, 'No missing video durations found');
        return 0;
      }

      _log(
        ZakoLogLevel.info,
        'Found ${missingVideoIds.length} unique videos missing duration',
      );
      var healedCount = 0;

      // Priority 1: cross-table backfill.
      for (final id in missingVideoIds.toList()) {
        final known = validDurations[id];
        if (known != null && known.isNotEmpty) {
          await updateDurationAcrossAllTables(id, known);
          missingVideoIds.remove(id);
          healedCount++;
        }
      }

      if (missingVideoIds.isEmpty) {
        _log(
          ZakoLogLevel.info,
          'Priority 1 cross-table healed $healedCount durations',
        );
        return healedCount;
      }

      // Priority 2: local completed download metadata probe.
      if (localMetadataProbe != null) {
        final completedById = {
          for (final d in dls)
            if (d.status == DownloadEntity.statusCompleted &&
                d.savePath.trim().isNotEmpty)
              d.videoId: d,
        };
        for (final id in missingVideoIds.toList()) {
          final dl = completedById[id];
          if (dl == null) continue;
          try {
            final probed = await localMetadataProbe(dl.savePath);
            if (!isInvalidDuration(probed)) {
              final formatted = DurationFormatter.format(probed);
              await updateDurationAcrossAllTables(id, formatted);
              validDurations[id] = formatted;
              missingVideoIds.remove(id);
              healedCount++;
            }
          } on Exception catch (e) {
            _log(
              ZakoLogLevel.warn,
              'Local probe failed for $id: $e',
            );
          }
        }
      }

      // Priority 3: throttled remote fetcher (max 2 concurrent + 200ms spacing).
      if (remoteDurationFetcher != null && missingVideoIds.isNotEmpty) {
        final healedRemote = await _runThrottledRemoteFetch(
          missingVideoIds.toList(),
          remoteDurationFetcher,
        );
        healedCount += healedRemote;
      }

      _log(
        ZakoLogLevel.info,
        'syncMissingDurations completed, healed $healedCount items',
      );
      return healedCount;
    } finally {
      _isSyncing = false;
    }
  }

  Future<int> _runThrottledRemoteFetch(
    List<String> videoIds,
    Future<String?> Function(String videoId) fetcher,
  ) async {
    const maxConcurrent = 2;
    const spacing = Duration(milliseconds: 200);
    var healed = 0;
    var index = 0;

    Future<void> worker() async {
      while (index < videoIds.length) {
        final current = index++;
        final id = videoIds[current];
        if (current > 0) {
          await Future<void>.delayed(spacing);
        }
        try {
          final fetched = await fetcher(id);
          if (!isInvalidDuration(fetched)) {
            final formatted = DurationFormatter.format(fetched);
            if (formatted.isNotEmpty) {
              await updateDurationAcrossAllTables(id, formatted);
              healed++;
            }
          }
        } on Exception catch (e) {
          _log(ZakoLogLevel.warn, 'Remote duration fetch failed for $id: $e');
        }
      }
    }

    final workerCount = videoIds.length < maxConcurrent
        ? videoIds.length
        : maxConcurrent;
    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
    return healed;
  }
}
