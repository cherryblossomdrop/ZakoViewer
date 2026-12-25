import 'package:flutter/foundation.dart';

import 'log_redactor.dart';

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

/// Default seed records used by the in-memory sink for UI previews and tests.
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
