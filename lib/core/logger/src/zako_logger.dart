import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'log_rate_limiter.dart';
import 'log_record.dart';
import 'log_redactor.dart';
import 'log_sinks.dart';

export 'log_record.dart'
    show LogRecord, ZakoLogLevel, formatLogTimestamp, kMaxLogRecords, kSeedLogs;
export 'log_sinks.dart' show FileLogSink, InMemoryLogSink, ZakoLogSink;

/// Active log sink provider; defaults to [InMemoryLogSink] for test isolation.
final zakoLogSinkProvider = Provider<ZakoLogSink>(
  (ref) => InMemoryLogSink(),
);

/// Structured diagnostic logger backed by a 1000-entry ring buffer and [ZakoLogSink].
class LogsNotifier extends Notifier<List<LogRecord>> {
  LogsNotifier({
    LogRepeatThrottler? throttler,
    LogBurstRateLimiter? burstLimiter,
  }) : _throttler = throttler ?? LogRepeatThrottler(),
       _burstLimiter = burstLimiter ?? LogBurstRateLimiter();

  static const Set<String> _kDefaultRateLimitedTags = {
    'libmpv',
    'mpv',
    'localstreamproxy',
  };

  final LogRepeatThrottler _throttler;
  final LogBurstRateLimiter _burstLimiter;
  bool _forwardingSelfPush = false;

  @override
  List<LogRecord> build() {
    final sink = ref.watch(zakoLogSinkProvider);
    sink.onRecordAppended = (record) {
      if (_forwardingSelfPush || !ref.mounted) return;
      Future.microtask(() {
        if (!ref.mounted) return;
        final next = [...state, record];
        if (next.length > kMaxLogRecords) {
          next.removeRange(0, next.length - kMaxLogRecords);
        }
        state = List<LogRecord>.unmodifiable(next);
      });
    };
    ref.onDispose(() => sink.onRecordAppended = null);
    final records = sink.initialRecords();
    if (records.length <= kMaxLogRecords) {
      return List<LogRecord>.unmodifiable(records);
    }
    return List<LogRecord>.unmodifiable(
      records.sublist(records.length - kMaxLogRecords),
    );
  }

  /// Build label of the active sink, used to stamp version-less records so
  /// in-memory state, disk lines, and exports always agree.
  String get _sinkVersionLabel {
    final sink = ref.read(zakoLogSinkProvider);
    return switch (sink) {
      final FileLogSink fileSink => fileSink.versionLabel,
      final InMemoryLogSink memorySink => memorySink.versionLabel,
      _ => '',
    };
  }

  void _pushRecord(LogRecord record) {
    final stamped = record.version.isEmpty
        ? record.copyWith(version: _sinkVersionLabel)
        : record;
    final next = [...state, stamped];
    if (next.length > kMaxLogRecords) {
      next.removeRange(0, next.length - kMaxLogRecords);
    }
    state = List<LogRecord>.unmodifiable(next);
    _forwardingSelfPush = true;
    try {
      unawaited(ref.read(zakoLogSinkProvider).append(stamped));
    } finally {
      _forwardingSelfPush = false;
    }
  }

  void appendLog(
    String level,
    String tag,
    String message, {
    String? rateLimitKey,
  }) {
    final normalizedLevel = ZakoLogLevel.fromLabel(level).label;
    final redacted = redactLogMessage(message);
    final effectiveKey = rateLimitKey ??
        (_kDefaultRateLimitedTags.contains(tag.trim().toLowerCase())
            ? tag.trim()
            : null);

    if (effectiveKey != null) {
      final burstAccepted = _burstLimiter.accept(
        sourceKey: effectiveKey,
        level: normalizedLevel,
        tag: tag,
        message: redacted,
      );
      for (final entry in burstAccepted) {
        _emitThroughRepeatThrottler(entry.level, entry.tag, entry.message);
      }
      return;
    }

    for (final summary in _burstLimiter.flushPending()) {
      _emitThroughRepeatThrottler(summary.level, summary.tag, summary.message);
    }
    _emitThroughRepeatThrottler(normalizedLevel, tag, redacted);
  }

  void _emitThroughRepeatThrottler(String level, String tag, String message) {
    final accepted = _throttler.accept(
      level: level,
      tag: tag,
      message: message,
    );
    for (final entry in accepted) {
      _pushRecord(
        LogRecord.now(
          level: entry.level,
          tag: entry.tag,
          message: entry.message,
        ),
      );
    }
  }

  /// Flushes any pending burst-rate and duplicate-suppression summaries.
  void flushThrottled() {
    for (final summary in _burstLimiter.flushPending()) {
      _pushRecord(
        LogRecord.now(
          level: summary.level,
          tag: summary.tag,
          message: summary.message,
        ),
      );
    }
    final pending = _throttler.flushPending();
    if (pending == null) return;
    _pushRecord(
      LogRecord.now(
        level: pending.level,
        tag: pending.tag,
        message: pending.message,
      ),
    );
  }

  void debug(String tag, String message) =>
      appendLog(ZakoLogLevel.debug.label, tag, message);

  void info(String tag, String message) =>
      appendLog(ZakoLogLevel.info.label, tag, message);

  void warn(String tag, String message) =>
      appendLog(ZakoLogLevel.warn.label, tag, message);

  void error(String tag, String message) =>
      appendLog(ZakoLogLevel.error.label, tag, message);

  void fatal(String tag, String message) =>
      appendLog(ZakoLogLevel.fatal.label, tag, message);

  void clearLogs() {
    _throttler.reset();
    _burstLimiter.reset();
    state = const [];
    unawaited(ref.read(zakoLogSinkProvider).clear());
  }

  String exportFormatted([List<LogRecord>? records]) {
    final target = records ?? state;
    return target.map((entry) => entry.formattedLine).join('\n');
  }
}

final logsProvider = NotifierProvider<LogsNotifier, List<LogRecord>>(
  LogsNotifier.new,
);
