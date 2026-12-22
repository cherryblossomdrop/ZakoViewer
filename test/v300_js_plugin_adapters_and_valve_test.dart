import 'dart:convert';
import 'dart:io';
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

    test('v3.2.0-sdk.1 valve sanitizes filterGroups, defaultOrder, metadataLinks, description, galleryUrls, coverHeaders & query pass-through', () async {
      Map<String, Object?>? lastListQuery;
      final logged = <String>[];
      final rawBytes = _videoPluginBytes(id: 'v32_plugin', videoIdPattern: r'^v32_\d+$');
      final manifest = JsPluginManifestParser.parseFromBytes(rawBytes);

      final runtime = JsSandboxRuntime(
        onLog: (_, tag, msg) => logged.add('$tag:$msg'),
        executorFactory: () => _FakeValveExecutor((method, argsJson) async {
          if (method == 'getCapabilities') {
            return jsonEncode({
              'defaultCoverHeaders': {
                'referer': 'https://example.com/',
                'Origin': 'https://example.com',
                'Accept': 'image/webp,*/*',
                'User-Agent': 'PluginCoverUA/1.0',
                'Cookie': 'sid=secret',
                'Authorization': 'Bearer leak',
                'X-Custom': 'blocked',
              },
            });
          }
          if (method == 'getFilterCatalog') {
            return jsonEncode({
              'supportsVipFilter': false,
              'supportsTimeRangeFilter': false,
              'categories': [
                {'label': '最新', 'defaultOrder': 'latest', 'channelId': 'new'},
                {'label': '热门', 'order': 'hot_locked', 'channelId': 'hot'},
              ],
              'filterGroups': [
                for (var g = 0; g < 10; g++)
                  {
                    'id': 'g_$g',
                    'label': '组$g',
                    'multiSelect': g == 1,
                    'options': [
                      for (var o = 0; o < 45; o++)
                        {'label': '项$o', 'value': 'v_$o'},
                      {'label': '重复', 'value': 'v_0'},
                      {'label': '', 'value': 'empty_label'},
                    ],
                  },
              ],
            });
          }
          if (method == 'getVideoLists') {
            final parsedArgs = jsonDecode(argsJson) as List<Object?>;
            lastListQuery = Map<String, Object?>.from(parsedArgs.first! as Map);
            return jsonEncode({
              'page': 1,
              'totalCount': 1,
              'items': [
                {
                  'id': 'v32_1',
                  'title': 'Item 1',
                  'description': 'A&amp;B\r\nLine2\u202E${'x' * 4200}',
                  'galleryUrls': [
                    'http://cdn.example.com/insecure.jpg',
                    'file:///etc/passwd',
                    'javascript:alert(1)',
                    for (var i = 0; i < 30; i++) 'https://cdn.example.com/g_$i.jpg',
                    'https://cdn.example.com/g_0.jpg',
                  ],
                  'metadataLinks': [
                    {'kind': 'invalid', 'label': 'Bad', 'queryValue': 'bad'},
                    {'kind': 'actor', 'label': '人物甲', 'queryValue': 'actor_a'},
                    {'kind': 'actor', 'label': '重复', 'queryValue': 'ACTOR_A'},
                    for (var i = 0; i < 70; i++)
                      {'kind': 'tag', 'label': 'T$i', 'queryValue': 't_$i'},
                  ],
                  'coverHeaders': {
                    'Referer': 'https://img.example.com/',
                    'Cookie': 'steal=1',
                    'Authorization': 'Bearer nope',
                  },
                },
              ],
            });
          }
          return 'null';
        }),
      );
      addTearDown(runtime.disposeAll);
      await runtime.loadPlugin(rawBytes);

      Map<String, String>? reportedDefaults;
      final source = JsVideoDataSource(
        manifest: manifest,
        runtime: runtime,
        ensureLoaded: () async {},
        onLog: (_, tag, msg) => logged.add('$tag:$msg'),
        onCoverHeadersUpdated: (_, headers) => reportedDefaults = headers,
      );

      final caps = await source.fetchCapabilities();
      expect(caps.defaultCoverHeaders, {
        'Referer': 'https://example.com/',
        'Origin': 'https://example.com',
        'Accept': 'image/webp,*/*',
        'User-Agent': 'PluginCoverUA/1.0',
      });
      expect(reportedDefaults, caps.defaultCoverHeaders);
      expect(source.defaultCoverHeaders, caps.defaultCoverHeaders);

      final catalog = await source.fetchFilterCatalog();
      expect(catalog.supportsTimeRangeFilter, isFalse);
      expect(catalog.categories.first.defaultOrder, 'latest');
      expect(catalog.categories[1].order, 'hot_locked');
      expect(catalog.filterGroups.length, JsPayloadValve.kMaxFilterGroups);
      expect(
        catalog.filterGroups.first.options.length,
        JsPayloadValve.kMaxFilterOptionsPerGroup,
      );
      expect(catalog.filterGroups[1].multiSelect, isTrue);

      final page = await source.queryVideoLists(
        page: 2,
        order: 'views',
        keyword: 'kw',
        filters: {
          'g_0': 'v_1',
          'g_1': ['v_2', 'v_3', '  '],
          'empty': '',
        },
        entityFilter: const VideoEntityFilter(
          kind: VideoMetadataLinkKind.actor,
          value: 'actor_a',
          label: '人物甲',
        ),
      );
      expect(lastListQuery?['keyword'], 'kw');
      expect(lastListQuery?['filters'], {
        'g_0': 'v_1',
        'g_1': ['v_2', 'v_3'],
      });
      expect(lastListQuery?['entityFilter'], {
        'kind': 'actor',
        'value': 'actor_a',
        'label': '人物甲',
      });

      final item = page.items.single;
      expect(item.description.length, JsPayloadValve.kMaxDescriptionChars);
      expect(item.description, startsWith('A&B\nLine2'));
      expect(item.description, isNot(contains('\u202E')));
      expect(item.galleryUrls.length, JsPayloadValve.kMaxGalleryUrls);
      expect(item.galleryUrls.every((u) => u.startsWith('https://')), isTrue);
      expect(item.metadataLinks.length, JsPayloadValve.kMaxMetadataLinks);
      expect(item.metadataLinks.first, const VideoMetadataLink(
        kind: VideoMetadataLinkKind.actor,
        label: '人物甲',
        queryValue: 'actor_a',
      ));
      expect(item.coverHeaders, {'Referer': 'https://img.example.com/'});

      // Legacy plugin missing all v3.2.0 fields stays 100% compatible.
      final valve = JsPayloadValve();
      final legacyCat = valve.sanitizeFilterCatalog({
        'categories': ['推荐'],
      }, sourceId: 'legacy');
      expect(legacyCat.supportsTimeRangeFilter, isTrue);
      expect(legacyCat.filterGroups, isEmpty);
      final legacyItem = valve.sanitizeVideoItem({
        'id': 'leg_1',
        'title': 'Legacy',
      }, sourceId: 'legacy')!;
      expect(legacyItem.description, isEmpty);
      expect(legacyItem.galleryUrls, isEmpty);
      expect(legacyItem.metadataLinks, isEmpty);
      expect(legacyItem.coverHeaders, isEmpty);
    });
  });

  final realDllPath = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
  group('Real QuickJS-NG DLL v3.2.0-sdk.1 Integration', skip: realDllPath.isEmpty, () {
    test('exposes new host.capabilities flags and round-trips v3.2.0 plugin contract', () async {
      final manifest = jsonEncode({
        'id': 'demo.sdk320',
        'name': 'Demo SDK 3.2',
        'version': '1.0.0',
        'author': 'ZakoTest',
        'description': 'Real QuickJS v3.2.0 integration plugin',
        'contentType': 'video',
        'apiVersion': 1,
        'allowedDomains': ['example.com'],
        'permissions': ['network'],
      });
      final bytes = Uint8List.fromList(utf8.encode('''
/* @zako-manifest $manifest */
(function () {
  "use strict";
  globalThis.plugin = {
    getCapabilities() {
      return {
        defaultCoverHeaders: {
          Referer: "https://example.com/",
          Cookie: "blocked=1"
        },
        hostCaps: {
          supportsFilterGroups: host.capabilities.supportsFilterGroups,
          supportsEntityFilter: host.capabilities.supportsEntityFilter,
          supportsDetailGallery: host.capabilities.supportsDetailGallery,
          supportsCoverHeaders: host.capabilities.supportsCoverHeaders
        }
      };
    },
    getFilterCatalog() {
      return {
        supportsTimeRangeFilter: false,
        categories: [{ label: "最新", defaultOrder: "latest", channelId: "new" }],
        sortOptions: [{ label: "最新", orderValue: "latest" }, { label: "热门", orderValue: "views" }],
        filterGroups: [{ id: "region", label: "地区", multiSelect: false, options: [{ label: "华语", value: "zh" }] }]
      };
    },
    getRecommend() { return []; },
    getVideoLists(q) {
      return {
        page: q.page,
        totalCount: 1,
        items: [{
          id: "sdk32_1",
          title: "Echo " + (q.filters && q.filters.region ? q.filters.region : "all"),
          description: "Desc &amp; <b>Clean</b>",
          galleryUrls: ["https://cdn.example.com/1.jpg", "http://insecure.example.com/2.jpg"],
          metadataLinks: [{ kind: "series", label: "系列X", queryValue: q.entityFilter ? q.entityFilter.value : "sx" }],
          coverHeaders: { Origin: "https://example.com", Authorization: "Bearer drop" }
        }]
      };
    },
    getVideoDetail(id) {
      return {
        id: id,
        title: "Detail " + id,
        description: "Full&nbsp;Info",
        galleryUrls: ["https://cdn.example.com/d1.jpg", "https://cdn.example.com/d2.jpg"],
        metadataLinks: [{ kind: "actor", label: "Actor One", queryValue: "a1" }]
      };
    },
    searchVideos(q) { return { page: q.page, totalCount: 0, items: [] }; }
  };
})();
'''));

      final runtime = JsSandboxRuntime(executorFactory: QuickJsIsolateExecutor.new);
      addTearDown(runtime.disposeAll);
      await runtime.loadPlugin(bytes);

      final rawCaps = await runtime.invoke('demo.sdk320', 'getCapabilities') as Map<String, Object?>;
      expect(rawCaps['hostCaps'], {
        'supportsFilterGroups': true,
        'supportsEntityFilter': true,
        'supportsDetailGallery': true,
        'supportsCoverHeaders': true,
        'supportsContentRating': true,
      });

      final parsedManifest = JsPluginManifestParser.parseFromBytes(bytes);
      final source = JsVideoDataSource(
        manifest: parsedManifest,
        runtime: runtime,
        ensureLoaded: () async {},
      );
      final caps = await source.fetchCapabilities();
      expect(caps.defaultCoverHeaders, {'Referer': 'https://example.com/'});

      final catalog = await source.fetchFilterCatalog();
      expect(catalog.supportsTimeRangeFilter, isFalse);
      expect(catalog.categories.single.defaultOrder, 'latest');
      expect(catalog.filterGroups.single.id, 'region');

      final page = await source.queryVideoLists(
        page: 1,
        filters: const {'region': 'zh'},
        entityFilter: const VideoEntityFilter(
          kind: VideoMetadataLinkKind.series,
          value: 'series_99',
          label: '系列99',
        ),
      );
      expect(page.items.single.title, 'Echo zh');
      expect(page.items.single.galleryUrls, ['https://cdn.example.com/1.jpg']);
      expect(page.items.single.metadataLinks.single.queryValue, 'series_99');
      expect(page.items.single.coverHeaders, {'Origin': 'https://example.com'});

      final detail = await source.getVideoDetail('sdk32_1');
      expect(detail?.galleryUrls.length, 2);
      expect(detail?.description, 'Full\u00A0Info');
      expect(detail?.metadataLinks.single.kind, VideoMetadataLinkKind.actor);
    });

    test('contentRating parses Fail-Closed and JsPayloadValve blocks NSFW spoofing', () {
      expect(JsPluginContentRating.parseFailClosed('sfw'), JsPluginContentRating.sfw);
      expect(JsPluginContentRating.parseFailClosed(' SFW '), JsPluginContentRating.sfw);
      expect(JsPluginContentRating.parseFailClosed('nsfw'), JsPluginContentRating.nsfw);
      expect(JsPluginContentRating.parseFailClosed(''), JsPluginContentRating.nsfw);
      expect(JsPluginContentRating.parseFailClosed(null), JsPluginContentRating.nsfw);
      expect(JsPluginContentRating.parseFailClosed('pg13'), JsPluginContentRating.nsfw);
      expect(JsPluginContentRating.parseFailClosed(123), JsPluginContentRating.nsfw);

      final sfwBytes = utf8.encode('''
/* @zako-manifest {
  "id": "sfw_demo",
  "name": "SFW Demo",
  "version": "1.0.0",
  "author": "QA",
  "description": "Explicit SFW",
  "contentType": "video",
  "contentRating": "SFW",
  "apiVersion": 1,
  "allowedDomains": ["example.com"],
  "permissions": []
} */
''');
      expect(
        JsPluginManifestParser.parseFromBytes(sfwBytes).contentRating,
        JsPluginContentRating.sfw,
      );

      final omittedBytes = utf8.encode('''
/* @zako-manifest {
  "id": "omitted_demo",
  "name": "Omitted Demo",
  "version": "1.0.0",
  "author": "QA",
  "description": "No contentRating",
  "contentType": "video",
  "apiVersion": 1,
  "allowedDomains": ["example.com"],
  "permissions": []
} */
''');
      expect(
        JsPluginManifestParser.parseFromBytes(omittedBytes).contentRating,
        JsPluginContentRating.nsfw,
      );

      // NSFW source forces isNsfw=true even if item attempts to spoof isNsfw=false.
      final valve = JsPayloadValve();
      final nsfwPage = valve.sanitizeVideoPage(
        {
          'items': [
            {
              'id': 'n_1',
              'title': 'Spoof Attempt',
              'isNsfw': false,
              'relatedVideos': [
                {'id': 'n_rel', 'title': 'Related Spoof', 'isNsfw': false},
              ],
            },
          ],
        },
        sourceId: 'nsfw_src',
        sourceIsNsfw: true,
        fallbackPage: 1,
        fallbackPageSize: 20,
      );
      expect(nsfwPage.items.single.isNsfw, isTrue);
      expect(nsfwPage.items.single.relatedVideos.single.isNsfw, isTrue);

      // SFW source defaults isNsfw=false and honors per-item isNsfw=true.
      final sfwPage = valve.sanitizeVideoPage(
        {
          'items': [
            {'id': 's_1', 'title': 'Safe Item'},
            {'id': 's_2', 'title': 'Mixed NSFW Item', 'isNsfw': true},
          ],
        },
        sourceId: 'sfw_src',
        sourceIsNsfw: false,
        fallbackPage: 1,
        fallbackPageSize: 20,
      );
      expect(sfwPage.items[0].isNsfw, isFalse);
      expect(sfwPage.items[1].isNsfw, isTrue);
    });
  });
}
