import 'package:drift/drift.dart';

/// Shared row/JSON coercion helpers for the Room v4 compatible entities in
/// `zako_db_models.dart`: optional-column reads that tolerate pre-migration
/// schemas, plus lenient numeric/boolean decoding for backup JSON.

String readOptionalString(QueryRow row, String key) {
  if (!row.data.containsKey(key)) return '';
  return row.readNullable<String>(key) ?? '';
}

String? normalizeOptionalString(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String? readOptionalNullableString(QueryRow row, String key) {
  if (!row.data.containsKey(key)) return null;
  return normalizeOptionalString(row.readNullable<String>(key));
}

int asInt(Object? raw, {int fallback = 0}) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String) return int.tryParse(raw) ?? fallback;
  return fallback;
}

bool readOptionalBool(QueryRow row, String key, {bool fallback = false}) {
  if (!row.data.containsKey(key)) return fallback;
  final value = row.readNullable<int>(key);
  return value == null ? fallback : value != 0;
}

bool asBool(Object? raw, {bool fallback = false}) {
  if (raw == null) return fallback;
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  if (raw is String) {
    final normalized = raw.trim().toLowerCase();
    if (normalized == 'true' || normalized == '1') return true;
    if (normalized == 'false' || normalized == '0') return false;
  }
  return fallback;
}
