import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'log_rate_limiter.dart';
import 'log_sanitizer.dart';

/// Maximum number of log entries retained in the in-memory ring buffer.
const int kMaxLogRecords = 1000;

/// Canonical severity levels supported by the ZakoViewer logger.
enum ZakoLogLevel {
  debug('DEBUG'),
  info('INFO'),
  warn('WARN'),
  error('ERROR'),
  fatal('FATAL');

  const ZakoLogLevel(this.label);

  /// Uppercase canonical label rendered in logs and filters.
  final String label;

  /// Parses [raw] case-insensitively into a [ZakoLogLevel], defaulting to [info].
  static ZakoLogLevel fromLabel(String raw) {
    return switch (raw.trim().toUpperCase()) {
      'DEBUG' => ZakoLogLevel.debug,
      'INFO' => ZakoLogLevel.info,
      'WARN' || 'WARNING' => ZakoLogLevel.warn,
      'ERROR' => ZakoLogLevel.error,
      'FATAL' => ZakoLogLevel.fatal,
      _ => ZakoLogLevel.info,
    };
  }
}

/// Formats [dateTime] as `yyyy-MM-dd HH:mm:ss.SSS`.
String formatLogTimestamp(DateTime dateTime) {
  final yyyy = dateTime.year.toString().padLeft(4, '0');
  final mo = dateTime.month.toString().padLeft(2, '0');
  final dd = dateTime.day.toString().padLeft(2, '0');
  final hh = dateTime.hour.toString().padLeft(2, '0');
  final mm = dateTime.minute.toString().padLeft(2, '0');
  final ss = dateTime.second.toString().padLeft(2, '0');
  final ms = dateTime.millisecond.toString().padLeft(3, '0');
  return '$yyyy-$mo-$dd $hh:$mm:$ss.$ms';
}

/// Immutable diagnostic log record displayed by LogViewerPage and written to disk.
@immutable
class LogRecord {
  const LogRecord({
    required this.timestamp,
    required this.level,
    required this.tag,
    required this.message,
  });

  /// Creates a [LogRecord] stamped with the current local wall clock and
  /// automatically redacts sensitive credentials in [message].
  factory LogRecord.now({
    required String level,
    required String tag,
    required String message,
  }) {
    return LogRecord(
      timestamp: formatLogTimestamp(DateTime.now()),
      level: ZakoLogLevel.fromLabel(level).label,
      tag: tag,
      message: redactLogMessage(message),
    );
  }

  final String timestamp;
  final String level;
  final String tag;
  final String message;

  ZakoLogLevel get severity => ZakoLogLevel.fromLabel(level);

  String get formattedLine => '[$timestamp] [$level] $tag: $message';
}

/// Default seed records used by [InMemoryLogSink] for UI previews and tests.
const List<LogRecord> kSeedLogs = [
  LogRecord(
    timestamp: '00:18:01.104',
    level: 'INFO',
    tag: 'Bootstrap',
    message: 'ZakoViewer v2.0.0+80 initialized (portable mode active)',
  ),
  LogRecord(
    timestamp: '00:18:01.142',
    level: 'INFO',
    tag: 'StorageBridge',
    message: 'Resolved portable root ./data/{db,cache,logs,config}',
  ),
  LogRecord(
    timestamp: '00:18:01.215',
    level: 'INFO',
    tag: 'WindowBridge',
    message: 'Custom frameless title bar ready; DWM effects probe passed',
  ),
  LogRecord(
    timestamp: '00:18:01.309',
    level: 'INFO',
    tag: 'Router',
    message: 'StatefulShellRoute mounted with 3 preserved tab branches',
  ),
  LogRecord(
    timestamp: '00:18:02.044',
    level: 'WARN',
    tag: 'CdnProbe',
    message: 'Primary route Line-1 latency 84ms; fallback Line-2 standing by',
  ),
  LogRecord(
    timestamp: '00:18:04.510',
    level: 'ERROR',
    tag: 'VideoCache',
    message:
        'Partial segment #14 checksum mismatch for ZK-2026-008, queued retry',
  ),
];

/// Persistence sink contract for diagnostic log records.
abstract interface class ZakoLogSink {
  String get sessionId;

  String? get activeLogFileName;

  set onRecordAppended(void Function(LogRecord record)? listener);

  List<LogRecord> initialRecords();

  Future<void> append(LogRecord record);

  Future<void> clear();
}

/// Ephemeral in-memory sink with zero disk I/O (safe default for widget tests).
class InMemoryLogSink implements ZakoLogSink {
  InMemoryLogSink({List<LogRecord> initial = kSeedLogs, String? sessionId})
    : _records = List<LogRecord>.of(initial),
      sessionId = sessionId ?? generateLogSessionId();

  final List<LogRecord> _records;

  @override
  void Function(LogRecord record)? onRecordAppended;

  @override
  final String sessionId;

  @override
  String? get activeLogFileName => null;

  @override
  List<LogRecord> initialRecords() => List<LogRecord>.unmodifiable(_records);

  @override
  Future<void> append(LogRecord record) async {
    final safe = LogRecord(
      timestamp: record.timestamp,
      level: record.level,
      tag: record.tag,
      message: redactLogMessage(record.message),
    );
    _records.add(safe);
    if (_records.length > kMaxLogRecords) {
      _records.removeRange(0, _records.length - kMaxLogRecords);
    }
    onRecordAppended?.call(safe);
  }

  @override
  Future<void> clear() async {
    _records.clear();
  }
}

/// Version- and build-mode-isolated file sink confined to [logsDir].
class FileLogSink implements ZakoLogSink {
  FileLogSink({
    required this.logsDir,
    required this.appVersion,
    required this.buildNumber,
    required this.buildMode,
    List<LogRecord> initial = const [],
    String? sessionId,
  }) : _records = List<LogRecord>.of(initial),
       sessionId = sessionId ?? generateLogSessionId();

  static const int maxFileBytes = 5 * 1024 * 1024;
  static const int maxRetainedVersionFiles = 5;
  static final RegExp _lineRegex = RegExp(
    r'^\[([^\]]+)\]\s+\[([A-Za-z]+)\]\s+([^:]+):\s*(.*)$',
  );

  final String logsDir;
  final String appVersion;
  final int buildNumber;
  final String buildMode;
  @override
  final String sessionId;
  final List<LogRecord> _records;

  Future<void> _writeChain = Future<void>.value();
  bool _headerWritten = false;
  int _approxFileBytes = 0;
  IOException? lastWriteError;

  @override
  void Function(LogRecord record)? onRecordAppended;

  String get fileName => 'zako_v$appVersion+${buildNumber}_$buildMode.log';

  String get filePath => path.join(logsDir, fileName);

  @override
  String? get activeLogFileName => fileName;

  /// Ensures [logsDir] exists, prunes older version logs, restores tail records
  /// strictly from the current version's [filePath], and appends a session banner.
  Future<void> initialize({String? platformLabel}) async {
    try {
      final dir = Directory(logsDir);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      await _pruneOldVersionLogs(dir);

      final file = File(filePath);
      if (await file.exists()) {
        final length = await file.length();
        _approxFileBytes = length;
        if (length > maxFileBytes) {
          await _trimOversizedFile(file, length);
          _approxFileBytes = await file.length();
        }
        final content = await file.readAsString();
        final parsed = <LogRecord>[];
        for (final line in const LineSplitter().convert(content)) {
          final record = _parseLogLine(line);
          if (record != null) parsed.add(record);
        }
        final tailStart = parsed.length > kMaxLogRecords
            ? parsed.length - kMaxLogRecords
            : 0;
        _records
          ..clear()
          ..addAll(parsed.sublist(tailStart));
      }
      lastWriteError = null;
    } on IOException catch (e) {
      lastWriteError = e;
    }

    final platformSuffix =
        (platformLabel != null && platformLabel.trim().isNotEmpty)
        ? ', ${platformLabel.trim()}'
        : '';
    await append(
      LogRecord.now(
        level: 'INFO',
        tag: 'Bootstrap',
        message:
            'ZakoViewer v$appVersion+$buildNumber ($buildMode$platformSuffix) session=$sessionId started -> $fileName',
      ),
    );
  }

  Future<void> _pruneOldVersionLogs(Directory dir) async {
    final candidates = <(File file, DateTime modified)>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final base = path.basename(entity.path);
      if (base == fileName) continue;
      if (!base.startsWith('zako_') || !base.endsWith('.log')) continue;
      try {
        candidates.add((entity, await entity.lastModified()));
      } on IOException {
        // Ignore unreadable entries during log pruning.
      }
    }
    const maxOthers = maxRetainedVersionFiles - 1;
    if (candidates.length <= maxOthers) return;
    candidates.sort((a, b) => b.$2.compareTo(a.$2));
    for (var i = maxOthers; i < candidates.length; i++) {
      try {
        await candidates[i].$1.delete();
      } on IOException {
        // Ignore locked log files.
      }
    }
  }

  Future<void> _trimOversizedFile(File file, int length) async {
    final keepBytes = maxFileBytes ~/ 2;
    final raf = await file.open(mode: FileMode.read);
    final tail = <int>[];
    try {
      await raf.setPosition(length - keepBytes);
      tail.addAll(await raf.read(keepBytes));
    } finally {
      await raf.close();
    }
    var start = 0;
    while (start < tail.length && tail[start] != 0x0A) {
      start++;
    }
    if (start < tail.length && tail[start] == 0x0A) {
      start++;
    }
    await file.writeAsBytes(
      start < tail.length ? tail.sublist(start) : const <int>[],
      flush: true,
    );
  }

  static LogRecord? _parseLogLine(String rawLine) {
    final trimmed = rawLine.trimRight();
    if (trimmed.isEmpty || trimmed.startsWith('#')) return null;
    final match = _lineRegex.firstMatch(trimmed);
    if (match == null) return null;
    return LogRecord(
      timestamp: match.group(1)!.trim(),
      level: ZakoLogLevel.fromLabel(match.group(2)!).label,
      tag: match.group(3)!.trim(),
      message: match.group(4) ?? '',
    );
  }

  @override
  List<LogRecord> initialRecords() => List<LogRecord>.unmodifiable(_records);

  @override
  Future<void> append(LogRecord record) {
    final safe = LogRecord(
      timestamp: record.timestamp,
      level: record.level,
      tag: record.tag,
      message: redactLogMessage(record.message),
    );
    _records.add(safe);
    if (_records.length > kMaxLogRecords) {
      _records.removeRange(0, _records.length - kMaxLogRecords);
    }
    onRecordAppended?.call(safe);
    _writeChain = _writeChain.then((_) => _writeAppend(safe));
    return _writeChain;
  }

  @override
  Future<void> clear() {
    _records.clear();
    _approxFileBytes = 0;
    _writeChain = _writeChain.then((_) => _writeClear());
    return _writeChain;
  }

  /// Waits for all queued file writes to complete.
  Future<void> flush() => _writeChain;

  Future<void> _writeAppend(LogRecord record) async {
    try {
      final dir = Directory(logsDir);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final file = File(filePath);
      if (_approxFileBytes >= maxFileBytes && await file.exists()) {
        final realLen = await file.length();
        if (realLen > maxFileBytes) {
          await _trimOversizedFile(file, realLen);
          _approxFileBytes = await file.length();
          _headerWritten = false;
        } else {
          _approxFileBytes = realLen;
        }
      }
      final buffer = StringBuffer();
      if (!_headerWritten) {
        if (await file.exists() && await file.length() > 0) {
          buffer.writeln();
        }
        buffer.writeln(
          '# ZakoViewer v$appVersion+$buildNumber ($buildMode) session=$sessionId',
        );
        _headerWritten = true;
      }
      buffer.writeln(record.formattedLine);
      final chunk = buffer.toString();
      await file.writeAsString(
        chunk,
        mode: FileMode.append,
        flush: true,
      );
      _approxFileBytes += utf8.encode(chunk).length;
      lastWriteError = null;
    } on IOException catch (e) {
      lastWriteError = e;
    }
  }

  Future<void> _writeClear() async {
    try {
      final file = File(filePath);
      if (await file.exists()) {
        await file.writeAsString('', flush: true);
      }
      _headerWritten = false;
      lastWriteError = null;
    } on IOException catch (e) {
      lastWriteError = e;
    }
  }
}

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

  void _pushRecord(LogRecord record) {
    final next = [...state, record];
    if (next.length > kMaxLogRecords) {
      next.removeRange(0, next.length - kMaxLogRecords);
    }
    state = List<LogRecord>.unmodifiable(next);
    _forwardingSelfPush = true;
    try {
      unawaited(ref.read(zakoLogSinkProvider).append(record));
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
