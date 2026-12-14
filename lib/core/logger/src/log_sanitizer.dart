import 'dart:math' as math;

/// Generates a 6-character lowercase hex session identifier.
String generateLogSessionId([math.Random? random]) {
  final rng = random ?? math.Random();
  return rng.nextInt(0x1000000).toRadixString(16).padLeft(6, '0');
}

/// Formats structured diagnostic fields as compact `key=value` pairs.
String formatLogFields(Map<String, Object?> fields) {
  final parts = <String>[];
  for (final entry in fields.entries) {
    final val = entry.value;
    if (val == null) continue;
    final raw = val.toString().replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    if (raw.isEmpty) continue;
    parts.add('${entry.key}=$raw');
  }
  return parts.join(', ');
}

final RegExp _kHeaderSecretRe = RegExp(
  r'\b(Cookie|Authorization)\s*:\s*([^\r\n|]+)',
  caseSensitive: false,
);

final RegExp _kKvSecretRe = RegExp(
  r'(^|[?&,\s{(])(cookie|authorization|token|key|sign)\s*=\s*([^\s&,\r\n)}\]"\x27]+)',
  caseSensitive: false,
);

/// Masks sensitive credentials (`Cookie:`, `Authorization:`, `token=`, `key=`,
/// `sign=`) before diagnostic logs are stored or exported.
String redactLogMessage(String message) {
  if (message.isEmpty) return message;
  var masked = message.replaceAllMapped(_kHeaderSecretRe, (m) {
    final headerName = m.group(1)!;
    return '$headerName: [REDACTED]';
  });
  masked = masked.replaceAllMapped(_kKvSecretRe, (m) {
    final prefix = m.group(1)!;
    final param = m.group(2)!;
    return '$prefix$param=[REDACTED]';
  });
  return masked;
}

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
