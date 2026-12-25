import 'dart:io';

import 'web_challenge_models.dart';

/// Decision returned by [WebChallengeNavGuard] when evaluating a navigation URL.
class WebChallengeNavDecision {
  const WebChallengeNavDecision._({required this.allowed, this.reason = ''});

  const WebChallengeNavDecision.allow() : this._(allowed: true);

  const WebChallengeNavDecision.block(String reason)
    : this._(allowed: false, reason: reason);

  final bool allowed;
  final String reason;
}

/// Pure-Dart zero-trust navigation & cookie-origin guard for in-app WebView
/// human-verification dialogs (`webview_flutter` and `webview_windows`).
///
/// NOTE: Kept strictly independent of `core/js_engine` to avoid module cycles.
class WebChallengeNavGuard {
  WebChallengeNavGuard({
    required String initialUrl,
    List<String> allowedDomains = const [],
  }) : initialUri = Uri.tryParse(initialUrl.trim()),
       allowedDomains = _normalizeDomainList(allowedDomains) {
    final targetHost = initialUri == null ? '' : _normalizeHost(initialUri!.host);
    _targetHost = targetHost;
    _targetBaseDomain = _deriveComparableBaseDomain(targetHost);
  }

  /// Challenge infrastructure domains permitted strictly over `https://`.
  static const Set<String> kChallengeInfraDomains = {
    'challenges.cloudflare.com',
    'turnstile.cloudflare.com',
  };

  static final RegExp _kControlOrSpace = RegExp(r'[\x00-\x20\x7f]');
  static final RegExp _kEncodedControl = RegExp(
    r'%(?:0[0-9a-f]|1[0-9a-f]|7f)',
    caseSensitive: false,
  );
  static final RegExp _kCookieNameToken = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");
  static const Set<String> _kCookieAttributeNames = {
    'path',
    'domain',
    'expires',
    'max-age',
    'secure',
    'httponly',
    'samesite',
    'priority',
    'partitioned',
  };

  final Uri? initialUri;
  final List<String> allowedDomains;
  late final String _targetHost;
  late final String _targetBaseDomain;

  /// Validates the initial challenge entry URL before launching any WebView.
  WebChallengeNavDecision evaluateInitialUrl(String rawUrl) {
    final parsed = _parseStrictHttpsPublicUri(rawUrl);
    if (parsed.decision != null) return parsed.decision!;
    final host = _normalizeHost(parsed.uri!.host);
    if (allowedDomains.isNotEmpty && !_matchesAnyDomain(host, allowedDomains)) {
      return WebChallengeNavDecision.block('目标域名 "$host" 不在插件声明白名单内');
    }
    return const WebChallengeNavDecision.allow();
  }

  /// Evaluates any top-level WebView navigation target (`https://` + domain lock).
  WebChallengeNavDecision evaluateNavigation(String rawUrl) {
    final parsed = _parseStrictHttpsPublicUri(rawUrl);
    if (parsed.decision != null) return parsed.decision!;
    final host = _normalizeHost(parsed.uri!.host);

    if (kChallengeInfraDomains.any((d) => _matchesDomain(host, d))) {
      return const WebChallengeNavDecision.allow();
    }
    if (_targetHost.isNotEmpty &&
        (_matchesDomain(host, _targetHost) ||
            (_targetBaseDomain.isNotEmpty &&
                _matchesDomain(host, _targetBaseDomain)))) {
      return const WebChallengeNavDecision.allow();
    }
    if (allowedDomains.isNotEmpty && _matchesAnyDomain(host, allowedDomains)) {
      return const WebChallengeNavDecision.allow();
    }
    return WebChallengeNavDecision.block('已拦截越域导航请求: "$host"');
  }

  /// Convenience predicate for [evaluateNavigation].
  bool isNavigationAllowed(String rawUrl) => evaluateNavigation(rawUrl).allowed;

  /// Returns `true` only when cookies may be read for [rawUrl] (excludes
  /// third-party challenge infrastructure like `challenges.cloudflare.com`).
  bool isCookieOriginAllowed(String rawUrl) {
    final parsed = _parseStrictHttpsPublicUri(rawUrl);
    if (parsed.decision != null) return false;
    final host = _normalizeHost(parsed.uri!.host);
    if (kChallengeInfraDomains.any((d) => _matchesDomain(host, d))) {
      return false;
    }
    if (_targetHost.isNotEmpty &&
        (_matchesDomain(host, _targetHost) ||
            (_targetBaseDomain.isNotEmpty &&
                _matchesDomain(host, _targetBaseDomain)))) {
      return true;
    }
    return allowedDomains.isNotEmpty && _matchesAnyDomain(host, allowedDomains);
  }

  /// Sanitizes a `User-Agent` string against CRLF / control-byte injection.
  String sanitizeUserAgent(String rawUa) {
    final trimmed = rawUa.trim();
    if (trimmed.isEmpty ||
        trimmed.length > 2048 ||
        trimmed.contains('\r') ||
        trimmed.contains('\n') ||
        trimmed.contains('\u0000')) {
      return '';
    }
    return trimmed;
  }

  /// Filters and sanitizes captured Client Hints (`Sec-CH-UA*`) against a
  /// strict allowlist and CRLF / control-byte injection.
  static Map<String, String> sanitizeClientHints(Map<String, String> rawHints) {
    if (rawHints.isEmpty) return const {};
    final out = <String, String>{};
    for (final entry in rawHints.entries) {
      final canonical = kAllowedClientHintHeaders[entry.key.trim().toLowerCase()];
      if (canonical == null) continue;
      final value = entry.value.trim();
      if (value.isEmpty ||
          value.length > 1024 ||
          value.contains('\r') ||
          value.contains('\n') ||
          value.contains('\u0000') ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
        continue;
      }
      out[canonical] = value;
    }
    return out.isEmpty ? const {} : Map<String, String>.unmodifiable(out);
  }

  /// Sanitizes a `Cookie` header string, stripping attribute tokens and blocking
  /// CRLF / control-byte injection.
  String filterAndSanitizeCookieString(String rawCookie) {
    if (rawCookie.contains('\r') ||
        rawCookie.contains('\n') ||
        rawCookie.contains('\u0000')) {
      return '';
    }
    final jar = <String, String>{};
    for (final segment in rawCookie.split(';')) {
      final trimmed = segment.trim();
      if (trimmed.isEmpty) continue;
      final eqIdx = trimmed.indexOf('=');
      if (eqIdx <= 0) continue;
      final name = trimmed.substring(0, eqIdx).trim();
      final value = trimmed.substring(eqIdx + 1).trim();
      if (name.isEmpty ||
          name.length > 128 ||
          !_kCookieNameToken.hasMatch(name) ||
          _kCookieAttributeNames.contains(name.toLowerCase())) {
        continue;
      }
      if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) continue;
      jar[name] = '$name=$value';
    }
    final joined = jar.values.join('; ');
    if (joined.length <= kMaxChallengeCookieLength) return joined;
    // Over the header cap: keep the verification credentials first and
    // drop only the remaining pairs that no longer fit, instead of
    // discarding the whole string (which used to lose `cf_clearance`).
    final ordered = <String>[
      for (final name in kPriorityChallengeCookieNames)
        if (jar.containsKey(name)) jar[name]!,
      for (final entry in jar.entries)
        if (!kPriorityChallengeCookieNames.contains(entry.key)) entry.value,
    ];
    final kept = <String>[];
    var keptLength = 0;
    for (final pair in ordered) {
      final nextLength =
          kept.isEmpty ? pair.length : keptLength + 2 + pair.length;
      if (nextLength > kMaxChallengeCookieLength) continue;
      kept.add(pair);
      keptLength = nextLength;
    }
    return kept.join('; ');
  }

  /// Header-length cap applied to captured challenge cookies.
  static const int kMaxChallengeCookieLength = 2048;

  /// Verification credentials preserved first when truncating an
  /// over-long captured cookie string.
  static const List<String> kPriorityChallengeCookieNames = [
    'cf_clearance',
    '__cf_bm',
  ];

  /// Returns a defense-in-depth JS snippet blocking `window.open` popups and
  /// dangerous non-HTTPS link/location navigations inside Windows WebView2.
  String buildWindowsNavGuardScript() => '''
(() => {
  try {
    window.open = function() { return null; };
    document.addEventListener('click', function(ev) {
      const a = ev.target && ev.target.closest ? ev.target.closest('a[href]') : null;
      if (!a) return;
      const href = String(a.getAttribute('href') || '').trim();
      if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(href) && !/^https:/i.test(href)) {
        ev.preventDefault();
        ev.stopPropagation();
      }
    }, true);
  } catch (_) {}
})();
''';

  ({Uri? uri, WebChallengeNavDecision? decision}) _parseStrictHttpsPublicUri(
    String rawUrl,
  ) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      return (
        uri: null,
        decision: const WebChallengeNavDecision.block('导航 URL 为空'),
      );
    }
    if (_kControlOrSpace.hasMatch(trimmed) || _kEncodedControl.hasMatch(trimmed)) {
      return (
        uri: null,
        decision: const WebChallengeNavDecision.block('导航 URL 含控制字符或空白注入'),
      );
    }
    if (trimmed.contains(r'\') || trimmed.startsWith('//')) {
      return (
        uri: null,
        decision: const WebChallengeNavDecision.block('拦截反斜杠或协议相对 URL'),
      );
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) {
      return (
        uri: null,
        decision: const WebChallengeNavDecision.block('无效导航 URL'),
      );
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https') {
      return (
        uri: null,
        decision: WebChallengeNavDecision.block('人机验证仅允许 https:// 导航，已拦截 "$scheme:"'),
      );
    }
    if (uri.userInfo.isNotEmpty || _hasAuthorityAtSign(trimmed)) {
      return (
        uri: null,
        decision: const WebChallengeNavDecision.block('导航 URL 禁止内嵌认证凭据 (@)'),
      );
    }
    final host = _normalizeHost(uri.host);
    if (host.isEmpty || _isNonPublicHost(host)) {
      return (
        uri: null,
        decision: WebChallengeNavDecision.block('禁止在人机验证中访问内网或保留地址: "$host"'),
      );
    }
    return (uri: uri, decision: null);
  }

  static bool _hasAuthorityAtSign(String rawUrl) {
    final sep = rawUrl.indexOf('://');
    if (sep == -1) return false;
    final start = sep + 3;
    var end = rawUrl.length;
    for (final ch in const ['/', '?', '#']) {
      final idx = rawUrl.indexOf(ch, start);
      if (idx != -1 && idx < end) end = idx;
    }
    return rawUrl.substring(start, end).contains('@');
  }

  static List<String> _normalizeDomainList(List<String> domains) {
    final out = <String>[];
    for (final raw in domains) {
      final normalized = _normalizeHost(raw);
      if (normalized.isNotEmpty && !out.contains(normalized)) {
        out.add(normalized);
      }
    }
    return List<String>.unmodifiable(out);
  }

  static String _normalizeHost(String host) {
    var h = host.trim().toLowerCase();
    if (h.startsWith('[') && h.endsWith(']') && h.length >= 2) {
      h = h.substring(1, h.length - 1);
    }
    if (h.endsWith('.')) h = h.substring(0, h.length - 1);
    return h;
  }

  static String _deriveComparableBaseDomain(String host) {
    if (host.startsWith('www.') && host.length > 4) {
      final rest = host.substring(4);
      if (rest.contains('.')) return rest;
    }
    return host;
  }

  static bool _matchesAnyDomain(String host, List<String> domains) =>
      domains.any((d) => _matchesDomain(host, d));

  static bool _matchesDomain(String host, String allowed) =>
      host == allowed || host.endsWith('.$allowed');

  static bool _isNonPublicHost(String host) {
    if (host == 'localhost' ||
        host.endsWith('.localhost') ||
        host.endsWith('.local') ||
        host.endsWith('.internal') ||
        host.endsWith('.lan') ||
        host.endsWith('.home.arpa')) {
      return true;
    }
    if (RegExp(r'^(?:\d+|0x[0-9a-f]+)$', caseSensitive: false).hasMatch(host)) {
      return true;
    }
    final ip = InternetAddress.tryParse(host);
    if (ip == null) return false;
    final bytes = ip.rawAddress;
    if (bytes.length == 4) return _isBlockedIpv4(bytes);
    if (bytes.length == 16) {
      final isZeroPrefix = bytes.take(10).every((b) => b == 0);
      if (isZeroPrefix && bytes[10] == 0xff && bytes[11] == 0xff) {
        return _isBlockedIpv4(bytes.sublist(12, 16));
      }
      if (isZeroPrefix && bytes[10] == 0 && bytes[11] == 0) {
        final isLoopback = bytes.sublist(12, 15).every((b) => b == 0) && bytes[15] == 1;
        final isUnspec = bytes.sublist(12, 16).every((b) => b == 0);
        if (isLoopback || isUnspec) return true;
        return _isBlockedIpv4(bytes.sublist(12, 16));
      }
      if ((bytes[0] & 0xfe) == 0xfc) return true;
      if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) return true;
      if (bytes[0] == 0xff) return true;
      return false;
    }
    return true;
  }

  static bool _isBlockedIpv4(List<int> b) {
    final o0 = b[0];
    final o1 = b[1];
    if (o0 == 0 || o0 == 10 || o0 == 127) return true;
    if (o0 == 100 && o1 >= 64 && o1 <= 127) return true;
    if (o0 == 169 && o1 == 254) return true;
    if (o0 == 172 && o1 >= 16 && o1 <= 31) return true;
    if (o0 == 192 && o1 == 168) return true;
    if (o0 == 192 && o1 == 0 && (b[2] == 0 || b[2] == 2)) return true;
    if (o0 == 198 && (o1 == 18 || o1 == 19)) return true;
    return o0 >= 224;
  }
}
