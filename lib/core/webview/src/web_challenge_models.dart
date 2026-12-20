import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Exception thrown when a data source encounters a Cloudflare human
/// verification challenge and requires interactive user completion.
class CloudflareChallengeException implements Exception {
  const CloudflareChallengeException({
    required this.sourceId,
    required this.targetUrl,
    this.allowedDomains = const [],
    this.message = '站点要求通过人机验证，请点击手动验证继续',
  });

  final String sourceId;
  final String targetUrl;
  final List<String> allowedDomains;
  final String message;

  @override
  String toString() =>
      'CloudflareChallengeException(sourceId: $sourceId, targetUrl: $targetUrl, message: $message)';
}

/// Session cookie & User-Agent credentials captured from a manual challenge UI.
@immutable
class WebChallengeResult {
  const WebChallengeResult({
    required this.cookie,
    required this.userAgent,
  });

  final String cookie;
  final String userAgent;

  bool get hasClearance =>
      cookie.trim().isNotEmpty || userAgent.trim().isNotEmpty;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WebChallengeResult &&
          cookie == other.cookie &&
          userAgent == other.userAgent;

  @override
  int get hashCode => Object.hash(cookie, userAgent);
}

/// Optional test override allowing hermetic widget tests to mock manual WebView
/// challenge resolution without spawning native WebView engines.
final webChallengeOverrideProvider = Provider<
  Future<WebChallengeResult?> Function(
    BuildContext context,
    String sourceId,
    String url,
  )?
>((ref) => null);

/// Decodes a JSON-encoded string returned from WebView JavaScript evaluation.
String decodeChallengeJsString(Object? raw) {
  if (raw == null) return '';
  final text = raw.toString().trim();
  if (text.isEmpty || text == 'null' || text == 'undefined') return '';
  if (text.startsWith('"') && text.endsWith('"')) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is String) return decoded.trim();
    } catch (_) {}
  }
  return text;
}

/// Decodes a JSON object or Map returned by Windows WebView2 `executeScript`.
Map<String, String> decodeChallengeScriptMap(dynamic raw) {
  dynamic value = raw;
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return const {};
    try {
      value = jsonDecode(trimmed);
    } catch (_) {
      return const {};
    }
  }
  if (value is Map) {
    return {
      for (final entry in value.entries)
        entry.key.toString(): (entry.value ?? '').toString(),
    };
  }
  return const {};
}

/// Merges multiple `Cookie` header strings while preserving insertion order
/// and updating duplicate cookie names with later values.
String mergeChallengeCookies(List<String> sources) {
  final jar = <String, String>{};
  for (final raw in sources) {
    for (final part in raw.split(';')) {
      final trimmed = part.trim();
      final eqIndex = trimmed.indexOf('=');
      if (eqIndex <= 0) continue;
      final name = trimmed.substring(0, eqIndex).trim();
      final value = trimmed.substring(eqIndex + 1).trim();
      if (name.isNotEmpty) jar[name] = '$name=$value';
    }
  }
  return jar.values.join('; ');
}
