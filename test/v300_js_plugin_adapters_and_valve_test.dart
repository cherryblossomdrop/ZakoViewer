import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

Uint8List _videoPluginBytes({
  required String id,
  String? videoIdPattern = r'^dy_\d+$',
}) {
  final manifest = <String, Object?>{
    'id': id,
    'name': 'Plugin $id',
    'version': '1.0.0',
    'author': 'ZakoTest',
    'description': 'Adapter valve test plugin',
    'contentType': 'video',
    'apiVersion': 1,
    'videoIdPattern': ?videoIdPattern,
    'allowedDomains': const ['example.com'],
    'permissions': const ['network'],
  };
  return Uint8List.fromList(
    utf8.encode('/* @zako-manifest ${jsonEncode(manifest)} */\n// mock'),
  );
}

class _FakeValveExecutor implements JsEngineExecutor {
  _FakeValveExecutor(this.onInvoke);

  final Future<String> Function(String method, String argsJson) onInvoke;

  @override
  Future<void> initialize({
    required String pluginId,
    required String bootstrapScript,
    required String pluginSource,
    required JsSandboxPolicy policy,
    required JsHostRequestDispatcher onHostRequest,
  }) async {}

  @override
  Future<String> invokeMethod({
    required String methodName,
    required String argsJson,
    required Duration timeout,
  }) =>
      onInvoke(methodName, argsJson);

  @override
  Future<void> dispose() async {}
}

void main() {
  group('JsPayloadValve, JsVideoDataSource, Registry & Filter Catalog', () {
    test('clamps over-limit payloads, strips unsafe URLs/CRLF/BiDi, preserves Challenge, resolves dynamic videoIdPattern', () async {
      final logged = <String>[];
      final rawBytes = _videoPluginBytes(
        id: 'dy_plugin',
        videoIdPattern: r'^dy_\d+$',
      );
      final manifest = JsPluginManifestParser.parseFromBytes(rawBytes);

      final runtime = JsSandboxRuntime(
        onLog: (_, tag, msg) => logged.add('$tag:$msg'),
        executorFactory: () => _FakeValveExecutor((method, argsJson) async {
          if (method == 'getVideoLists') {
            return jsonEncode({
              'page': 1,
              'totalCount': 200,
              'items': [
                for (var i = 0; i < 120; i++)
                  {
                    'id': 'dy_$i',
                    'title': '${'A' * 350}\u001B[31m\u202E',
                    'coverUrl': i == 0
                        ? 'file:///etc/passwd'
                        : 'https://cdn.example.com/c$i.jpg',
                    'tags': [for (var t = 0; t < 40; t++) 'tag_$t'],
                    'namedLines': [
                      {
                        'name': 'Bad',
                        'url': 'https://cdn.example.com/v.mp4\r\n--demuxer=lavf',
                      },
                      {
                        'name': 'JavaScript',
                        'url': 'javascript:alert(1)',
                      },
                      for (var l = 0; l < 15; l++)
                        {
                          'name': 'L$l',
                          'url': 'https://cdn.example.com/v$l.m3u8',
                          'headers': {
                            'Referer': 'https://example.com/',
                            'X-Evil': 'ok\r\nInjected: 1',
                            'Host': 'spoof.test',
                          },
                        },
                    ],
                  },
              ],
            });
          }
          if (method == 'getVideoDetail') {
            return jsonEncode({
              'id': 'dy_1',
              'title': 'Detail',
              'comments': [
                for (var c = 0; c < 120; c++)
                  {'author': 'u$c', 'date': '2026-12-01', 'content': 'c' * 1200},
              ],
              'relatedVideos': [
                for (var r = 0; r < 65; r++) {'id': 'dy_$r', 'title': 'Rel $r'},
              ],
            });
          }
          if (method == 'resolveStream') {
            return jsonEncode({
              'url': 'https://cdn.example.com/master.m3u8',
              'headers': {'Referer': 'https://example.com/', 'Bad': 'x\r\ny'},
              'qualities': [
                {'id': 'bad', 'label': 'Bad', 'url': 'file:///etc/shadow'},
                for (var q = 0; q < 12; q++)
                  {
                    'id': 'q$q',
                    'label': '${q}p',
                    'url': 'https://cdn.example.com/$q.m3u8',
                  },
              ],
            });
          }
          if (method == 'getFilterCatalog') {
            return jsonEncode({
              'supportsVipFilter': true,
              'categories': [
                {'label': '精选', 'channelId': 'featured'},
              ],
              'tags': [
                {'label': '4K', 'queryValue': '4k'},
              ],
              'sortOptions': [
                {'label': '最新上架', 'orderValue': 'latest'},
              ],
            });
          }
          if (method == 'searchVideos') {
            throw const CloudflareChallengeException(
              sourceId: 'dy_plugin',
              targetUrl: 'https://example.com/cf',
            );
          }
          return 'null';
        }),
      );
      addTearDown(runtime.disposeAll);
      await runtime.loadPlugin(rawBytes);

      final source = JsVideoDataSource(
        manifest: manifest,
        runtime: runtime,
        ensureLoaded: () async {},
        onLog: (_, tag, msg) => logged.add('$tag:$msg'),
        supportsQualitySelection: true,
      );

      final page = await source.getVideoLists();
      expect(page.items.length, JsPayloadValve.kMaxVideosPerPage);
      final first = page.items.first;
      expect(first.title.length, JsPayloadValve.kMaxTitleChars);
      expect(first.title, isNot(contains('\u202E')));
      expect(first.coverUrl, '');
      expect(first.tags.length, JsPayloadValve.kMaxTags);
      expect(first.namedLines.length, JsPayloadValve.kMaxStreamLines);
      expect(first.namedLines.first.headers, {'Referer': 'https://example.com/'});
      expect(logged, isNotEmpty);

      final detail = await source.getVideoDetail('dy_1');
      expect(detail!.comments.length, JsPayloadValve.kMaxComments);
      expect(detail.comments.first.content.length, JsPayloadValve.kMaxCommentChars);
      expect(detail.relatedVideos.length, JsPayloadValve.kMaxRelatedVideos);

      final StreamLineResolver? resolver = source.streamResolver;
      expect(resolver, isA<JsStreamLineResolver>());
      final resolved = await resolver!.resolve(
        const VideoStreamLine(name: 'L0', url: 'https://cdn.example.com/0.m3u8'),
      );
      expect(resolved!.qualities.length, JsPayloadValve.kMaxQualityOptions);
      expect(resolved.headers, {'Referer': 'https://example.com/'});

      await expectLater(
        source.searchVideos('test'),
        throwsA(isA<CloudflareChallengeException>()),
      );

      final registry = DataSourceRegistry([source]);
      expect(registry.resolveSourceForVideoId('dy_999')?.id, 'dy_plugin');
      expect(registry.resolveSourceForVideoId('other_999'), isNull);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final catalog = await source.fetchFilterCatalog();
      expect(catalog.sortOptions.single, isA<SourceSortOption>());
      container
          .read(sourceFilterCatalogStoreProvider.notifier)
          .registerPluginCatalog(catalog);
      expect(
        container
            .read(sourceFilterCatalogStoreProvider)['dy_plugin']
            ?.sortOptions
            .single
            .orderValue,
        'latest',
      );
      container
          .read(sourceFilterCatalogStoreProvider.notifier)
          .removePluginCatalog('dy_plugin');
      expect(
        container.read(sourceFilterCatalogStoreProvider).containsKey('dy_plugin'),
        isFalse,
      );
    });

    test('JsArticleDataSource strips raw HTML/scripts and validates images', () async {
      final articles = JsArticleDataSource.sanitizeArticlesPayload([
        {
          'id': 'a1',
          'title': '<b>Safe</b><script>alert(1)</script>',
          'summary': '<p>Summary</p>',
          'imageUrl': 'javascript:alert(1)',
          'paragraphs': ['<p>Para 1</p><script>evil()</script>'],
          'imageUrls': [
            'https://img-s-msn-com.akamaized.net/1.jpg',
            'file:///etc/passwd',
          ],
        },
      ], sourceId: 'msn_news');
      expect(articles.single.title, 'Safe');
      expect(articles.single.imageUrl, '');
      expect(articles.single.paragraphs, ['Para 1']);
      expect(
        articles.single.imageUrls,
        ['https://img-s-msn-com.akamaized.net/1.jpg'],
      );
    });
  });
}
