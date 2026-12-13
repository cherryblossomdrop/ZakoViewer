import 'dart:convert';

import 'package:html/dom.dart';

import 'package:zako_viewer/data/models/models_api.dart';

/// Shared DOM, URL, ID, and metadata extraction helpers for `jav.guru` HTML.
abstract final class JavGuruDomHelpers {
  static const String sourceId = 'javguru';
  static const String defaultBaseUrl = 'https://jav.guru';
  static const String idPrefix = 'jg_';
  static const String b64Prefix = 'b64_';

  static final barcodeRegex = RegExp(r'\b((?=[A-Za-z0-9]*[A-Za-z])[A-Za-z0-9]{2,8}-\d{2,6})\b');
  static final dateRegex = RegExp(r'\b(\d{4}[-/]\d{1,2}[-/]\d{1,2})\b');
  static final yearRegex = RegExp(r'\b(19\d{2}|20\d{2})\b');
  static final viewsRegex = RegExp(r'(\d[\d,.]*\s*[KkMm]?\s*views?)', caseSensitive: false);

  /// Encodes a `jav.guru` URL or relative path into a route-safe `jg_` ID.
  static String encodeVideoId(String rawUrlOrPath) {
    final normalized = extractRelativePath(rawUrlOrPath);
    if (normalized.isEmpty) return '';
    final isSimple = !normalized.contains('/') &&
        !normalized.startsWith(b64Prefix) &&
        RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(normalized);
    if (isSimple) return '$idPrefix$normalized';
    final b64 = base64UrlEncode(utf8.encode(normalized)).replaceAll('=', '');
    return '$idPrefix$b64Prefix$b64';
  }

  /// Decodes a `jg_`-prefixed route ID back into its relative `jav.guru` path.
  static String decodeVideoPath(String id) {
    var raw = id.trim();
    if (raw.startsWith(idPrefix)) raw = raw.substring(idPrefix.length);
    if (raw.startsWith(b64Prefix)) {
      final b64 = raw.substring(b64Prefix.length);
      final padded = b64.padRight((b64.length + 3) ~/ 4 * 4, '=');
      try {
        return utf8.decode(base64Url.decode(padded)).replaceAll(RegExp(r'^/+|/+$'), '');
      } catch (_) {
        return raw;
      }
    }
    return raw.replaceAll(RegExp(r'^/+|/+$'), '');
  }

  /// Reconstructs the canonical detail page URL from a [VideoItem.id].
  static String buildDetailUrl(String id, {String baseUrl = defaultBaseUrl}) {
    final trimmed = id.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) return trimmed;
    final cleanBase = baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;
    final relPath = decodeVideoPath(trimmed);
    return relPath.isEmpty ? '$cleanBase/' : '$cleanBase/$relPath/';
  }

  static String extractRelativePath(String rawUrlOrPath) {
    final trimmed = rawUrlOrPath.trim();
    if (trimmed.isEmpty || trimmed == '#') return '';
    final uri = Uri.tryParse(trimmed);
    return (uri != null ? uri.path : trimmed).replaceAll(RegExp(r'^/+|/+$'), '');
  }

  static Element? findPrimaryLink(Element container) {
    final preferred = container.querySelector(
      'a.related-title, a.thumbnail, h2 a, h3 a, .entry-title a, .grid1 a, .imgg a',
    );
    if (preferred != null && (preferred.attributes['href'] ?? '').trim().isNotEmpty) return preferred;
    for (final anchor in container.querySelectorAll('a[href]')) {
      final href = (anchor.attributes['href'] ?? '').trim();
      if (href.isEmpty ||
          href.startsWith('#') ||
          href.contains('/category/') ||
          href.contains('/tag/') ||
          href.contains('/actress/')) {
        continue;
      }
      return anchor;
    }
    return container.querySelector('a[href]');
  }

  static String resolveImageUrl(Element? img) {
    if (img == null) return '';
    for (final attr in const ['data-src', 'data-lazy-src', 'data-original', 'src']) {
      final url = resolveUrl(img.attributes[attr] ?? '');
      if (url.isNotEmpty && !url.startsWith('data:image/')) return url;
    }
    return '';
  }

  /// Selects the highest-resolution URL from `srcset` / `data-srcset`, falling back to [resolveImageUrl].
  static String resolveBestImageUrl(Element? img) {
    if (img == null) return '';
    for (final attr in const ['srcset', 'data-srcset']) {
      final srcset = (img.attributes[attr] ?? '').trim();
      if (srcset.isEmpty) continue;
      final candidates = srcset.split(RegExp(r',\s*(?=(?:https?:)?//|/)'));
      var bestUrl = '';
      var bestWeight = -1.0;
      for (final rawEntry in candidates) {
        final entry = rawEntry.trim();
        if (entry.isEmpty) continue;
        final match = RegExp(r'^(.+?)(?:\s+(\d+(?:\.\d+)?)([wx]))?$').firstMatch(entry);
        final resolved = resolveUrl((match?.group(1) ?? entry).trim());
        if (resolved.isEmpty || resolved.startsWith('data:image/')) continue;
        var weight = 1.0;
        if (match?.group(2) != null) {
          final numVal = double.tryParse(match!.group(2)!) ?? 1.0;
          weight = match.group(3) == 'w' ? numVal : numVal * 1000.0;
        }
        if (weight >= bestWeight) {
          bestWeight = weight;
          bestUrl = resolved;
        }
      }
      if (bestUrl.isNotEmpty) return bestUrl;
    }
    return resolveImageUrl(img);
  }

  static String resolveUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('//')) return 'https:$trimmed';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) return trimmed;
    return trimmed.startsWith('/') ? '$defaultBaseUrl$trimmed' : '$defaultBaseUrl/$trimmed';
  }

  static String extractBarcode(String text) =>
      barcodeRegex.firstMatch(text)?.group(1)?.toUpperCase() ?? '';

  static String extractDate(Element? root) {
    if (root == null) return '';
    final timeEl = root.querySelector('time, .entry-date, .date, .post-date');
    final dtAttr = normalizeDate(timeEl?.attributes['datetime'] ?? '');
    if (dtAttr.isNotEmpty) return dtAttr;
    return normalizeDate(timeEl?.text ?? root.querySelector('.grid3')?.text ?? '');
  }

  static String normalizeDate(String raw) =>
      dateRegex.firstMatch(raw)?.group(1)?.replaceAll('/', '-') ?? '';

  static int computeDaysAgo(String dateStr) {
    final parsed = DateTime.tryParse(dateStr);
    if (parsed == null) return 0;
    final diff = DateTime.now().difference(parsed).inDays;
    return diff < 0 ? 0 : diff;
  }

  static String normalizeViewsLabel(String raw) {
    var s = cleanText(raw);
    if (s.isEmpty) return '';
    final m = viewsRegex.firstMatch(s);
    if (m != null) s = m.group(1) ?? s;
    s = s.replaceAll(RegExp(r'\s*views?$', caseSensitive: false), '').trim();
    return s.replaceAllMapped(RegExp(r'(\d)\s*([km])$', caseSensitive: false), (match) {
      return '${match.group(1)}${match.group(2)!.toUpperCase()}';
    });
  }

  static String extractViewsLabel(Element? root, {bool excludeSidebar = false}) {
    if (root == null) return '';
    for (final el in root.querySelectorAll('.views, .post-views, .view-count')) {
      if (excludeSidebar && isInsideSidebar(el)) continue;
      final normalized = normalizeViewsLabel(el.text);
      if (normalized.isNotEmpty) return normalized;
    }
    for (final el in root.querySelectorAll('.javstats, .grid3, .entry-meta')) {
      if (excludeSidebar && isInsideSidebar(el)) continue;
      final match = viewsRegex.firstMatch(el.text)?.group(1);
      if (match != null && match.isNotEmpty) return normalizeViewsLabel(match);
    }
    return '';
  }

  static int parseViewsCount(String label) {
    final lower = label.toLowerCase().replaceAll(',', '');
    final match = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(lower);
    if (match == null) return 0;
    final value = double.tryParse(match.group(1)!) ?? 0;
    if (lower.contains('m')) return (value * 1000000).round();
    if (lower.contains('k')) return (value * 1000).round();
    return value.round();
  }

  static List<String> extractTags(
    Element? root, {
    required String selector,
    bool excludeSidebar = false,
  }) {
    if (root == null) return const [];
    final result = <String>[];
    final seen = <String>{};
    for (final anchor in root.querySelectorAll(selector)) {
      if (excludeSidebar && isInsideSidebar(anchor)) continue;
      final text = cleanText(anchor.text);
      if (text.isNotEmpty && seen.add(text)) result.add(text);
    }
    return List<String>.unmodifiable(result);
  }

  static String inferResolution(Iterable<String> tags) {
    final lowerTags = [for (final t in tags) t.toLowerCase()];
    if (lowerTags.any((t) => t.contains('4k'))) return '4K';
    if (lowerTags.any((t) => t.contains('1080p'))) return '1080P';
    if (lowerTags.any((t) => t.contains('720p'))) return '720P';
    if (lowerTags.any((t) => t == 'hd' || t.contains(' hd') || t.contains('hd '))) return 'HD';
    return '';
  }

  static bool isInsideSidebar(Element el) {
    for (Element? cur = el; cur != null; cur = cur.parent) {
      if (cur.localName == 'aside' || cur.id == 'right-sidebar' || cur.id == 'secondary') return true;
    }
    return false;
  }

  static bool isInsideRightSidebar(Element el) {
    for (Element? cur = el; cur != null; cur = cur.parent) {
      if (cur.id == 'right-sidebar') return true;
    }
    return false;
  }

  /// Extracts `Related videos` cards from `.woo-sc-related-posts`, YARPP, or
  /// generic `.related-posts` blocks, falling back to [articleFallback].
  static List<VideoItem> extractRelatedVideos(
    Document doc, {
    required List<VideoItem> Function(Element?) articleFallback,
  }) {
    final nodes = doc.querySelectorAll(
      '.woo-sc-related-posts li, .yarpp-related li, .yarpp-related article, '
      '.related-posts article, .related article, .rel-post article',
    );
    final items = <VideoItem>[];
    final seenIds = <String>{};
    for (final node in nodes) {
      final link = findPrimaryLink(node);
      final id = encodeVideoId(link?.attributes['href'] ?? '');
      if (id.isEmpty || !seenIds.add(id)) continue;

      final img = node.querySelector('img');
      final title = _firstNonEmpty([
        node.querySelector('a.related-title')?.attributes['title'],
        img?.attributes['alt'],
        node.querySelector('a[title]')?.attributes['title'],
        node.querySelector('h2 a, h3 a, .entry-title a')?.text,
        node.querySelector('h2, h3, .entry-title')?.text,
        node.querySelector('.tits')?.text,
        link?.text,
      ]);
      if (title.isEmpty) continue;

      final titsText = cleanText(node.querySelector('.tits')?.text ?? '');
      var barcode = extractBarcode(titsText);
      if (barcode.isEmpty) barcode = extractBarcode(title);

      final javstots = cleanText(node.querySelector('.javstots')?.text ?? '');
      var publishDate = extractDate(node);
      if (publishDate.isEmpty) publishDate = normalizeDate(javstots);
      if (publishDate.isEmpty) publishDate = yearRegex.firstMatch(javstots)?.group(1) ?? '';

      items.add(VideoItem(
        id: id, title: title, barcode: barcode, author: '',
        viewsCount: 0, viewsLabel: '', publishDate: publishDate,
        timestampDaysAgo: computeDaysAgo(publishDate), duration: '',
        sizeLabel: '', resolution: '', category: 'JavGuru', tags: const [],
        company: '', series: '', isVip: false, posterSeed: id.hashCode.abs(),
        coverUrl: resolveBestImageUrl(img), sourceId: sourceId,
      ));
    }
    if (items.isNotEmpty) return List<VideoItem>.unmodifiable(items);
    final relatedNode = doc.querySelector(
      '.woo-sc-related-posts, .yarpp-related, .related-posts, .related, .rel-post',
    );
    return relatedNode != null
        ? List<VideoItem>.unmodifiable(articleFallback(relatedNode))
        : const <VideoItem>[];
  }

  /// Extracts `Trending Weekly` / WPP sidebar video items.
  static List<VideoItem> extractTrendingVideos(Document doc) {
    final candidates = <Element>[];
    for (final aside in doc.querySelectorAll('aside')) {
      final heading = cleanText(
        aside.querySelector('h1, h2, h3, h4, .widget-title')?.text ?? '',
      ).toLowerCase();
      if (heading.contains('trending') || heading.contains('popular')) {
        candidates.addAll(aside.querySelectorAll('li'));
      }
    }
    candidates.addAll(doc.querySelectorAll('.wpp-list li'));
    for (final li in doc.querySelectorAll('#right-sidebar li')) {
      if (li.querySelector('.wpp-post-title, .wpp-thumbnail') != null) candidates.add(li);
    }
    return _parseWppElements(candidates);
  }

  /// Extracts WPP list items when main listing pages have no `<article>` cards.
  static List<VideoItem> extractWppListFallback(Element? body) {
    if (body == null) return const [];
    final mainLists = [
      for (final list in body.querySelectorAll('.wpp-list'))
        if (!isInsideRightSidebar(list)) list,
    ];
    if (mainLists.isNotEmpty) {
      return _parseWppElements([for (final list in mainLists) ...list.querySelectorAll('li')]);
    }
    final wppLis = body.querySelectorAll('.wpp-list li');
    if (wppLis.isNotEmpty) return _parseWppElements(wppLis);
    return _parseWppElements([
      for (final li in body.querySelectorAll('li'))
        if (li.querySelector('.wpp-post-title, .wpp-thumbnail') != null) li,
    ]);
  }

  static List<VideoItem> _parseWppElements(Iterable<Element> elements) {
    final items = <VideoItem>[];
    final seenIds = <String>{};
    for (final li in elements) {
      final link = li.querySelector('a.wpp-post-title') ?? findPrimaryLink(li);
      final id = encodeVideoId(link?.attributes['href'] ?? '');
      if (id.isEmpty || !seenIds.add(id)) continue;

      final img = li.querySelector('img.wpp-thumbnail') ?? li.querySelector('img');
      final title = _firstNonEmpty([
        li.querySelector('a.wpp-post-title')?.attributes['title'],
        li.querySelector('a[title]')?.attributes['title'],
        li.querySelector('a.wpp-post-title')?.text,
        img?.attributes['alt'],
        link?.text,
      ]);
      if (title.isEmpty) continue;

      final wppViewsText = li.querySelector('.wpp-views')?.text ?? '';
      final viewsMatch = viewsRegex.firstMatch(wppViewsText)?.group(1) ??
          viewsRegex.firstMatch(li.text)?.group(1) ?? '';
      final viewsLabel = normalizeViewsLabel(viewsMatch);
      final author = extractTags(li, selector: '.wpptax a').join(', ');

      items.add(VideoItem(
        id: id, title: title, barcode: extractBarcode(title), author: author,
        viewsCount: parseViewsCount(viewsLabel), viewsLabel: viewsLabel,
        publishDate: '', timestampDaysAgo: 0, duration: '', sizeLabel: '',
        resolution: '', category: 'JavGuru', tags: const [], company: '',
        series: '', isVip: false, posterSeed: id.hashCode.abs(),
        coverUrl: resolveBestImageUrl(img), sourceId: sourceId,
      ));
    }
    return List<VideoItem>.unmodifiable(items);
  }

  /// Extracts wpDiscuz (`#wpdcom`) and standard WordPress comments.
  static List<CommentItem> extractComments(Document doc) {
    final comments = <CommentItem>[];
    final seen = <String>{};

    void addComment(String author, String date, String content) {
      if (content.isEmpty) return;
      final safeAuthor = author.isNotEmpty ? author : 'Anonymous';
      if (seen.add('$safeAuthor|$date|$content')) {
        comments.add(CommentItem(author: safeAuthor, date: date, content: content));
      }
    }

    for (final el in doc.querySelectorAll('#wpdcom .wpd-comment-right')) {
      addComment(
        cleanText(el.querySelector('.wpd-comment-author')?.text ?? ''),
        cleanText(el.querySelector('.wpd-comment-date')?.text ?? ''),
        cleanText(el.querySelector('.wpd-comment-text')?.text ?? ''),
      );
    }
    for (final el in doc.querySelectorAll('.comment-body')) {
      addComment(
        cleanText(el.querySelector('.comment-author .fn, .comment-author, .fn')?.text ?? ''),
        cleanText(el.querySelector('time, .comment-metadata, .comment-date')?.text ?? ''),
        cleanText(el.querySelector('.comment-content, p')?.text ?? ''),
      );
    }
    return List<CommentItem>.unmodifiable(comments);
  }

  static String _firstNonEmpty(Iterable<String?> values) {
    for (final val in values) {
      if (val == null) continue;
      final cleaned = cleanText(val);
      if (cleaned.isNotEmpty) return cleaned;
    }
    return '';
  }

  static final _digitsOnlyRe = RegExp(r'^\d+$');
  static final _categoryLinkRe = RegExp(
    r'/category/([a-z0-9][a-z0-9_-]*)/?$',
    caseSensitive: false,
  );
  static final _tagLinkRe = RegExp(
    r'/tag/([a-z0-9][a-z0-9_-]*)/?$',
    caseSensitive: false,
  );
  static final _trailingCountRe = RegExp(r'\s*\(\d[\d,]*\)\s*$');

  /// Extracts WordPress `/category/<slug>/` and `/tag/<slug>/` links from [root].
  static ({
    List<({String label, String slug})> categories,
    List<({String label, String slug})> tags,
  })
  extractTaxonomyLinks(Element? root) {
    if (root == null) {
      return (categories: const [], tags: const []);
    }
    final categories = <({String label, String slug})>[];
    final tags = <({String label, String slug})>[];
    final seenCatSlugs = <String>{};
    final seenTagSlugs = <String>{};

    for (final anchor in root.querySelectorAll('a[href]')) {
      final href = (anchor.attributes['href'] ?? '').trim();
      if (href.isEmpty || href.contains('/page/')) continue;
      final label = cleanText(
        anchor.text.replaceAll(_trailingCountRe, ''),
      );
      if (label.isEmpty || label.length > 18 || _digitsOnlyRe.hasMatch(label)) {
        continue;
      }

      final catMatch = _categoryLinkRe.firstMatch(href);
      if (catMatch != null) {
        final slug = catMatch.group(1)!.toLowerCase();
        if (seenCatSlugs.add(slug)) {
          categories.add((label: label, slug: slug));
        }
        continue;
      }

      final tagMatch = _tagLinkRe.firstMatch(href);
      if (tagMatch != null) {
        final slug = tagMatch.group(1)!.toLowerCase();
        if (seenTagSlugs.add(slug)) {
          tags.add((label: label, slug: slug));
        }
      }
    }
    return (
      categories: List.unmodifiable(categories),
      tags: List.unmodifiable(tags),
    );
  }

  static String cleanText(String raw) => raw.replaceAll(RegExp(r'\s+'), ' ').trim();
}
