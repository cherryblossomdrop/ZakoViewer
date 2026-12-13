import 'dart:convert';
import 'dart:isolate';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'jav_guru_dom_helpers.dart';

/// Stateless HTML & inline-script parser for `jav.guru` WordPress pages.
abstract final class JavGuruParser {
  static const String sourceId = JavGuruDomHelpers.sourceId;
  static const String defaultBaseUrl = JavGuruDomHelpers.defaultBaseUrl;

  static final _m3u8Regex = RegExp(
    r'''https?:\\/\\/[^\s"'<>\\]+?\.m3u8(?:\?[^\s"'<>\\]*)?|https?://[^\s"'<>\\]+?\.m3u8(?:\?[^\s"'<>\\]*)?''',
    caseSensitive: false,
  );
  static final _mp4Regex = RegExp(
    r'''https?:\\/\\/[^\s"'<>\\]+?\.mp4(?:\?[^\s"'<>\\]*)?|https?://[^\s"'<>\\]+?\.mp4(?:\?[^\s"'<>\\]*)?''',
    caseSensitive: false,
  );
  static final _localizedIframeRegex = RegExp(
    r'''(?:var|let|const)?\s*([A-Za-z0-9_$]+)\s*=\s*\{(?:[^{}]|\{[^{}]*\})*?["']iframe_url["']\s*:\s*["']([^"']+)["']''',
    caseSensitive: false,
    dotAll: true,
  );
  static final _iframeVarRegex = RegExp(r'''iframe_url\s*[:=]\s*['"]([^'"]+)['"]''', caseSensitive: false);
  static final _atobRegex = RegExp(r'''atob\(\s*['"]([A-Za-z0-9+/=_-]+)['"]\s*\)''', caseSensitive: false);
  static final _directMediaRegex = RegExp(r'\.(?:m3u8|mp4|webm|mkv|ts)(?:$|[?#&])', caseSensitive: false);
  static final _searchParamRe = RegExp(r'[?&][a-z]d=', caseSensitive: false);

  /// Detects Cloudflare human verification responses from status, headers, or HTML.
  static bool isCloudflareChallenge({
    required int? statusCode,
    required String body,
    Map<String, List<String>> headers = const {},
  }) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == 'cf-mitigated' &&
          entry.value.join(',').toLowerCase().contains('challenge')) {
        return true;
      }
    }
    final lower = body.toLowerCase();
    const markers = <String>[
      'cf-mitigated', 'just a moment', 'cf-turnstile', 'challenge-platform',
      '__cf_chl_', 'cf-browser-verification', 'attention required! | cloudflare',
      'enable javascript and cookies to continue',
    ];
    if ((statusCode == 403 || statusCode == 503) && markers.any(lower.contains)) return true;
    return lower.contains('<title>just a moment') ||
        lower.contains('window._cf_chl_opt') ||
        (lower.contains('cf-turnstile') && lower.contains('challenge-platform'));
  }

  /// Encodes a `jav.guru` URL or relative path into a route-safe `jg_` ID.
  static String encodeVideoId(String rawUrlOrPath) => JavGuruDomHelpers.encodeVideoId(rawUrlOrPath);

  /// Decodes a `jg_`-prefixed route ID back into its relative `jav.guru` path.
  static String decodeVideoPath(String id) => JavGuruDomHelpers.decodeVideoPath(id);

  /// Reconstructs the canonical detail page URL from a [VideoItem.id].
  static String buildDetailUrl(String id, {String baseUrl = defaultBaseUrl}) =>
      JavGuruDomHelpers.buildDetailUrl(id, baseUrl: baseUrl);

  static Future<List<VideoItem>> parseListAsync(String htmlString) =>
      Isolate.run(() => _parseListSync(htmlString));

  static Future<({List<VideoItem> items, bool hasNextPage})> parseListWithPaginationAsync(String htmlString) =>
      Isolate.run(() => _parseListWithPaginationSync(htmlString));

  static Future<
    ({
      List<VideoItem> items,
      bool hasNextPage,
      List<({String label, String slug})> categories,
      List<({String label, String slug})> tags,
    })
  >
  parseListWithTaxonomiesAsync(String htmlString) =>
      Isolate.run(() => _parseListWithTaxonomiesSync(htmlString));

  static Future<VideoItem?> parseDetailAsync(String id, String htmlString) =>
      Isolate.run(() => _parseDetailSync(id, htmlString));

  static List<VideoItem> _parseListSync(String htmlString) =>
      htmlString.trim().isEmpty ? const [] : _parseListDocItems(html_parser.parse(htmlString));

  static ({List<VideoItem> items, bool hasNextPage}) _parseListWithPaginationSync(String htmlString) {
    if (htmlString.trim().isEmpty) return (items: const [], hasNextPage: false);
    final doc = html_parser.parse(htmlString);
    final hasNext = doc.querySelector('a.next.page-numbers, .nav-previous a, link[rel="next"], a[rel="next"]') != null;
    return (items: _parseListDocItems(doc), hasNextPage: hasNext);
  }

  static ({
    List<VideoItem> items,
    bool hasNextPage,
    List<({String label, String slug})> categories,
    List<({String label, String slug})> tags,
  })
  _parseListWithTaxonomiesSync(String htmlString) {
    if (htmlString.trim().isEmpty) {
      return (
        items: const [],
        hasNextPage: false,
        categories: const [],
        tags: const [],
      );
    }
    final doc = html_parser.parse(htmlString);
    final hasNext = doc.querySelector('a.next.page-numbers, .nav-previous a, link[rel="next"], a[rel="next"]') != null;
    final taxonomies = JavGuruDomHelpers.extractTaxonomyLinks(doc.body);
    return (
      items: _parseListDocItems(doc),
      hasNextPage: hasNext,
      categories: taxonomies.categories,
      tags: taxonomies.tags,
    );
  }

  static List<VideoItem> _parseListDocItems(Document doc) {
    final articles = _extractArticleItems(doc.body);
    return articles.isNotEmpty ? articles : JavGuruDomHelpers.extractWppListFallback(doc.body);
  }

  static List<VideoItem> _extractArticleItems(Element? root) {
    if (root == null) return const [];
    var containers = root.querySelectorAll('article');
    if (containers.isEmpty) containers = root.querySelectorAll('.inside-article, .grid1, .post');

    final items = <VideoItem>[];
    final seenIds = <String>{};
    for (final node in containers) {
      final link = JavGuruDomHelpers.findPrimaryLink(node);
      final id = encodeVideoId(link?.attributes['href'] ?? '');
      if (id.isEmpty || !seenIds.add(id)) continue;

      final img = node.querySelector('.imgg img') ?? node.querySelector('img');
      final title = JavGuruDomHelpers.cleanText(
        node.querySelector('h2 a, h3 a, .entry-title a')?.text ??
            node.querySelector('h2, h3, .entry-title')?.text ??
            link?.attributes['title'] ??
            img?.attributes['alt'] ??
            link?.text ?? '',
      );
      if (title.isEmpty) continue;

      final publishDate = JavGuruDomHelpers.extractDate(node);
      final viewsLabel = JavGuruDomHelpers.extractViewsLabel(node);
      final tags = JavGuruDomHelpers.extractTags(
        node, selector: '.tags a, .cat-links a, a[rel="tag"], .grid4 a, .wp-tags a',
      );
      items.add(VideoItem(
        id: id, title: title, barcode: JavGuruDomHelpers.extractBarcode(title), author: '',
        viewsCount: JavGuruDomHelpers.parseViewsCount(viewsLabel), viewsLabel: viewsLabel,
        publishDate: publishDate, timestampDaysAgo: JavGuruDomHelpers.computeDaysAgo(publishDate),
        duration: '', sizeLabel: '', resolution: JavGuruDomHelpers.inferResolution(tags),
        category: tags.isNotEmpty ? tags.first : 'JavGuru', tags: tags,
        company: '', series: '', isVip: false, posterSeed: id.hashCode.abs(),
        coverUrl: JavGuruDomHelpers.resolveImageUrl(img), sourceId: sourceId,
      ));
    }
    return items;
  }

  static VideoItem? _parseDetailSync(String id, String htmlString) {
    if (htmlString.trim().isEmpty) return null;
    final doc = html_parser.parse(htmlString);
    final title = JavGuruDomHelpers.cleanText(
      doc.querySelector('h1.entry-title, h1.titl, h1')?.text ??
          doc.querySelector('meta[property="og:title"]')?.attributes['content'] ??
          doc.querySelector('title')?.text ?? '',
    );
    var coverUrl = JavGuruDomHelpers.resolveImageUrl(
      doc.querySelector('.large-screenimg img, .wp-post-image') ?? doc.querySelector('.entry-content img'),
    );
    if (coverUrl.isEmpty) {
      coverUrl = JavGuruDomHelpers.resolveUrl(
        doc.querySelector('meta[property="og:image"]')?.attributes['content'] ?? '',
      );
    }

    var barcode = JavGuruDomHelpers.extractBarcode(title);
    var company = '', series = '', author = '', duration = '';
    var publishDate = JavGuruDomHelpers.extractDate(doc.body);
    var viewsLabel = JavGuruDomHelpers.extractViewsLabel(doc.body, excludeSidebar: true);
    final tags = <String>{};

    const metaSelector = '.javstats li, .infoleft li, .inforight li, .entry-content li, .post-meta li';
    for (final li in doc.querySelectorAll(metaSelector)) {
      if (JavGuruDomHelpers.isInsideSidebar(li)) continue;
      final text = JavGuruDomHelpers.cleanText(li.text);
      final colonIdx = text.indexOf(':');
      if (colonIdx <= 0) continue;
      final label = text.substring(0, colonIdx).trim().toLowerCase();
      final value = text.substring(colonIdx + 1).trim();
      final links = li.querySelectorAll('a')
          .map((a) => JavGuruDomHelpers.cleanText(a.text)).where((s) => s.isNotEmpty).toList();
      final joined = links.isNotEmpty ? links.join(', ') : value;

      if (label.contains('code') || label.contains('id')) {
        if (barcode.isEmpty) barcode = JavGuruDomHelpers.extractBarcode(value);
      } else if (label.contains('studio') || label.contains('maker') || label.contains('label')) {
        if (company.isEmpty) company = joined;
      } else if (label.contains('series')) {
        if (series.isEmpty) series = joined;
      } else if (label.contains('actress') || label.contains('cast') || label.contains('star') || label.contains('actor')) {
        if (author.isEmpty) author = joined;
      } else if (label.contains('category') || label.contains('genre') || label.contains('tag')) {
        tags.addAll(links.isNotEmpty ? links : value.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty));
      } else if (label.contains('date') || label.contains('release')) {
        if (publishDate.isEmpty) publishDate = JavGuruDomHelpers.normalizeDate(value);
      } else if (label.contains('duration') || label.contains('runtime') || label.contains('length')) {
        if (duration.isEmpty) duration = value;
      } else if (label.contains('view')) {
        if (viewsLabel.isEmpty) viewsLabel = JavGuruDomHelpers.normalizeViewsLabel(value);
      }
    }

    tags.addAll(JavGuruDomHelpers.extractTags(
      doc.body,
      selector: '.cat-links a, .tags-links a, a[rel="tag"], a[href*="/tag/"], a[href*="/category/"]',
      excludeSidebar: true,
    ));
    if (author.isEmpty) {
      author = JavGuruDomHelpers.extractTags(doc.body, selector: 'a[href*="/actress/"]', excludeSidebar: true).join(', ');
    }
    if (company.isEmpty) {
      company = JavGuruDomHelpers.extractTags(
        doc.body, selector: 'a[href*="/maker/"], a[href*="/studio/"]', excludeSidebar: true,
      ).join(', ');
    }

    final streams = _extractStreams(doc, htmlString);
    if (title.isEmpty && coverUrl.isEmpty && streams.videoLines.isEmpty && streams.mp4Lines.isEmpty) return null;

    final normalizedDuration = DurationFormatter.format(duration);
    final tagList = List<String>.unmodifiable(tags);
    return VideoItem(
      id: id.startsWith(JavGuruDomHelpers.idPrefix) ? id : encodeVideoId(id),
      title: title.isNotEmpty ? title : id,
      barcode: barcode, author: author,
      viewsCount: JavGuruDomHelpers.parseViewsCount(viewsLabel), viewsLabel: viewsLabel,
      publishDate: publishDate, timestampDaysAgo: JavGuruDomHelpers.computeDaysAgo(publishDate),
      duration: normalizedDuration.isNotEmpty ? normalizedDuration : duration,
      sizeLabel: '', resolution: JavGuruDomHelpers.inferResolution(tagList),
      category: tagList.isNotEmpty ? tagList.first : 'JavGuru', tags: tagList,
      company: company, series: series, isVip: false, posterSeed: id.hashCode.abs(),
      comments: JavGuruDomHelpers.extractComments(doc), coverUrl: coverUrl,
      videoLines: streams.videoLines, mp4Lines: streams.mp4Lines, namedLines: streams.namedLines,
      relatedVideos: JavGuruDomHelpers.extractRelatedVideos(doc, articleFallback: _extractArticleItems),
      trendingVideos: JavGuruDomHelpers.extractTrendingVideos(doc),
      sourceId: sourceId,
    );
  }

  static ({List<String> videoLines, List<String> mp4Lines, List<VideoStreamLine> namedLines})
  _extractStreams(Document doc, String rawHtml) {
    final hls = <String>{}, mp4 = <String>{}, embeds = <String>{};
    void classifyUrl(String candidate, {bool allowEmbed = false}) {
      final cleaned = candidate.replaceAll(r'\/', '/').trim();
      if (!cleaned.startsWith('http://') && !cleaned.startsWith('https://')) return;
      final lower = cleaned.toLowerCase();
      final pathPart = Uri.tryParse(lower)?.path ?? lower;
      if (pathPart.endsWith('.m3u8') || lower.contains('.m3u8')) {
        hls.add(cleaned);
      } else if (pathPart.endsWith('.mp4') || lower.contains('.mp4')) {
        mp4.add(cleaned);
      } else if (allowEmbed && !_isIgnoredEmbedUrl(lower, pathPart)) {
        embeds.add(cleaned);
      }
    }

    final buf = StringBuffer(rawHtml);
    for (final script in doc.querySelectorAll('script')) {
      if (script.text.isNotEmpty) buf.writeln(script.text);
    }
    final corpus = buf.toString();
    for (final m in _m3u8Regex.allMatches(corpus)) { classifyUrl(m.group(0) ?? ''); }
    for (final m in _mp4Regex.allMatches(corpus)) { classifyUrl(m.group(0) ?? ''); }
    for (final m in _iframeVarRegex.allMatches(corpus)) {
      final url = _decodeIframeValue(m.group(1) ?? '');
      if (url != null) classifyUrl(url, allowEmbed: true);
    }
    for (final m in _atobRegex.allMatches(corpus)) {
      final decoded = _tryDecodeBase64(m.group(1) ?? '');
      if (decoded != null) classifyUrl(decoded, allowEmbed: true);
    }
    for (final s in doc.querySelectorAll('video source, source')) { classifyUrl(s.attributes['src'] ?? ''); }
    for (final f in doc.querySelectorAll('iframe')) { classifyUrl(f.attributes['src'] ?? '', allowEmbed: true); }

    final buttonLines = _extractNamedStreamButtons(doc, corpus);
    if (buttonLines.isNotEmpty) {
      return (
        videoLines: List<String>.unmodifiable([for (final l in buttonLines) l.url]),
        mp4Lines: List<String>.unmodifiable(mp4.toList()),
        namedLines: List<VideoStreamLine>.unmodifiable(buttonLines),
      );
    }

    final resolvedUrls = hls.isNotEmpty ? hls.toList() : (mp4.isEmpty ? embeds.toList() : const <String>[]);
    final fallbackNamed = [
      for (var i = 0; i < resolvedUrls.length; i++)
        VideoStreamLine(
          name: _inferStreamName(resolvedUrls[i], i),
          url: resolvedUrls[i],
          isEmbed: !_isDirectMediaUrl(resolvedUrls[i]),
        ),
    ];
    return (
      videoLines: List<String>.unmodifiable(resolvedUrls),
      mp4Lines: List<String>.unmodifiable(mp4.toList()),
      namedLines: List<VideoStreamLine>.unmodifiable(fallbackNamed),
    );
  }

  static List<VideoStreamLine> _extractNamedStreamButtons(Document doc, String corpus) {
    final localizedMap = <String, String>{};
    final orderedIframeUrls = <String>[];
    for (final m in _localizedIframeRegex.allMatches(corpus)) {
      final key = (m.group(1) ?? '').trim();
      final decoded = _decodeIframeValue(m.group(2) ?? '');
      if (decoded == null) continue;
      final lower = decoded.toLowerCase();
      if (_isIgnoredEmbedUrl(lower, Uri.tryParse(lower)?.path ?? lower)) continue;
      if (key.isNotEmpty) localizedMap[key] = decoded;
      if (!orderedIframeUrls.contains(decoded)) orderedIframeUrls.add(decoded);
    }
    for (final m in _iframeVarRegex.allMatches(corpus)) {
      final decoded = _decodeIframeValue(m.group(1) ?? '');
      if (decoded != null && !orderedIframeUrls.contains(decoded)) {
        final lower = decoded.toLowerCase();
        if (!_isIgnoredEmbedUrl(lower, Uri.tryParse(lower)?.path ?? lower)) orderedIframeUrls.add(decoded);
      }
    }

    final anchors = doc.querySelectorAll(
      '.wp-btn-iframe__shortcode, a[data-localize], a[data-iframe-url], #section-li a, .jav-player a',
    );
    final entries = <({String label, String? url, bool isShortcode})>[];
    final usedUrls = <String>{};
    for (final btn in anchors) {
      final label = JavGuruDomHelpers.cleanText(btn.text);
      final href = (btn.attributes['href'] ?? '').trim();
      if (_isDownloadButton(label, href)) continue;

      final locKey = (btn.attributes['data-localize'] ?? '').trim();
      var url = locKey.isNotEmpty ? localizedMap[locKey] : null;
      url ??= _decodeIframeValue(
        btn.attributes['data-iframe-url'] ?? btn.attributes['data-src'] ?? btn.attributes['data-url'] ?? '',
      );
      final isShortcode = btn.classes.contains('wp-btn-iframe__shortcode');
      if (url == null && !isShortcode && href.startsWith('http')) {
        final lower = href.toLowerCase();
        final isJavGuruNav = lower.contains('jav.guru/') &&
            !lower.contains('/search/') &&
            !lower.contains('/searcho/') &&
            !_searchParamRe.hasMatch(lower);
        if (!_isIgnoredEmbedUrl(lower, Uri.tryParse(lower)?.path ?? lower) && !isJavGuruNav) url = href;
      }
      if (url == null && !isShortcode) continue;
      if (url != null) usedUrls.add(url);
      entries.add((label: label, url: url, isShortcode: isShortcode));
    }

    final remaining = [for (final u in orderedIframeUrls) if (!usedUrls.contains(u)) u];
    var remIdx = 0;
    final lines = <VideoStreamLine>[];
    final seenUrls = <String>{};
    for (final entry in entries) {
      final url = entry.url ?? (remIdx < remaining.length ? remaining[remIdx++] : null);
      if (url == null || !seenUrls.add(url)) continue;
      final name = entry.label.isNotEmpty ? entry.label : _inferStreamName(url, lines.length);
      lines.add(VideoStreamLine(name: name, url: url, isEmbed: !_isDirectMediaUrl(url)));
    }
    return lines;
  }

  static bool _isDownloadButton(String label, String href) {
    final l = label.toLowerCase(), h = href.toLowerCase();
    if (l.startsWith('download')) return true;
    const hosts = [
      'k2s', 'keep2share', 'rapidgator', 'rg.to', 'katfile', 'nitroflare',
      'turbobit', 'filejoker', 'ddownload', 'fikper', 'mexashare', 'rosefile',
    ];
    return hosts.any((t) => l.contains(t) || h.contains(t));
  }

  static String? _decodeIframeValue(String raw) {
    final val = raw.replaceAll(r'\/', '/').trim();
    if (val.isEmpty) return null;
    if (val.startsWith('http://') || val.startsWith('https://')) return val;
    if (val.startsWith('/')) return JavGuruDomHelpers.resolveUrl(val);
    return _tryDecodeBase64(val);
  }

  static bool _isDirectMediaUrl(String url) {
    final uri = Uri.tryParse(url);
    return _directMediaRegex.hasMatch(uri != null ? '${uri.path}?${uri.query}' : url);
  }

  static String _inferStreamName(String url, int index) {
    final lower = url.toLowerCase();
    final host = (Uri.tryParse(url)?.host ?? url).toLowerCase();
    if (const [
      'streamsb', 'sbembed', 'streamwish', 'hlswish',
      'javsw', 'sfastwish', 'javclan', 'streamhg',
    ].any(host.contains)) {
      return 'STREAM SB';
    }
    if (host.contains('voe')) return 'STREAM VO';
    if (host.contains('lulu') || host.contains('streamhihi')) return 'STREAM LU';
    if (host.contains('vidhide') || host.contains('earnvids') || host.contains('vidara')) return 'STREAM VI';
    if (const ['dood', 'd000', 'ds2play', 'playmogo', 'vide0'].any(host.contains)) return 'STREAM DD';
    if (host.contains('maxstream') || lower.contains('stream jk')) return 'STREAM JK';
    if (host.contains('streamtape')) return 'STREAM ST';
    if (host.contains('mixdrop')) return 'STREAM MD';
    return 'STREAM ${index + 1}';
  }

  static bool _isIgnoredEmbedUrl(String lowerUrl, String pathPart) {
    if (RegExp(r'\.(jpe?g|png|gif|webp|svg|ico|css|js|woff2?)(\?|$)').hasMatch(pathPart)) return true;
    const blockedTokens = <String>[
      'about:blank', 'doubleclick', 'googlesyndication', 'googletagmanager',
      'google-analytics', 'adservice', 'adsystem', 'popads', 'exoclick',
      'juicyads', 'trafficjunky', 'disqus', 'wp-comments',
      'facebook.com/plugins', 'twitter.com/widgets', '/ads/', '/tracker', '/beacon',
    ];
    return blockedTokens.any(lowerUrl.contains);
  }

  static String? _tryDecodeBase64(String input) {
    final normalized = input.replaceAll('-', '+').replaceAll('_', '/').trim();
    if (normalized.length < 8) return null;
    final padded = normalized.padRight((normalized.length + 3) ~/ 4 * 4, '=');
    try {
      final text = utf8.decode(base64Decode(padded), allowMalformed: true).trim();
      if (text.startsWith('http://') || text.startsWith('https://')) return text;
      if (text.startsWith('/') && !text.contains(RegExp(r'\s'))) return JavGuruDomHelpers.resolveUrl(text);
      return null;
    } catch (_) {
      return null;
    }
  }
}
