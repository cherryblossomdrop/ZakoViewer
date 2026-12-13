import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:html/parser.dart' as html_parser;

import '../../../../core/network/network_client_provider.dart';
import 'msn_news_models.dart';

const String _kMsnFeedUrl =
    'https://assets.msn.com/service/news/feed/pages/weblayout'
    '?apikey=0QfOX3Vn51YCzitbLaRkTTBadtWpgTN8NZLW0C1SEM&cm=zh-cn&it=web';

String _msnDetailUrl(String articleId) =>
    'https://assets.msn.com/content/view/v2/Detail/zh-cn/${Uri.encodeComponent(articleId)}';

/// Pure background-isolate parser for MSN China feed JSON payloads.
List<MsnNewsArticle> _parseFeedPayloadInIsolate(String rawJson) {
  final decoded = jsonDecode(rawJson);
  if (decoded is! Map<String, dynamic>) return const [];

  final collected = <MsnNewsArticle>[];
  final seenIds = <String>{};

  void collectCard(dynamic node) {
    if (node is! Map) return;
    final card = Map<String, dynamic>.from(node);
    final type = (card['type'] as String? ?? '').toLowerCase();
    if (type == 'article') {
      final parsed = _parseArticleCard(card);
      if (parsed != null && seenIds.add(parsed.id)) {
        collected.add(parsed);
      }
    }
    final subCards = card['subCards'];
    if (subCards is List) {
      for (final sub in subCards) {
        collectCard(sub);
      }
    }
  }

  final sections = decoded['sections'];
  if (sections is List) {
    for (final section in sections) {
      if (section is! Map) continue;
      final cards = section['cards'];
      if (cards is List) {
        for (final card in cards) {
          collectCard(card);
        }
      }
    }
  }

  return List<MsnNewsArticle>.unmodifiable(collected);
}

MsnNewsArticle? _parseArticleCard(Map<String, dynamic> card) {
  final id = (card['id'] ?? '').toString().trim();
  final title = (card['title'] ?? '').toString().trim();
  if (id.isEmpty || title.isEmpty) return null;

  final summaryRaw = (card['abstract'] ?? card['subtitle'] ?? '').toString().trim();
  final summary = summaryRaw.isNotEmpty ? summaryRaw : title;

  String providerName = 'MSN 资讯';
  final provider = card['provider'];
  if (provider is Map) {
    final name = (provider['name'] ?? '').toString().trim();
    if (name.isNotEmpty) providerName = name;
  }

  final sourceUrl = (card['url'] ?? '').toString().trim();
  final category = _mapCategoryFromUrl(
    sourceUrl,
    (card['category'] ?? '').toString(),
  );

  String imageUrl = '';
  final images = card['images'];
  if (images is List && images.isNotEmpty && images.first is Map) {
    final candidate = (images.first['url'] ?? '').toString().trim();
    if (candidate.startsWith('http://') || candidate.startsWith('https://')) {
      imageUrl = candidate;
    }
  }

  final publishDate = _normalizePublishDate(
    (card['publishedDateTime'] ?? card['createdDateTime'] ?? '').toString(),
  );

  final rawReadTime = card['readTimeMin'];
  final readTimeMin = rawReadTime is num
      ? rawReadTime.toInt().clamp(1, 30)
      : (int.tryParse('${rawReadTime ?? ''}') ?? 3).clamp(1, 30);

  return MsnNewsArticle(
    id: id,
    title: title,
    summary: summary,
    providerName: providerName,
    publishDate: publishDate,
    readTimeMin: readTimeMin,
    category: category,
    imageUrl: imageUrl,
    sourceUrl: sourceUrl,
    paragraphs: [summary],
    posterSeed: id.hashCode.abs(),
  );
}

String _mapCategoryFromUrl(String url, String fallbackCategory) {
  final lower = '${url.toLowerCase()} ${fallbackCategory.toLowerCase()}';
  if (lower.contains('/tech/') || lower.contains('technology')) return '科技';
  if (lower.contains('/money/') || lower.contains('/finance/')) return '财经';
  if (lower.contains('/lifestyle/') ||
      lower.contains('/health/') ||
      lower.contains('/travel/')) {
    return '生活';
  }
  return '要闻';
}

String _normalizePublishDate(String rawDate) {
  final trimmed = rawDate.trim();
  if (trimmed.length >= 10 && RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(trimmed)) {
    return trimmed.substring(0, 10);
  }
  return '2026-11-26';
}

/// Pure background-isolate parser for MSN article detail JSON & HTML `<body>`.
List<String> _parseDetailBodyInIsolate(String rawJson) {
  final decoded = jsonDecode(rawJson);
  if (decoded is! Map<String, dynamic>) return const [];

  final bodyHtml = (decoded['body'] ?? '').toString();
  if (bodyHtml.trim().isEmpty) return const [];

  final doc = html_parser.parse(bodyHtml);
  final paragraphs = <String>[];
  for (final element in doc.querySelectorAll('p')) {
    final text = element.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isNotEmpty) {
      paragraphs.add(text);
    }
  }
  if (paragraphs.isNotEmpty) {
    return List<String>.unmodifiable(paragraphs);
  }

  final fallbackText = (doc.body?.text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (fallbackText.isNotEmpty) {
    return [fallbackText];
  }
  return const [];
}

/// Client for fetching live MSN China news feeds and article bodies with offline fallback.
class MsnNewsClient {
  const MsnNewsClient({required this.dio});

  final Dio dio;

  /// Fetches live MSN feed articles or falls back gracefully to [kSeedMsnNewsArticles].
  Future<List<MsnNewsArticle>> fetchFeed({
    required bool liveMode,
    CancelToken? cancelToken,
  }) async {
    if (!liveMode) {
      return kSeedMsnNewsArticles;
    }
    try {
      final response = await dio.get<String>(
        _kMsnFeedUrl,
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.plain),
      );
      final status = response.statusCode ?? 0;
      final body = response.data;
      if (status < 200 || status >= 300 || body == null || body.trim().isEmpty) {
        return kSeedMsnNewsArticles;
      }
      final parsed = await Isolate.run(() => _parseFeedPayloadInIsolate(body));
      return parsed.isEmpty ? kSeedMsnNewsArticles : parsed;
    } catch (_) {
      return kSeedMsnNewsArticles;
    }
  }

  /// Fetches article body paragraphs from MSN Detail v2 endpoint with graceful fallback.
  Future<List<String>> fetchArticleParagraphs(
    MsnNewsArticle article, {
    required bool liveMode,
    CancelToken? cancelToken,
  }) async {
    final fallback = article.paragraphs.isNotEmpty
        ? article.paragraphs
        : <String>[article.summary];
    if (!liveMode || article.id.startsWith('msn_seed_')) {
      return fallback;
    }
    try {
      final response = await dio.get<String>(
        _msnDetailUrl(article.id),
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.plain),
      );
      final status = response.statusCode ?? 0;
      final body = response.data;
      if (status < 200 || status >= 300 || body == null || body.trim().isEmpty) {
        return fallback;
      }
      final parsed = await Isolate.run(() => _parseDetailBodyInIsolate(body));
      return parsed.isEmpty ? fallback : parsed;
    } catch (_) {
      return fallback;
    }
  }
}

final msnNewsClientProvider = Provider.autoDispose<MsnNewsClient>((ref) {
  return MsnNewsClient(dio: ref.watch(networkClientsProvider).apiDio);
});
