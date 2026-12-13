import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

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

  /// Creates a [LogRecord] stamped with the current local wall clock.
  factory LogRecord.now({
    required String level,
    required String tag,
    required String message,
  }) {
    return LogRecord(
      timestamp: formatLogTimestamp(DateTime.now()),
      level: ZakoLogLevel.fromLabel(level).label,
      tag: tag,
      message: message,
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
  String? get activeLogFileName;

  List<LogRecord> initialRecords();

  Future<void> append(LogRecord record);

  Future<void> clear();
}

/// Ephemeral in-memory sink with zero disk I/O (safe default for widget tests).
class InMemoryLogSink implements ZakoLogSink {
  InMemoryLogSink({List<LogRecord> initial = kSeedLogs})
    : _records = List<LogRecord>.of(initial);

  final List<LogRecord> _records;

  @override
  String? get activeLogFileName => null;

  @override
  List<LogRecord> initialRecords() => List<LogRecord>.unmodifiable(_records);

  @override
  Future<void> append(LogRecord record) async {
    _records.add(record);
    if (_records.length > kMaxLogRecords) {
      _records.removeRange(0, _records.length - kMaxLogRecords);
    }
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
  }) : _records = List<LogRecord>.of(initial);

  static const int maxFileBytes = 5 * 1024 * 1024;
  static const int maxRetainedVersionFiles = 5;
  static final RegExp _lineRegex = RegExp(
    r'^\[([^\]]+)\]\s+\[([A-Za-z]+)\]\s+([^:]+):\s*(.*)$',
  );

  final String logsDir;
  final String appVersion;
  final int buildNumber;
  final String buildMode;
  final List<LogRecord> _records;

  Future<void> _writeChain = Future<void>.value();
  bool _headerWritten = false;
  IOException? lastWriteError;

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
        if (length > maxFileBytes) {
          await _trimOversizedFile(file, length);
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
            'ZakoViewer v$appVersion+$buildNumber ($buildMode$platformSuffix) started -> $fileName',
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
    _records.add(record);
    if (_records.length > kMaxLogRecords) {
      _records.removeRange(0, _records.length - kMaxLogRecords);
    }
    _writeChain = _writeChain.then((_) => _writeAppend(record));
    return _writeChain;
  }

  @override
  Future<void> clear() {
    _records.clear();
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
      final buffer = StringBuffer();
      if (!_headerWritten) {
        if (await file.exists() && await file.length() > 0) {
          buffer.writeln();
        }
        buffer.writeln('# ZakoViewer v$appVersion+$buildNumber ($buildMode)');
        _headerWritten = true;
      }
      buffer.writeln(record.formattedLine);
      await file.writeAsString(
        buffer.toString(),
        mode: FileMode.append,
        flush: true,
      );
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
  @override
  List<LogRecord> build() {
    final records = ref.watch(zakoLogSinkProvider).initialRecords();
    if (records.length <= kMaxLogRecords) {
      return List<LogRecord>.unmodifiable(records);
    }
    return List<LogRecord>.unmodifiable(
      records.sublist(records.length - kMaxLogRecords),
    );
  }

  void appendLog(String level, String tag, String message) {
    final record = LogRecord.now(
      level: level,
      tag: tag,
      message: message,
    );
    final next = [...state, record];
    if (next.length > kMaxLogRecords) {
      next.removeRange(0, next.length - kMaxLogRecords);
    }
    state = List<LogRecord>.unmodifiable(next);
    unawaited(ref.read(zakoLogSinkProvider).append(record));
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
