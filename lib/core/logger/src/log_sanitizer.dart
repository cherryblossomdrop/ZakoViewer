import 'dart:math' as math;

export 'log_rate_limiter.dart' show LogRepeatThrottler;
export 'log_redactor.dart' show redactLogMessage;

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
