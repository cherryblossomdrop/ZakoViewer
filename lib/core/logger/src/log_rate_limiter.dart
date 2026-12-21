/// Collapses identical `(level, tag, message)` bursts within [window] so
/// rapid 403/retry loops cannot flood the ring buffer or disk sink.
class LogRepeatThrottler {
  LogRepeatThrottler({
    this.window = const Duration(seconds: 2),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration window;
  final DateTime Function() _clock;

  String? _lastKey;
  String? _lastLevel;
  String? _lastTag;
  String? _lastMessage;
  DateTime? _windowStart;
  int _suppressedCount = 0;

  /// Evaluates an incoming log entry. Returns the list of `(level, tag, msg)`
  /// entries that should actually be emitted right now.
  List<({String level, String tag, String message})> accept({
    required String level,
    required String tag,
    required String message,
  }) {
    final now = _clock();
    final key = '$level|$tag|$message';
    if (_lastKey == key &&
        _windowStart != null &&
        now.difference(_windowStart!) < window) {
      _suppressedCount++;
      return const [];
    }

    final out = <({String level, String tag, String message})>[];
    final summary = _takePendingSummary();
    if (summary != null) {
      out.add(summary);
    }

    _lastKey = key;
    _lastLevel = level;
    _lastTag = tag;
    _lastMessage = message;
    _windowStart = now;
    _suppressedCount = 0;
    out.add((level: level, tag: tag, message: message));
    return out;
  }

  /// Flushes any pending duplicate-suppression summary entry, if present.
  ({String level, String tag, String message})? flushPending() {
    final summary = _takePendingSummary();
    reset();
    return summary;
  }

  ({String level, String tag, String message})? _takePendingSummary() {
    if (_suppressedCount <= 0 ||
        _lastLevel == null ||
        _lastTag == null ||
        _lastMessage == null) {
      return null;
    }
    final count = _suppressedCount;
    _suppressedCount = 0;
    return (
      level: _lastLevel!,
      tag: _lastTag!,
      message: '$_lastMessage (repeated $count more time(s))',
    );
  }

  void reset() {
    _lastKey = null;
    _lastLevel = null;
    _lastTag = null;
    _lastMessage = null;
    _windowStart = null;
    _suppressedCount = 0;
  }
}

class _BurstBucket {
  _BurstBucket({
    required this.windowStart,
    required this.lastLevel,
    required this.lastTag,
  });

  DateTime windowStart;
  String lastLevel;
  String lastTag;
  int emittedInWindow = 0;
  int suppressedInWindow = 0;
}

/// Per-`sourceKey` sliding time-window rate limiter preventing noisy sources
/// (such as `libmpv` warnings or local proxy alerts) from overflowing the log
/// ring buffer. Emits a `suppressed N messages` summary line when the window
/// rolls over, when a different `sourceKey` arrives, or on [flushPending].
class LogBurstRateLimiter {
  LogBurstRateLimiter({
    this.window = const Duration(seconds: 10),
    this.maxPerWindow = 12,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration window;
  final int maxPerWindow;
  final DateTime Function() _clock;
  final Map<String, _BurstBucket> _buckets = {};

  /// Evaluates an incoming log entry under [sourceKey].
  List<({String level, String tag, String message})> accept({
    required String sourceKey,
    required String level,
    required String tag,
    required String message,
  }) {
    final now = _clock();
    final out = <({String level, String tag, String message})>[];

    // Emit summaries for any other noisy sources that accumulated drops.
    for (final entry in _buckets.entries) {
      if (entry.key == sourceKey) continue;
      final summary = _takeBucketSummary(entry.key, entry.value);
      if (summary != null) {
        out.add(summary);
      }
    }

    final bucket = _buckets[sourceKey];
    if (bucket == null) {
      final created = _BurstBucket(
        windowStart: now,
        lastLevel: level,
        lastTag: tag,
      )..emittedInWindow = 1;
      _buckets[sourceKey] = created;
      out.add((level: level, tag: tag, message: message));
      return out;
    }

    if (now.difference(bucket.windowStart) >= window) {
      final summary = _takeBucketSummary(sourceKey, bucket);
      if (summary != null) {
        out.add(summary);
      }
      bucket.windowStart = now;
      bucket.emittedInWindow = 1;
      bucket.lastLevel = level;
      bucket.lastTag = tag;
      out.add((level: level, tag: tag, message: message));
      return out;
    }

    bucket.lastLevel = level;
    bucket.lastTag = tag;
    if (bucket.emittedInWindow < maxPerWindow) {
      bucket.emittedInWindow++;
      out.add((level: level, tag: tag, message: message));
      return out;
    }

    bucket.suppressedInWindow++;
    return out;
  }

  /// Flushes pending suppression summaries for [sourceKey] (or all sources
  /// when omitted) without resetting active within-window emission counts.
  List<({String level, String tag, String message})> flushPending({
    String? sourceKey,
  }) {
    final out = <({String level, String tag, String message})>[];
    if (sourceKey != null) {
      final bucket = _buckets[sourceKey];
      if (bucket != null) {
        final summary = _takeBucketSummary(sourceKey, bucket);
        if (summary != null) out.add(summary);
      }
      return out;
    }
    for (final entry in _buckets.entries) {
      final summary = _takeBucketSummary(entry.key, entry.value);
      if (summary != null) out.add(summary);
    }
    return out;
  }

  ({String level, String tag, String message})? _takeBucketSummary(
    String sourceKey,
    _BurstBucket bucket,
  ) {
    final count = bucket.suppressedInWindow;
    if (count <= 0) return null;
    bucket.suppressedInWindow = 0;
    return (
      level: bucket.lastLevel,
      tag: bucket.lastTag,
      message: '[$sourceKey] suppressed $count messages',
    );
  }

  void reset() {
    _buckets.clear();
  }
}
