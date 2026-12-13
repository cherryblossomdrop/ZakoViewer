import 'dart:convert';

import 'package:html/parser.dart' as html_parser;

import '../../../../core/network/network_client_provider.dart';

/// Pure stateless embed-page & redirector decoding helpers for [JavGuruStreamResolver].
abstract final class JavGuruEmbedDecoders {
  static final _cfgBlockRe = RegExp(
    r'window\.cfg\s*=\s*\{([^}]*)\}',
    caseSensitive: false,
    dotAll: true,
  );
  static final _cfgCidRe = RegExp(r'''['"]?cid['"]?\s*:\s*['"]([^'"]+)['"]''');
  static final _cfgBaseRe = RegExp(r'''['"]?base['"]?\s*:\s*['"]([^'"]+)['"]''');
  static final _cfgRtypeRe = RegExp(r'''['"]?rtype['"]?\s*:\s*['"]([^'"]+)['"]''');
  static final _cfgKeysRe = RegExp(
    r'''['"]?keys['"]?\s*:\s*\[([^\]]*)\]''',
    dotAll: true,
  );
  static final _quotedTokenRe = RegExp(r'''['"]([^'"]+)['"]''');

  static final _voeScriptRe = RegExp(
    r'''<script[^>]*type=["']application/json["'][^>]*>\s*\[\s*"([^"]+)"\s*\]\s*</script>''',
    caseSensitive: false,
    dotAll: true,
  );
  static final _voeJunkRe = RegExp(r'@\$|\^\^|~@|%\?|\*~|!!|#&');

  static final _hlsKeyRe = RegExp(
    r'''["']hls(?:4|3|2)?["']\s*:\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final _jwFileRe = RegExp(
    r'''file\s*:\s*['"](https?://[^'"]+\.(?:m3u8|mp4)[^'"]*)['"]''',
    caseSensitive: false,
  );
  static final _sourcesRe = RegExp(
    r'''sources\s*:\s*\[\s*\{[^}]*?['"]?(?:file|src)['"]?\s*:\s*['"](https?://[^'"]+)['"]''',
    caseSensitive: false,
  );
  static final _directUrlRe = RegExp(
    r'''https?:\\/\\/[^\s"'<>\\]+?\.(?:m3u8|mp4)(?:\?[^\s"'<>\\]*)?|https?://[^\s"'<>\\]+?\.(?:m3u8|mp4)(?:\?[^\s"'<>\\]*)?''',
    caseSensitive: false,
  );
  static final _relM3u8Re = RegExp(
    r'''['"](/[^"'\s<>]+\.m3u8(?:\?[^"'\s<>]*)?)['"]''',
    caseSensitive: false,
  );
  static final _durationRe = RegExp(
    r'''["']?duration["']?\s*:\s*["']?(\d+(?:\.\d+)?)["']?''',
    caseSensitive: false,
  );
  static final _tapeRe = RegExp(
    r'''(?:ideoolink|norobotlink)[^;\n]*?get_video\?([^'"\s<]+)''',
    caseSensitive: false,
  );
  static final _getVideoRe = RegExp(
    r'''get_video\?(id=[^'"\s<&]+(?:&[^'"\s<]+)?)''',
    caseSensitive: false,
  );
  static final _packerStartRe = RegExp(
    r'eval\s*\(\s*function\s*\(\s*p\s*,\s*a\s*,\s*c\s*,\s*k\s*,\s*e',
  );
  static final _packerCallRe = RegExp(r'\}\s*\(');

  /// Rejects ad/decoy/test media URLs embedded by third-party players.
  static bool isIgnoredMediaUrl(String url) {
    final lower = url.toLowerCase();
    return lower.contains('blank.mp4') ||
        lower.contains('/ads/') ||
        lower.contains('test-videos.co.uk') ||
        lower.contains('bigbuckbunny') ||
        lower.contains('preroll') ||
        lower.contains('vast');
  }

  static bool looksPlayable(String url) {
    final lower = url.toLowerCase();
    return isHttpUrl(url) &&
        (lower.contains('.m3u8') || lower.contains('.mp4')) &&
        !isIgnoredMediaUrl(lower);
  }

  /// Extracts `/searcho/` `window.cfg = { cid, base, rtype, keys }` redirect URL
  /// by concatenating and reversing `<div id="<cid>" data-...>` attribute values.
  static String? extractCfgRedirectUrl(String currentUrl, String html) {
    final cfgMatch = _cfgBlockRe.firstMatch(html);
    if (cfgMatch == null) return null;
    final cfgBody = cfgMatch.group(1) ?? '';
    final cid = _cfgCidRe.firstMatch(cfgBody)?.group(1)?.trim() ?? '';
    final base = _cfgBaseRe.firstMatch(cfgBody)?.group(1)?.trim() ?? '';
    final rtype = _cfgRtypeRe.firstMatch(cfgBody)?.group(1)?.trim() ?? '';
    final keysBody = _cfgKeysRe.firstMatch(cfgBody)?.group(1) ?? '';
    final keys = [
      for (final m in _quotedTokenRe.allMatches(keysBody))
        if ((m.group(1) ?? '').trim().isNotEmpty) m.group(1)!.trim(),
    ];
    if (cid.isEmpty || base.isEmpty || rtype.isEmpty || keys.isEmpty) return null;

    final doc = html_parser.parse(html);
    final el = doc.getElementById(cid);
    if (el == null) return null;

    final tokenBuf = StringBuffer();
    for (final k in keys) {
      final val = el.attributes[k];
      if (val != null && val.isNotEmpty) tokenBuf.write(val);
    }
    final fullToken = tokenBuf.toString().trim();
    if (fullToken.isEmpty) return null;

    final reversed = fullToken.split('').reversed.join();
    final resolvedBase = Uri.tryParse(currentUrl)?.resolve(base).toString() ?? base;
    final sep = resolvedBase.contains('?') ? '&' : '?';
    final nextUrl = '$resolvedBase$sep${rtype}r=$reversed';
    return isHttpUrl(nextUrl) ? nextUrl : null;
  }

  /// Decodes VOE obfuscated `<script type="application/json">["..."]</script>` payloads.
  static String? decodeVoeEmbedStream(String html) {
    for (final match in _voeScriptRe.allMatches(html)) {
      final rawPayload = (match.group(1) ?? '').trim();
      if (rawPayload.isEmpty) continue;
      try {
        final rot13 = _applyRot13(rawPayload);
        final stripped = rot13.replaceAll(_voeJunkRe, '');
        final firstDecoded = utf8.decode(base64Decode(_padBase64(stripped)));
        final shifted = String.fromCharCodes([
          for (final unit in firstDecoded.codeUnits) unit - 3,
        ]);
        final reversed = shifted.split('').reversed.join();
        final jsonText = utf8.decode(base64Decode(_padBase64(reversed)));
        final parsed = jsonDecode(jsonText);
        if (parsed is Map) {
          for (final key in const ['source', 'file', 'hls']) {
            final rawUrl = parsed[key];
            if (rawUrl is String) {
              final cleaned = rawUrl.replaceAll(r'\/', '/').trim();
              if (isHttpUrl(cleaned) && !isIgnoredMediaUrl(cleaned)) return cleaned;
            }
          }
        }
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  /// Matches `hls*` keys (preferring full `http(s)://` URLs before relative paths),
  /// PlayerJS/JWPlayer `file`/`sources`, direct `.m3u8`/`.mp4` URLs, and relative `.m3u8`.
  static String? matchDirectOrJsonStream(String corpus, String embedOrigin) {
    final hlsMatches = _hlsKeyRe.allMatches(corpus).toList();
    for (final m in hlsMatches) {
      final rawVal = (m.group(1) ?? '').replaceAll(r'\/', '/').trim();
      final decoded = isHttpUrl(rawVal) ? rawVal : _tryBase64Url(rawVal);
      if (decoded != null && looksPlayable(decoded)) return decoded;
    }
    for (final m in hlsMatches) {
      final rawVal = (m.group(1) ?? '').replaceAll(r'\/', '/').trim();
      String? candidate;
      if (rawVal.startsWith('//')) {
        candidate = 'https:$rawVal';
      } else if (rawVal.startsWith('/')) {
        candidate = '$embedOrigin$rawVal';
      }
      if (candidate != null && looksPlayable(candidate)) return candidate;
    }
    for (final regex in [_jwFileRe, _sourcesRe, _directUrlRe]) {
      for (final m in regex.allMatches(corpus)) {
        final candidate = m.group(regex == _directUrlRe ? 0 : 1);
        if (candidate == null) continue;
        final cleaned = candidate.replaceAll(r'\/', '/').trim();
        if (isHttpUrl(cleaned) && !isIgnoredMediaUrl(cleaned)) return cleaned;
      }
    }
    for (final m in _relM3u8Re.allMatches(corpus)) {
      final rel = m.group(1);
      if (rel == null || rel.isEmpty) continue;
      final candidate = '$embedOrigin$rel';
      if (!isIgnoredMediaUrl(candidate)) return candidate;
    }
    return null;
  }

  static String? matchStreamtape(String corpus, String embedOrigin) {
    final match = _tapeRe.firstMatch(corpus)?.group(1) ??
        _getVideoRe.firstMatch(corpus)?.group(1);
    if (match == null || match.isEmpty) return null;
    final cleanQuery = match.replaceAll(RegExp(r'''['"+]'''), '');
    return cleanQuery.contains('id=') ? '$embedOrigin/get_video?$cleanQuery' : null;
  }

  static double? extractEmbedDurationSeconds(String corpus) {
    final raw = _durationRe.firstMatch(corpus)?.group(1);
    if (raw == null) return null;
    final parsed = double.tryParse(raw);
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  /// Unpacks Dean Edwards `eval(function(p,a,c,k,e,d){...}(...))` blocks (base 10..62),
  /// supporting both `,0,{}` tails and bare `.split('|'))` tails (e.g. `maxstream.org`).
  static List<String> unpackPackerBlocks(String html) {
    final results = <String>[];
    var searchStart = 0;
    while (true) {
      final startMatch = _packerStartRe.firstMatch(html.substring(searchStart));
      if (startMatch == null) break;
      final markerEnd = searchStart + startMatch.end;
      final callMatch = _packerCallRe.firstMatch(html.substring(markerEnd));
      if (callMatch == null) break;
      var cursor = markerEnd + callMatch.end;
      final payload = _readQuotedString(html, cursor);
      if (payload == null) {
        searchStart = cursor;
        continue;
      }
      cursor = payload.nextIndex;
      final tail = html.substring(cursor, (cursor + 64).clamp(cursor, html.length));
      final numMatch = RegExp(r'^\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*').firstMatch(tail);
      if (numMatch != null) {
        final radix = int.tryParse(numMatch.group(1)!) ?? 36;
        final count = int.tryParse(numMatch.group(2)!) ?? 0;
        final sym = _readQuotedString(html, cursor + numMatch.end);
        if (sym != null && radix >= 10 && radix <= 62 && count >= 0) {
          final afterSym = html.substring(
            sym.nextIndex,
            (sym.nextIndex + 32).clamp(sym.nextIndex, html.length),
          );
          if (RegExp(r'''^\s*\.split\(\s*['"]\|['"]\s*\)''').hasMatch(afterSym)) {
            results.add(_unpackPayload(payload.value, radix, sym.value.split('|')));
            cursor = sym.nextIndex;
          }
        }
      }
      searchStart = cursor;
    }
    return results;
  }

  static String _applyRot13(String input) {
    return String.fromCharCodes(input.codeUnits.map((c) {
      if (c >= 65 && c <= 90) return ((c - 65 + 13) % 26) + 65;
      if (c >= 97 && c <= 122) return ((c - 97 + 13) % 26) + 97;
      return c;
    }));
  }

  static String _padBase64(String raw) {
    final cleaned = raw.replaceAll('-', '+').replaceAll('_', '/').trim();
    return cleaned.padRight((cleaned.length + 3) ~/ 4 * 4, '=');
  }

  static String? _tryBase64Url(String raw) {
    final cleaned = raw.replaceAll('-', '+').replaceAll('_', '/').trim();
    if (cleaned.length < 8) return null;
    try {
      final decoded = utf8.decode(base64Decode(_padBase64(cleaned)), allowMalformed: true).trim();
      return isHttpUrl(decoded) ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  static ({String value, int nextIndex})? _readQuotedString(String src, int start) {
    var i = start;
    while (i < src.length && src[i].trim().isEmpty) {
      i++;
    }
    if (i >= src.length) return null;
    final quote = src[i];
    if (quote != "'" && quote != '"') return null;
    final buf = StringBuffer();
    i++;
    while (i < src.length) {
      final ch = src[i];
      if (ch == r'\' && i + 1 < src.length) {
        final next = src[i + 1];
        if (next == quote || next == r'\' || next == '/') {
          buf.write(next);
        } else {
          buf..write(ch)..write(next);
        }
        i += 2;
        continue;
      }
      if (ch == quote) return (value: buf.toString(), nextIndex: i + 1);
      buf.write(ch);
      i++;
    }
    return null;
  }

  static String _unpackPayload(String payload, int radix, List<String> symtab) {
    final lookup = <String, String>{};
    for (var i = 0; i < symtab.length; i++) {
      if (symtab[i].isNotEmpty) lookup[_encodeBase(i, radix)] = symtab[i];
    }
    return payload.replaceAllMapped(
      RegExp(r'\b([0-9A-Za-z]+)\b'),
      (m) => lookup[m.group(1)!] ?? m.group(0)!,
    );
  }

  static String _encodeBase(int value, int radix) {
    const digits = '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
    final prefix = value < radix ? '' : _encodeBase(value ~/ radix, radix);
    final rem = value % radix;
    return '$prefix${rem > 35 ? String.fromCharCode(rem + 29) : digits[rem]}';
  }
}
