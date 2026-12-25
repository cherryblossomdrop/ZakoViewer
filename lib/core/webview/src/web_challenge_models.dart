import 'dart:convert';

import 'package:flutter/foundation.dart';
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

/// Canonical allowlist of Client Hints headers safe to capture and replay.
const Map<String, String> kAllowedClientHintHeaders = {
  'sec-ch-ua': 'Sec-CH-UA',
  'sec-ch-ua-mobile': 'Sec-CH-UA-Mobile',
  'sec-ch-ua-platform': 'Sec-CH-UA-Platform',
  'sec-ch-ua-platform-version': 'Sec-CH-UA-Platform-Version',
  'sec-ch-ua-full-version-list': 'Sec-CH-UA-Full-Version-List',
  'sec-ch-ua-arch': 'Sec-CH-UA-Arch',
  'sec-ch-ua-bitness': 'Sec-CH-UA-Bitness',
  'sec-ch-ua-model': 'Sec-CH-UA-Model',
};

/// Prefetches high-entropy Client Hints into `window.__zakoClientHints` so
/// synchronous `evaluateJavascript` / `ExecuteScript` calls can read them
/// without awaiting Promises.
const String kWebChallengePrefetchClientHintsScript = r'''
(() => {
  try {
    const out = {};
    const uad = navigator.userAgentData;
    if (!uad) { window.__zakoClientHints = out; return; }
    const fmtBrands = (list) => Array.isArray(list)
      ? list.filter((b) => b && b.brand).map((b) => '"' + String(b.brand).replace(/["\\\r\n]/g, '') + '";v="' + String(b.version || '').replace(/["\\\r\n]/g, '') + '"').join(', ')
      : '';
    if (Array.isArray(uad.brands) && uad.brands.length) {
      out['Sec-CH-UA'] = fmtBrands(uad.brands);
    }
    if (typeof uad.mobile === 'boolean') {
      out['Sec-CH-UA-Mobile'] = uad.mobile ? '?1' : '?0';
    }
    if (typeof uad.platform === 'string' && uad.platform) {
      out['Sec-CH-UA-Platform'] = '"' + uad.platform.replace(/["\\\r\n]/g, '') + '"';
    }
    window.__zakoClientHints = out;
    if (typeof uad.getHighEntropyValues === 'function') {
      uad.getHighEntropyValues([
        'architecture', 'bitness', 'fullVersionList', 'model', 'platform', 'platformVersion'
      ]).then((v) => {
        const merged = Object.assign({}, window.__zakoClientHints || {});
        if (v.fullVersionList) merged['Sec-CH-UA-Full-Version-List'] = fmtBrands(v.fullVersionList);
        if (v.architecture) merged['Sec-CH-UA-Arch'] = '"' + String(v.architecture).replace(/["\\\r\n]/g, '') + '"';
        if (v.bitness) merged['Sec-CH-UA-Bitness'] = '"' + String(v.bitness).replace(/["\\\r\n]/g, '') + '"';
        if (v.model) merged['Sec-CH-UA-Model'] = '"' + String(v.model).replace(/["\\\r\n]/g, '') + '"';
        if (v.platform) merged['Sec-CH-UA-Platform'] = '"' + String(v.platform).replace(/["\\\r\n]/g, '') + '"';
        if (v.platformVersion) merged['Sec-CH-UA-Platform-Version'] = '"' + String(v.platformVersion).replace(/["\\\r\n]/g, '') + '"';
        window.__zakoClientHints = merged;
      }).catch(() => {});
    }
  } catch (_) {}
})();
''';

/// Synchronously reads `document.cookie`, `navigator.userAgent`, and any
/// cached Client Hints collected by [kWebChallengePrefetchClientHintsScript].
const String kWebChallengeReadClearanceScript = r'''
JSON.stringify({
  cookie: (typeof document !== 'undefined' && document.cookie) ? String(document.cookie) : '',
  userAgent: (typeof navigator !== 'undefined' && navigator.userAgent) ? String(navigator.userAgent) : '',
  clientHints: (typeof window !== 'undefined' && window.__zakoClientHints && typeof window.__zakoClientHints === 'object') ? window.__zakoClientHints : {}
})
''';

/// Session cookie, User-Agent, and optional Client Hints credentials captured
/// from a manual challenge UI.
@immutable
class WebChallengeResult {
  const WebChallengeResult({
    required this.cookie,
    required this.userAgent,
    this.clientHints = const {},
  });

  final String cookie;
  final String userAgent;
  final Map<String, String> clientHints;

  bool get hasClearance =>
      cookie.trim().isNotEmpty ||
      userAgent.trim().isNotEmpty ||
      clientHints.isNotEmpty;

  /// Whether the captured cookie actually carries a non-empty
  /// `cf_clearance` credential (UA / Client Hints alone do not count).
  bool get hasCfClearance => challengeCookieHasClearance(cookie);

  /// Whether the captured cookie carries at least one non-empty
  /// `name=value` credential pair.
  bool get hasCookieCredential => challengeCookieHasCredential(cookie);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WebChallengeResult &&
          cookie == other.cookie &&
          userAgent == other.userAgent &&
          mapEquals(clientHints, other.clientHints);

  @override
  int get hashCode => Object.hash(
    cookie,
    userAgent,
    Object.hashAll(clientHints.entries.map((e) => Object.hash(e.key, e.value))),
  );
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
  final payload = decodeChallengeClearancePayload(raw);
  return {
    'cookie': payload.cookie,
    'userAgent': payload.userAgent,
  };
}

/// Decodes `{cookie, userAgent, clientHints}` returned from WebView JS eval.
({String cookie, String userAgent, Map<String, String> clientHints})
decodeChallengeClearancePayload(dynamic raw) {
  dynamic value = raw;
  for (var i = 0; i < 2 && value is String; i++) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed == 'null' || trimmed == 'undefined') {
      return (cookie: '', userAgent: '', clientHints: const {});
    }
    try {
      value = jsonDecode(trimmed);
    } catch (_) {
      return (cookie: '', userAgent: '', clientHints: const {});
    }
  }
  if (value is! Map) {
    return (cookie: '', userAgent: '', clientHints: const {});
  }
  final cookie = (value['cookie'] ?? '').toString().trim();
  final userAgent = (value['userAgent'] ?? '').toString().trim();
  final rawHints = value['clientHints'];
  final hints = <String, String>{};
  if (rawHints is Map) {
    for (final entry in rawHints.entries) {
      final k = entry.key.toString().trim();
      final v = (entry.value ?? '').toString().trim();
      if (k.isNotEmpty && v.isNotEmpty) hints[k] = v;
    }
  }
  return (cookie: cookie, userAgent: userAgent, clientHints: hints);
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

/// Returns the trimmed value of cookie [name] in a `Cookie` header string,
/// or `''` when absent / empty. Later duplicates win, matching
/// [mergeChallengeCookies].
String challengeCookieValue(String cookie, String name) {
  var value = '';
  for (final part in cookie.split(';')) {
    final trimmed = part.trim();
    final eqIndex = trimmed.indexOf('=');
    if (eqIndex <= 0) continue;
    if (trimmed.substring(0, eqIndex).trim() == name) {
      value = trimmed.substring(eqIndex + 1).trim();
    }
  }
  return value;
}

/// Whether [cookie] carries a non-empty `cf_clearance` credential.
bool challengeCookieHasClearance(String cookie) =>
    challengeCookieValue(cookie, 'cf_clearance').isNotEmpty;

/// Whether [cookie] carries at least one non-empty `name=value` pair.
bool challengeCookieHasCredential(String cookie) {
  for (final part in cookie.split(';')) {
    final trimmed = part.trim();
    final eqIndex = trimmed.indexOf('=');
    if (eqIndex <= 0) continue;
    if (trimmed.substring(0, eqIndex).trim().isNotEmpty &&
        trimmed.substring(eqIndex + 1).trim().isNotEmpty) {
      return true;
    }
  }
  return false;
}
