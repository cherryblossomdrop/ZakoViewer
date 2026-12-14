import 'dart:math' as math;

/// Sliding-window + EMA byte-throughput meter that smooths transient gaps
/// between HTTP chunks or HLS segments without sticking at stale averages.
class DownloadSpeedMeter {
  DownloadSpeedMeter({
    this.windowMs = 2500,
    this.minSpanMs = 250,
    this.bucketMs = 100,
    this.emaAlpha = 0.35,
  });

  final int windowMs;
  final int minSpanMs;
  final int bucketMs;
  final double emaAlpha;

  final List<({int timeMs, int bytes})> _buckets = [];
  int? _firstSampleMs;
  double _emaSpeed = 0;

  /// Records [bytes] received at stopwatch timestamp [nowMs].
  void recordBytes(int bytes, int nowMs) {
    if (bytes <= 0) return;
    _firstSampleMs ??= nowMs;
    if (_buckets.isNotEmpty && nowMs - _buckets.last.timeMs < bucketMs) {
      final tail = _buckets.last;
      _buckets[_buckets.length - 1] = (
        timeMs: tail.timeMs,
        bytes: tail.bytes + bytes,
      );
    } else {
      _buckets.add((timeMs: nowMs, bytes: bytes));
    }
    _pruneExpired(nowMs);
  }

  /// Returns smoothed bytes/sec at stopwatch timestamp [nowMs].
  int currentSpeedBps(int nowMs) {
    _pruneExpired(nowMs);
    final firstMs = _firstSampleMs;
    if (firstMs == null) return 0;

    var windowBytes = 0;
    for (final bucket in _buckets) {
      windowBytes += bucket.bytes;
    }
    if (windowBytes == 0) {
      _emaSpeed = 0;
      return 0;
    }

    final spanMs = math.min(windowMs, math.max(minSpanMs, nowMs - firstMs));
    final rawBps = (windowBytes * 1000 / spanMs).round();
    _emaSpeed = _emaSpeed <= 0
        ? rawBps.toDouble()
        : (_emaSpeed * (1 - emaAlpha)) + (rawBps * emaAlpha);
    return _emaSpeed.round();
  }

  /// Clears all recorded samples and smoothed state.
  void reset() {
    _buckets.clear();
    _firstSampleMs = null;
    _emaSpeed = 0;
  }

  void _pruneExpired(int nowMs) {
    final cutoff = nowMs - windowMs;
    while (_buckets.isNotEmpty && _buckets.first.timeMs < cutoff) {
      _buckets.removeAt(0);
    }
  }
}

/// Debounces HLS total byte-size estimates derived from completed segments so
/// UI size labels do not micro-jitter on every segment finish.
class HlsTotalBytesEstimator {
  HlsTotalBytesEstimator({
    int initialEstimateBytes = 0,
    this.relativeChangeThreshold = 0.03,
    this.minSegmentStep = 4,
  }) : _publishedEstimate = initialEstimateBytes > 0 ? initialEstimateBytes : 0;

  final double relativeChangeThreshold;
  final int minSegmentStep;

  int _publishedEstimate;
  int _lastPublishedSegment = 0;

  /// Updates and returns the debounced total byte estimate.
  int update({
    required int completedSegments,
    required int completedBytes,
    required int totalSegments,
    required int effectiveDownloadedBytes,
  }) {
    if (totalSegments <= 0) return 0;
    if (completedSegments <= 0) {
      return _publishedEstimate > 0
          ? math.max(_publishedEstimate, effectiveDownloadedBytes)
          : 0;
    }
    if (completedSegments >= totalSegments) {
      _publishedEstimate = math.max(completedBytes, effectiveDownloadedBytes);
      _lastPublishedSegment = completedSegments;
      return _publishedEstimate;
    }

    final rawEstimate =
        ((completedBytes / completedSegments) * totalSegments).round();
    final segStep = totalSegments <= 10 ? 2 : minSegmentStep;
    final shouldPublish =
        _publishedEstimate <= 0 ||
        effectiveDownloadedBytes > _publishedEstimate ||
        ((completedSegments - _lastPublishedSegment) >= segStep &&
            ((rawEstimate - _publishedEstimate).abs() / _publishedEstimate) >=
                relativeChangeThreshold);

    if (shouldPublish) {
      _publishedEstimate = math.max(rawEstimate, effectiveDownloadedBytes);
      _lastPublishedSegment = completedSegments;
    }
    return math.max(_publishedEstimate, effectiveDownloadedBytes);
  }
}
