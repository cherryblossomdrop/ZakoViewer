import 'js_output_sanitizer.dart';

/// Per-plugin isolated in-memory cookie jar (never persisted or shared across plugins).
///
/// Parent-domain matching mirrors [buildCookieHeader]: a cookie stored for a
/// domain is sent to that domain and its subdomains, with more specific
/// (longer) domains overriding parent values for the same cookie name.
class JsMemoryCookieJar {
  final Map<String, Map<String, String>> _cookiesByHost = {};

  void storeFromHeaders(String host, List<String> setCookieHeaders) {
    if (setCookieHeaders.isEmpty) return;
    final jar = _jarFor(host);
    if (jar == null) return;
    for (final rawHeader in setCookieHeaders) {
      _applyPair(jar, rawHeader.split(';').first);
    }
  }

  void storeCookieHeader(String host, String cookieHeader) {
    if (cookieHeader.trim().isEmpty) return;
    final jar = _jarFor(host);
    if (jar == null) return;
    for (final part in cookieHeader.split(';')) {
      _applyPair(jar, part);
    }
  }

  void storeCookieHeaderForDomains(
    Iterable<String> domains,
    String cookieHeader,
  ) {
    if (cookieHeader.trim().isEmpty) return;
    for (final domain in domains) {
      final normalized = normalizeHost(domain);
      if (normalized.isNotEmpty) {
        storeCookieHeader(normalized, cookieHeader);
      }
    }
  }

  String buildCookieHeader(String host) {
    final normalizedHost = normalizeHost(host);
    if (normalizedHost.isEmpty || _cookiesByHost.isEmpty) return '';
    final matchingHosts = <String>[
      for (final domain in _cookiesByHost.keys)
        if (normalizedHost == domain || normalizedHost.endsWith('.$domain'))
          domain,
    ]..sort((a, b) => a.length.compareTo(b.length));
    if (matchingHosts.isEmpty) return '';
    final merged = <String, String>{};
    for (final domain in matchingHosts) {
      final entries = _cookiesByHost[domain];
      if (entries != null) merged.addAll(entries);
    }
    if (merged.isEmpty) return '';
    return merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  void clear() => _cookiesByHost.clear();

  Map<String, String>? _jarFor(String host) {
    final normalizedHost = normalizeHost(host);
    if (normalizedHost.isEmpty) return null;
    return _cookiesByHost.putIfAbsent(normalizedHost, () => <String, String>{});
  }

  static void _applyPair(Map<String, String> jar, String rawPair) {
    final trimmed = rawPair.trim();
    final eqIdx = trimmed.indexOf('=');
    if (eqIdx <= 0) return;
    final name = trimmed.substring(0, eqIdx).trim();
    final value = trimmed.substring(eqIdx + 1).trim();
    if (name.isEmpty) return;
    if (value.isEmpty) {
      jar.remove(name);
    } else {
      jar[name] = value;
    }
  }
}
