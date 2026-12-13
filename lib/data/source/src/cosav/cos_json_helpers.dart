import 'cos_models.dart';

String? nonEmptyCosStr(dynamic value) {
  if (value == null) return null;
  final str = value.toString().trim();
  return str.isEmpty ? null : str;
}

int? lenientCosInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

bool lenientCosBool(dynamic value, {bool defaultValue = false}) {
  if (value is bool) return value;
  if (value is num) return value.toInt() == 1;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    if (lower == '1' || lower == 'true') return true;
    if (lower == '0' || lower == 'false') return false;
  }
  return defaultValue;
}

List<String> lenientCosStringList(dynamic value) {
  if (value is! List) return const [];
  return [
    for (final entry in value)
      if (entry != null && entry.toString().trim().isNotEmpty)
        entry.toString().trim(),
  ];
}

List<CosComment> lenientCosCommentList(dynamic value) {
  if (value is! List) return const [];
  final result = <CosComment>[];
  for (final entry in value) {
    if (entry is Map<String, dynamic>) {
      result.add(CosComment.fromJson(entry));
    } else if (entry is Map) {
      result.add(CosComment.fromJson(Map<String, dynamic>.from(entry)));
    }
  }
  return result;
}

List<CosVideoItem> lenientCosVideoList(dynamic value) {
  if (value is! List) return const [];
  final result = <CosVideoItem>[];
  for (final entry in value) {
    if (entry is Map<String, dynamic>) {
      result.add(CosVideoItem.fromJson(entry));
    } else if (entry is Map) {
      result.add(CosVideoItem.fromJson(Map<String, dynamic>.from(entry)));
    }
  }
  return result;
}
