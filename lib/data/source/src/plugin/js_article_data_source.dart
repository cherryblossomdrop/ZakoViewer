import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';

import 'js_payload_valve.dart';
import 'js_plugin_models.dart';

/// Generic [ArticleDataSource] backed by a sandboxed JS article plugin with
/// plain-text paragraph & safe-URL sanitization.
class JsArticleDataSource implements ArticleDataSource {
  JsArticleDataSource({
    required this.manifest,
    required this.runtime,
    required this.ensureLoaded,
    JsPluginLogCallback? onLog,
  }) : _valve = JsPayloadValve(onLog: onLog);

  static const int kMaxArticlesPerPage = 100;
  static const int kMaxArticleParagraphs = 200;
  static const int kMaxArticleImages = 30;

  static final RegExp _scriptStyleTagRe = RegExp(
    r'<(?:script|style)\b[^>]*>[\s\S]*?</(?:script|style)>',
    caseSensitive: false,
  );
  static final RegExp _htmlTagRe = RegExp(r'<[^>]+>');
  static final RegExp _multiSpaceRe = RegExp(r'\s+');

  final JsPluginManifest manifest;
  final JsSandboxRuntime runtime;
  final Future<void> Function() ensureLoaded;
  final JsPayloadValve _valve;

  @override
  String get id => manifest.id;

  @override
  String get displayName => manifest.name;

  @override
  Future<List<ArticleCategory>> getCategories({
    RequestCancelToken? cancelToken,
  }) async {
    await ensureLoaded();
    try {
      final raw = await runtime.invoke(
        id,
        'getCategories',
        cancelToken: cancelToken,
      );
      return sanitizeCategoriesPayload(raw);
    } on CloudflareChallengeException {
      rethrow;
    }
  }

  @override
  Future<List<ArticleItem>> getArticles({
    String category = '',
    int page = 1,
    bool liveMode = true,
    RequestCancelToken? cancelToken,
  }) async {
    await ensureLoaded();
    try {
      final raw = await runtime.invoke(
        id,
        'getArticles',
        args: [
          {
            'category': category,
            'page': page < 1 ? 1 : page,
            'liveMode': liveMode,
          },
        ],
        cancelToken: cancelToken,
      );
      return sanitizeArticlesPayload(raw, sourceId: id, valve: _valve);
    } on CloudflareChallengeException {
      rethrow;
    }
  }

  @override
  Future<ArticleItem?> getArticleDetail(
    ArticleItem article, {
    bool liveMode = true,
    RequestCancelToken? cancelToken,
  }) async {
    await ensureLoaded();
    try {
      final raw = await runtime.invoke(
        id,
        'getArticleDetail',
        args: [
          {
            'id': article.id,
            'title': article.title,
            'summary': article.summary,
            'sourceUrl': article.sourceUrl,
            'liveMode': liveMode,
          },
        ],
        cancelToken: cancelToken,
      );
      if (raw is Map) {
        final map = Map<String, Object?>.from(raw);
        map.putIfAbsent('id', () => article.id);
        map.putIfAbsent('title', () => article.title);
        map.putIfAbsent('summary', () => article.summary);
        map.putIfAbsent('providerName', () => article.providerName);
        map.putIfAbsent('publishDate', () => article.publishDate);
        map.putIfAbsent('readTimeMin', () => article.readTimeMin);
        map.putIfAbsent('category', () => article.category);
        map.putIfAbsent('imageUrl', () => article.imageUrl);
        map.putIfAbsent('sourceUrl', () => article.sourceUrl);
        return sanitizeArticlePayload(map, sourceId: id, valve: _valve);
      }
      return article;
    } on CloudflareChallengeException {
      rethrow;
    }
  }

  /// Sanitizes a raw categories array returned from JS.
  static List<ArticleCategory> sanitizeCategoriesPayload(Object? raw) {
    if (raw is! List) return const [];
    final out = <ArticleCategory>[];
    final seen = <String>{};
    for (final entry in raw) {
      if (out.length >= JsPayloadValve.kMaxCategories) break;
      if (entry is String) {
        final label = _cleanPlainText(entry, maxLength: 64);
        if (label.isNotEmpty && seen.add(label)) {
          out.add(ArticleCategory(id: label, label: label));
        }
      } else if (entry is Map) {
        final map = Map<String, Object?>.from(entry);
        final label = _cleanPlainText(
          map['label'] ?? map['name'] ?? map['id'],
          maxLength: 64,
        );
        final id = _cleanPlainText(map['id'] ?? label, maxLength: 64);
        if (label.isNotEmpty && id.isNotEmpty && seen.add(label)) {
          out.add(ArticleCategory(id: id, label: label));
        }
      }
    }
    return List<ArticleCategory>.unmodifiable(out);
  }

  /// Sanitizes a raw article list/page payload returned from JS.
  static List<ArticleItem> sanitizeArticlesPayload(
    Object? raw, {
    required String sourceId,
    JsPayloadValve? valve,
  }) {
    final List<Object?> rawList;
    if (raw is List) {
      rawList = raw;
    } else if (raw is Map && raw['items'] is List) {
      rawList = raw['items']! as List;
    } else {
      return const [];
    }
    final activeValve = valve ?? JsPayloadValve();
    final out = <ArticleItem>[];
    final seenIds = <String>{};
    for (final entry in rawList) {
      if (out.length >= kMaxArticlesPerPage) break;
      final item = sanitizeArticlePayload(
        entry,
        sourceId: sourceId,
        valve: activeValve,
      );
      if (item != null && seenIds.add(item.id)) {
        out.add(item);
      }
    }
    return List<ArticleItem>.unmodifiable(out);
  }

  /// Sanitizes a single raw article object, stripping HTML/scripts and unsafe URLs.
  static ArticleItem? sanitizeArticlePayload(
    Object? raw, {
    required String sourceId,
    JsPayloadValve? valve,
  }) {
    if (raw is! Map) return null;
    final activeValve = valve ?? JsPayloadValve();
    final map = Map<String, Object?>.from(raw);
    final rawId = (map['id'] ?? '').toString().trim();
    if (rawId.isEmpty) return null;
    final String id;
    try {
      id = sanitizeSafeIdentifier(rawId, maxLength: 64);
    } on JsSecurityViolationException {
      return null;
    }
    final title = _cleanPlainText(
      map['title'],
      maxLength: JsPayloadValve.kMaxTitleChars,
    );
    if (title.isEmpty) return null;

    var summary = _cleanPlainText(
      map['summary'] ?? map['abstract'],
      maxLength: JsPayloadValve.kMaxDescriptionChars,
    );
    if (summary.isEmpty) summary = title;

    final providerName = _cleanPlainText(map['providerName'], maxLength: 64);
    final category = _cleanPlainText(map['category'], maxLength: 64);
    final publishDate = _cleanPlainText(map['publishDate'], maxLength: 32);

    final imageUrl =
        activeValve.sanitizeUrlOrNull(
          map['imageUrl'],
          sourceId: sourceId,
          field: 'article.imageUrl',
        ) ??
        '';
    final sourceUrl =
        activeValve.sanitizeUrlOrNull(
          map['sourceUrl'],
          sourceId: sourceId,
          field: 'article.sourceUrl',
        ) ??
        '';

    final paragraphs = <String>[];
    if (map['paragraphs'] is List) {
      for (final p in map['paragraphs']! as List) {
        if (paragraphs.length >= kMaxArticleParagraphs) break;
        final cleaned = _cleanPlainText(
          p,
          maxLength: JsPayloadValve.kMaxDescriptionChars,
        );
        if (cleaned.isNotEmpty) paragraphs.add(cleaned);
      }
    }
    if (paragraphs.isEmpty) paragraphs.add(summary);

    final imageUrls = <String>[];
    if (map['imageUrls'] is List) {
      for (final u in map['imageUrls']! as List) {
        if (imageUrls.length >= kMaxArticleImages) break;
        final safe = activeValve.sanitizeUrlOrNull(
          u,
          sourceId: sourceId,
          field: 'article.imageUrls',
        );
        if (safe != null) imageUrls.add(safe);
      }
    }

    final rawRead = map['readTimeMin'];
    final readMin = rawRead is num
        ? rawRead.toInt()
        : (int.tryParse('${rawRead ?? ''}') ?? 3);
    final rawSeed = map['posterSeed'];
    final seed = rawSeed is num ? rawSeed.toInt() : id.hashCode.abs();

    return ArticleItem(
      id: id,
      title: title,
      summary: summary,
      providerName: providerName.isEmpty ? '资讯源' : providerName,
      publishDate: publishDate.isEmpty ? '2026-11-26' : publishDate,
      readTimeMin: readMin.clamp(1, 60),
      category: category.isEmpty ? '要闻' : category,
      imageUrl: imageUrl,
      sourceUrl: sourceUrl,
      paragraphs: List<String>.unmodifiable(paragraphs),
      imageUrls: List<String>.unmodifiable(imageUrls),
      posterSeed: seed,
      sourceId: sourceId,
    );
  }

  static String _cleanPlainText(
    Object? raw, {
    int maxLength = JsPayloadValve.kMaxDescriptionChars,
  }) {
    if (raw == null) return '';
    var text = raw.toString();
    text = text.replaceAll(_scriptStyleTagRe, ' ');
    text = text.replaceAll(_htmlTagRe, ' ');
    text = text
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'");
    text = text.replaceAll(_multiSpaceRe, ' ').trim();
    return sanitizeDisplayText(text, maxLength: maxLength);
  }
}
