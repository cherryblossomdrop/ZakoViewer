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
    this.version = '',
  });

  /// Creates a [LogRecord] stamped with the wall clock, redacting [message].
  /// [version] is the producing build label; sinks fill it when empty.
  factory LogRecord.now({
    required String level,
    required String tag,
    required String message,
    String version = '',
    DateTime? now,
  }) {
    return LogRecord(
      timestamp: formatLogTimestamp(now ?? DateTime.now()),
      level: ZakoLogLevel.fromLabel(level).label,
      tag: tag,
      message: redactLogMessage(message),
      version: version,
    );
  }

  final String timestamp;
  final String level;
  final String tag;
  final String message;

  /// Producing build label such as `v4.0.0+201`, or empty when unknown
  /// (legacy lines whose origin build could not be recovered).
  final String version;

  ZakoLogLevel get severity => ZakoLogLevel.fromLabel(level);

  LogRecord copyWith({String? message, String? version}) {
    return LogRecord(
      timestamp: timestamp,
      level: level,
      tag: tag,
      message: message ?? this.message,
      version: version ?? this.version,
    );
  }

  /// Canonical single-line form: `[$timestamp] [$version] [$level] $tag: $message`,
  /// degrading to the legacy three-segment form when [version] is empty.
  String get formattedLine => version.isEmpty
      ? '[$timestamp] [$level] $tag: $message'
      : '[$timestamp] [$version] [$level] $tag: $message';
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
  InMemoryLogSink({
    List<LogRecord> initial = kSeedLogs,
    String? sessionId,
    this.versionLabel = '',
  }) : _records = List<LogRecord>.of(initial),
       sessionId = sessionId ?? generateLogSessionId();

  /// Build label stamped onto records that arrive without a version.
  final String versionLabel;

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
    final safe = record.copyWith(
      message: redactLogMessage(record.message),
      version: record.version.isEmpty ? versionLabel : record.version,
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

/// Unified single-file sink confined to [logsDir] (portable `./data/logs`).
/// Every build appends to [unifiedFileName] with a per-line version label;
/// legacy `zako_v<ver>+<build>_<mode>.log` shards merge in on cold start and
/// are removed. Dual hard cap: [maxRetention] age + [maxFileBytes] size
/// (oversize keeps the newest half, cut only on whole-line boundaries).
class FileLogSink implements ZakoLogSink {
  FileLogSink({
    required this.logsDir,
    required this.appVersion,
    required this.buildNumber,
    required this.buildMode,
    List<LogRecord> initial = const [],
    String? sessionId,
    DateTime Function()? clock,
  }) : _records = List<LogRecord>.of(initial),
       sessionId = sessionId ?? generateLogSessionId(),
       _clock = clock ?? DateTime.now;

  /// The one and only log file kept inside [logsDir].
  static const String unifiedFileName = 'zako.log';

  /// Hard size cap for [unifiedFileName]; oversize keeps the newest half.
  static const int maxFileBytes = 5 * 1024 * 1024;

  /// Hard age cap: lines timestamped earlier than `now - maxRetention` drop.
  static const Duration maxRetention = Duration(days: 14);

  static final RegExp _versionedLineRegex = RegExp(
    r'^\[([^\]]+)\]\s+\[(v[^\]]+)\]\s+\[([A-Za-z]+)\]\s+([^:]+):\s*(.*)$',
  );
  static final RegExp _legacyLineRegex = RegExp(
    r'^\[([^\]]+)\]\s+\[([A-Za-z]+)\]\s+([^:]+):\s*(.*)$',
  );
  static final RegExp _legacyShardRegex = RegExp(r'^zako_(v[^_]+)_.+\.log$');

  final DateTime Function() _clock;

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

  /// Current build label stamped onto every new record, e.g. `v4.0.0+201`.
  String get versionLabel => 'v$appVersion+$buildNumber';

  String get fileName => unifiedFileName;

  String get filePath => path.join(logsDir, fileName);

  @override
  String? get activeLogFileName => fileName;

  /// Merges legacy shards into [unifiedFileName], applies the 14-day / 5 MB
  /// dual cap, restores the newest [kMaxLogRecords] tail, appends a banner.
  /// Failures never block startup; unmerged shards retry next cold start.
  Future<void> initialize({String? platformLabel}) async {
    try {
      final dir = Directory(logsDir);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      await _loadAndMerge(dir);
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
        now: _clock(),
        version: versionLabel,
        message:
            'ZakoViewer v$appVersion+$buildNumber ($buildMode$platformSuffix) session=$sessionId started -> $fileName',
      ),
    );
  }

  /// Cold-start load: merge legacy shards + existing unified file into one
  /// chronological, retention-capped timeline and persist it back safely.
  Future<void> _loadAndMerge(Directory dir) async {
    final now = _clock();
    final shards = await _listLegacyShards(dir);
    final merged = <LogRecord>[];
    final migrated = <File>[];
    for (final shard in shards) {
      try {
        final content = await shard.$1.readAsString();
        merged.addAll(_parseLines(content, fallbackVersion: shard.$3));
        migrated.add(shard.$1);
      } on IOException {
        // Unreadable shard: leave it on disk, retry next cold start.
      }
    }

    final file = File(filePath);
    final hadUnified = await file.exists();
    final unifiedBytes = hadUnified ? await file.length() : 0;
    var unifiedRecords = const <LogRecord>[];
    if (hadUnified) {
      unifiedRecords = _parseLines(await file.readAsString());
    }
    if (!hadUnified && migrated.isEmpty && shards.isEmpty) {
      _approxFileBytes = 0;
      return; // Fresh install: keep constructor-seeded records, if any.
    }

    final all = _sortChronologically([...merged, ...unifiedRecords]);
    final retained = _applyRetention(all, now);
    final changed = migrated.isNotEmpty ||
        retained.length != all.length ||
        unifiedBytes > maxFileBytes ||
        !hadUnified;
    if (changed) {
      // Persist before deleting shards; on failure shards remain for retry
      // and the in-memory timeline below still serves this session.
      await _writeRecordsAtomically(file, retained);
      for (final shardFile in migrated) {
        try {
          await shardFile.delete();
        } on IOException {
          // Locked shard: a later cold start merges (dedupe is best-effort)
          // and retries deletion; never fail startup over it.
        }
      }
    }
    _approxFileBytes = await file.exists() ? await file.length() : 0;
    final tailStart = retained.length > kMaxLogRecords
        ? retained.length - kMaxLogRecords
        : 0;
    _records
      ..clear()
      ..addAll(retained.sublist(tailStart));
  }

  /// Legacy `zako_v<ver>+<build>_<mode>.log` shards, oldest-modified first,
  /// each paired with the version label recovered from its file name.
  Future<List<(File, DateTime, String)>> _listLegacyShards(Directory dir) async {
    final shards = <(File, DateTime, String)>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final base = path.basename(entity.path);
      final match = _legacyShardRegex.firstMatch(base);
      if (match == null) continue;
      try {
        shards.add((entity, await entity.lastModified(), match.group(1)!));
      } on IOException {
        // Ignore unreadable entries during shard discovery.
      }
    }
    shards.sort((a, b) => a.$2.compareTo(b.$2));
    return shards;
  }

  static List<LogRecord> _parseLines(String content, {String fallbackVersion = ''}) {
    final parsed = <LogRecord>[];
    for (final line in const LineSplitter().convert(content)) {
      final record = _parseLogLine(line, fallbackVersion: fallbackVersion);
      if (record != null) parsed.add(record);
    }
    return parsed;
  }

  /// Stable chronological order; unparseable timestamps keep input order.
  static List<LogRecord> _sortChronologically(List<LogRecord> records) {
    final decorated = <(int, DateTime?, LogRecord)>[
      for (var i = 0; i < records.length; i++)
        (i, DateTime.tryParse(records[i].timestamp), records[i]),
    ];
    decorated.sort((a, b) {
      if (a.$2 != null && b.$2 != null) {
        final byTime = a.$2!.compareTo(b.$2!);
        if (byTime != 0) return byTime;
      }
      return a.$1.compareTo(b.$1);
    });
    return [for (final entry in decorated) entry.$3];
  }

  /// Dual hard cap: drop lines older than [maxRetention] relative to [now],
  /// then, if still over [maxFileBytes], keep only the newest whole lines
  /// fitting in half the cap.
  static List<LogRecord> _applyRetention(List<LogRecord> records, DateTime now) {
    final cutoff = now.subtract(maxRetention);
    var retained = records.where((record) {
      final parsed = DateTime.tryParse(record.timestamp);
      return parsed == null || !parsed.isBefore(cutoff);
    }).toList();
    var totalBytes = 0;
    for (final record in retained) {
      totalBytes += utf8.encode(record.formattedLine).length + 1;
    }
    if (totalBytes <= maxFileBytes) return retained;
    final keepBudget = maxFileBytes ~/ 2;
    var keptBytes = 0;
    var start = retained.length;
    while (start > 0) {
      final lineBytes =
          utf8.encode(retained[start - 1].formattedLine).length + 1;
      if (keptBytes + lineBytes > keepBudget && start < retained.length) {
        break;
      }
      keptBytes += lineBytes;
      start--;
    }
    retained = retained.sublist(start);
    return retained;
  }

  /// Writes [records] via a sibling temp file + rename so a crash mid-write
  /// cannot truncate the only log file; falls back to a direct write when
  /// rename-over-existing is unavailable.
  Future<void> _writeRecordsAtomically(File file, List<LogRecord> records) async {
    final content = records.isEmpty
        ? ''
        : '${records.map((r) => r.formattedLine).join('\n')}\n';
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    try {
      await tmp.rename(file.path);
    } on IOException {
      await file.writeAsString(content, flush: true);
      try {
        await tmp.delete();
      } on IOException {
        // Stale temp file is overwritten by the next atomic write.
      }
    }
    _approxFileBytes = utf8.encode(content).length;
    _headerWritten = false;
  }

  /// Runtime trim: re-read the unified file, drop expired lines first, then
  /// enforce the size cap, and write the survivors back atomically.
  Future<void> _trimWithRetention(File file) async {
    final records = _parseLines(await file.readAsString());
    final retained = _applyRetention(records, _clock());
    await _writeRecordsAtomically(file, retained);
  }

  /// Parses four-segment (`[ts] [vX.Y.Z+B] [LEVEL] tag: msg`) and legacy
  /// three-segment lines, backfilling [fallbackVersion] for the latter.
  static LogRecord? _parseLogLine(String rawLine, {String fallbackVersion = ''}) {
    final trimmed = rawLine.trimRight();
    if (trimmed.isEmpty || trimmed.startsWith('#')) return null;
    final versioned = _versionedLineRegex.firstMatch(trimmed);
    if (versioned != null) {
      return LogRecord(
        timestamp: versioned.group(1)!.trim(),
        version: versioned.group(2)!.trim(),
        level: ZakoLogLevel.fromLabel(versioned.group(3)!).label,
        tag: versioned.group(4)!.trim(),
        message: versioned.group(5) ?? '',
      );
    }
    final legacy = _legacyLineRegex.firstMatch(trimmed);
    if (legacy == null) return null;
    return LogRecord(
      timestamp: legacy.group(1)!.trim(),
      version: fallbackVersion,
      level: ZakoLogLevel.fromLabel(legacy.group(2)!).label,
      tag: legacy.group(3)!.trim(),
      message: legacy.group(4) ?? '',
    );
  }

  @override
  List<LogRecord> initialRecords() => List<LogRecord>.unmodifiable(_records);

  @override
  Future<void> append(LogRecord record) {
    final safe = record.copyWith(
      message: redactLogMessage(record.message),
      version: record.version.isEmpty ? versionLabel : record.version,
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
          await _trimWithRetention(file);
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
      if (_approxFileBytes > maxFileBytes) {
        // Hard cap: the unified file must never stay over 5 MB, even by
        // the line that just landed. Trimming keeps the newest half.
        await _trimWithRetention(file);
      }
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
      // Drop any not-yet-merged legacy shards too, or cleared logs would
      // resurrect on the next cold start.
      final dir = Directory(logsDir);
      if (await dir.exists()) {
        for (final shard in await _listLegacyShards(dir)) {
          try {
            await shard.$1.delete();
          } on IOException {
            // Locked shard: best-effort, unified file is already empty.
          }
        }
      }
      _headerWritten = false;
      _approxFileBytes = 0;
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
