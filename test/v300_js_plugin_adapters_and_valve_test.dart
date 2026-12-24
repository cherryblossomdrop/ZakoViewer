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
    'version': '2.0.0',
    'author': 'ZakoTest',
    'description': 'Adapter valve test plugin',
    'contentType': 'video',
    'apiVersion': 2,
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
  }) => onInvoke(methodName, argsJson);

  @override
  Future<void> dispose() async {}
}

void main() {
  group('JsPayloadValve, JsVideoDataSource, Registry & Filter Catalog (v4 apiVersion 2)', () {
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
          if (method == 'getFeed') {
            final parsedArgs = jsonDecode(argsJson) as List<Object?>;
            final q = parsedArgs.isNotEmpty && parsedArgs.first is Map
                ? Map<String, Object?>.from(parsedArgs.first! as Map)
                : const <String, Object?>{};
            if (q['keyword'] == 'challenge_trigger') {
              throw const CloudflareChallengeException(
                sourceId: 'dy_plugin',
                targetUrl: 'https://example.com/cf',
              );
            }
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
                    'badges': [for (var b = 0; b < 10; b++) 'badge_$b'],
                    'lines': [
                      {
                        'id': 'bad',
                        'name': 'Bad',
                        'url': 'https://cdn.example.com/v.mp4\r\n--demuxer=lavf',
                      },
                      {
                        'id': 'js',
                        'name': 'JavaScript',
                        'url': 'javascript:alert(1)',
                      },
                      for (var l = 0; l < 15; l++)
                        {
                          'id': 'l$l',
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
          if (method == 'getDetail') {
            return jsonEncode({
              'id': 'dy_1',
              'title': 'Detail',
              'lines': [
                for (var l = 0; l < 15; l++)
                  {
                    'id': 'l$l',
                    'name': 'L$l',
                    'url': 'https://cdn.example.com/v$l.m3u8',
                    'headers': {
                      'Referer': 'https://example.com/',
                      'X-Evil': 'ok\r\nInjected: 1',
                      'Host': 'spoof.test',
                    },
                  },
              ],
              'sections': [
                {
                  'type': 'text',
                  'title': '简介',
                  'content': 'c' * 5000,
                },
                {
                  'type': 'media_rail',
                  'title': '相关推荐',
                  'items': [
                    for (var r = 0; r < 65; r++) {'id': 'dy_$r', 'title': 'Rel $r'},
                  ],
                },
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
              'categories': [
                {'label': '精选', 'value': 'featured'},
              ],
              'sortOptions': [
                {'label': '最新上架', 'value': 'latest'},
              ],
            });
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

      final page = await source.getFeed();
      expect(page.items.length, JsPayloadValve.kMaxVideosPerPage);
      final first = page.items.first;
      expect(first.title.length, JsPayloadValve.kMaxTitleChars);
      expect(first.title, isNot(contains('\u202E')));
      expect(first.coverUrl, '');
      expect(first.badges.length, JsPayloadValve.kMaxBadges);
      expect(first.lines, isEmpty);
      expect(logged, isNotEmpty);

      final detail = await source.getDetail('dy_1');
      expect(detail!.lines.length, JsPayloadValve.kMaxStreamLines);
      expect(detail.lines.first.headers, {'Referer': 'https://example.com/'});
      final textSection = detail.sections.whereType<DetailTextSection>().single;
      expect(textSection.content.length, 4000);
      final railSection = detail.sections.whereType<DetailMediaRailSection>().single;
      expect(railSection.items.length, 50);

      final StreamLineResolver? resolver = source.streamResolver;
      expect(resolver, isA<JsStreamLineResolver>());
      final resolved = await resolver!.resolve(
        const VideoStreamLine(name: 'L0', url: 'https://cdn.example.com/0.m3u8'),
      );
      expect(resolved!.qualities.length, JsPayloadValve.kMaxQualityOptions);
      expect(resolved.headers, {'Referer': 'https://example.com/'});

      await expectLater(
        source.getFeed(keyword: 'challenge_trigger'),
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
            .value,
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

    test('v4.0.0-sdk.1 valve sanitizes filterGroups, defaultOrder, detail sections, coverHeaders & query pass-through', () async {
      Map<String, Object?>? lastListQuery;
      final logged = <String>[];
      final rawBytes = _videoPluginBytes(id: 'v40_plugin', videoIdPattern: r'^v40_\d+$');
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
              'supportsTimeRangeFilter': false,
              'categories': [
                {'label': '最新', 'value': 'new', 'defaultOrder': 'latest'},
                {'label': '热门', 'value': 'hot'},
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
          if (method == 'getFeed') {
            final parsedArgs = jsonDecode(argsJson) as List<Object?>;
            lastListQuery = Map<String, Object?>.from(parsedArgs.first! as Map);
            return jsonEncode({
              'page': 1,
              'totalCount': 1,
              'items': [
                {
                  'id': 'v40_1',
                  'title': 'Item 1',
                  'subtitle': 'Creator A',
                  'coverHeaders': {
                    'Referer': 'https://img.example.com/',
                    'Cookie': 'steal=1',
                    'Authorization': 'Bearer nope',
                  },
                },
              ],
            });
          }
          if (method == 'getDetail') {
            return jsonEncode({
              'id': 'v40_1',
              'title': 'Item 1',
              'sections': [
                {
                  'type': 'text',
                  'title': '简介',
                  'content': 'A&amp;B\r\nLine2\u202E${'x' * 4200}',
                },
                {
                  'type': 'gallery',
                  'title': '剧照',
                  'items': [
                    {'url': 'http://cdn.example.com/insecure.jpg'},
                    {'url': 'file:///etc/passwd'},
                    {'url': 'javascript:alert(1)'},
                    for (var i = 0; i < 35; i++)
                      {'url': 'https://cdn.example.com/g_$i.jpg'},
                    {'url': 'https://cdn.example.com/g_0.jpg'},
                  ],
                },
                {
                  'type': 'chips',
                  'title': '人物与标签',
                  'items': [
                    {'kind': '', 'label': 'Bad', 'value': ''},
                    {'kind': 'actor', 'label': '人物甲', 'value': 'actor_a'},
                    {'kind': 'actor', 'label': '重复', 'value': 'ACTOR_A'},
                    for (var i = 0; i < 50; i++)
                      {'kind': 'tag', 'label': 'T$i', 'value': 't_$i'},
                  ],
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
      expect(catalog.categories[1].value, 'hot');
      expect(catalog.filterGroups.length, 10);
      expect(catalog.filterGroups.first.options.length, 45);
      expect(catalog.filterGroups[1].multiSelect, isTrue);

      final page = await source.getFeed(
        page: 2,
        sort: 'views',
        keyword: 'kw',
        filters: {
          'g_0': 'v_1',
          'g_1': ['v_2', 'v_3', '  '],
          'empty': '',
        },
        entityFilter: const VideoEntityFilter(
          kind: 'actor',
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
      expect(page.items.single.coverHeaders, {'Referer': 'https://img.example.com/'});

      final detail = await source.getDetail('v40_1');
      final textSec = detail!.sections.whereType<DetailTextSection>().single;
      expect(textSec.content.length, 4000);
      expect(textSec.content, startsWith('A&B\nLine2'));
      expect(textSec.content, isNot(contains('\u202E')));

      final gallerySec = detail.sections.whereType<DetailGallerySection>().single;
      expect(gallerySec.items.length, 30);
      expect(gallerySec.items.every((g) => g.url.startsWith('https://')), isTrue);

      final chipsSec = detail.sections.whereType<DetailChipsSection>().single;
      expect(chipsSec.items.length, 40);
      expect(
        chipsSec.items.first,
        const DetailChipItem(kind: 'actor', label: '人物甲', value: 'actor_a'),
      );
    });

    test('filterGroups caps (16 groups / 120 per group / 500 total) and toggle controlType sanitization', () {
      final valve = JsPayloadValve();

      final rawGroups = <Map<String, Object?>>[
        for (var g = 0; g < 20; g++)
          {
            'id': 'grp_$g',
            'label': 'Group $g',
            'multiSelect': g.isEven,
            'options': [
              for (var o = 0; o < 150; o++)
                {'label': 'Opt $g-$o', 'value': 'v_${g}_$o'},
            ],
          },
      ];
      final capped = valve.sanitizeFilterCatalog(
        {'filterGroups': rawGroups},
        sourceId: 'cap_src',
      );
      expect(capped.filterGroups, hasLength(5));
      expect(capped.filterGroups[0].options, hasLength(120));
      expect(capped.filterGroups[4].options, hasLength(20));
      final totalOptions = capped.filterGroups.fold<int>(
        0,
        (sum, g) => sum + g.options.length,
      );
      expect(totalOptions, JsPayloadValve.kMaxTotalFilterGroupOptions);

      final sixteenGroups = valve.sanitizeFilterCatalog(
        {
          'filterGroups': [
            for (var g = 0; g < 18; g++)
              {
                'id': 's_$g',
                'label': 'Small $g',
                'options': [
                  for (var o = 0; o < 20; o++) {'label': 'O$o', 'value': 'v$o'},
                ],
              },
          ],
        },
        sourceId: 'cap16_src',
      );
      expect(sixteenGroups.filterGroups, hasLength(16));

      final toggles = valve.sanitizeFilterCatalog(
        {
          'filterGroups': [
            {
              'id': 'hd_only',
              'label': '仅看高清',
              'controlType': 'toggle',
              'onValue': 'yes',
              'offValue': 'no',
            },
            {
              'id': 'sub_only',
              'label': '仅看中字',
              'controlType': 'toggle',
              'options': [
                {'label': '含中文字幕', 'value': 'sub_cn'},
              ],
            },
            {
              'id': 'default_on',
              'label': '默认开关',
              'controlType': 'TOGGLE',
            },
            {
              'id': 'long_on',
              'label': '长值截断',
              'controlType': 'toggle',
              'onValue': 'x' * 90,
              'offValue': 'y' * 90,
            },
          ],
        },
        sourceId: 'toggle_src',
      );
      expect(toggles.filterGroups, hasLength(4));
      expect(toggles.filterGroups[0].controlType, SourceFilterControlType.toggle);
      expect(toggles.filterGroups[0].effectiveOnValue, 'yes');
      expect(toggles.filterGroups[0].effectiveOffValue, 'no');
      expect(toggles.filterGroups[0].options, isEmpty);

      expect(toggles.filterGroups[1].effectiveOnValue, 'sub_cn');
      expect(toggles.filterGroups[1].effectiveOffValue, '');

      expect(toggles.filterGroups[2].effectiveOnValue, '1');
      expect(toggles.filterGroups[2].effectiveOffValue, '');

      expect(toggles.filterGroups[3].effectiveOnValue.length, 64);
      expect(toggles.filterGroups[3].effectiveOffValue.length, 64);
    });

    test('DetailMetricsSection and MediaAccessLock strict valve sanitization', () {
      final valve = JsPayloadValve();
      final item = valve.sanitizeVideoItem(
        {
          'id': 'vid_1',
          'title': 'Sample',
          'accessLock': {
            'badge': '锁定',
            'title': '需要会员权限',
            'subtitle': '请登录后重试',
          },
          'sections': [
            {
              'type': 'metrics',
              'items': [
                {'icon': 'thumb_up', 'label': '好评率', 'value': '92%'},
                {'icon': 'eye', 'label': '观看', 'value': '12.5万'},
                {'icon': 'tag', 'label': '空值会被跳过', 'value': ''},
              ],
            },
          ],
        },
        sourceId: 'metrics_src',
      )!;
      expect(item.accessLock?.badge, '锁定');
      expect(item.accessLock?.title, '需要会员权限');
      final metrics = item.sections.whereType<DetailMetricsSection>().single;
      expect(metrics.items, hasLength(2));
      expect(metrics.items.first.value, '92%');
      expect(metrics.items[1].label, '观看');
    });
  });

  final realDllPath = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
  group('Real QuickJS-NG DLL v4.0.0-sdk.1 Integration', skip: realDllPath.isEmpty, () {
    test('exposes v4 host.capabilities flags and round-trips apiVersion 2 plugin contract', () async {
      final manifest = jsonEncode({
        'id': 'demo.sdk400',
        'name': 'Demo SDK 4.0',
        'version': '2.0.0',
        'author': 'ZakoTest',
        'description': 'Real QuickJS v4.0.0 integration plugin',
        'contentType': 'video',
        'apiVersion': 2,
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
          sdkVersion: host.capabilities.sdkVersion,
          apiVersion: host.capabilities.apiVersion,
          homeSections: host.capabilities.homeSections,
          detailSections: host.capabilities.detailSections,
          unifiedStreams: host.capabilities.unifiedStreams,
          accessLock: host.capabilities.accessLock,
          playlistBatchDownload: host.capabilities.playlistBatchDownload
        }
      };
    },
    getFilterCatalog() {
      return {
        supportsTimeRangeFilter: false,
        categories: [{ label: "最新", value: "new", defaultOrder: "latest" }],
        sortOptions: [{ label: "最新", value: "latest" }, { label: "热门", value: "views" }],
        filterGroups: [{ id: "region", label: "地区", multiSelect: false, options: [{ label: "华语", value: "zh" }] }]
      };
    },
    getHomeSections() {
      return [
        {
          type: "horizontal_rail",
          id: "featured",
          title: "精选横滑",
          cardAspect: "portrait",
          items: [{ id: "sdk40_h1", title: "Home 1" }]
        }
      ];
    },
    getFeed(q) {
      return {
        page: q.page,
        totalCount: 1,
        items: [{
          id: "sdk40_1",
          title: "Echo " + (q.filters && q.filters.region ? q.filters.region : "all"),
          subtitle: q.entityFilter ? q.entityFilter.value : "none",
          coverHeaders: { Origin: "https://example.com", Authorization: "Bearer drop" }
        }]
      };
    },
    getDetail(id) {
      return {
        id: id,
        title: "Detail " + id,
        sections: [
          { type: "text", title: "简介", content: "Full&nbsp;Info" },
          {
            type: "gallery",
            title: "剧照",
            items: [{ url: "https://cdn.example.com/d1.jpg" }, { url: "https://cdn.example.com/d2.jpg" }]
          },
          {
            type: "chips",
            title: "人物",
            items: [{ kind: "actor", label: "Actor One", value: "a1" }]
          }
        ]
      };
    }
  };
})();
'''));

      final runtime = JsSandboxRuntime(executorFactory: QuickJsIsolateExecutor.new);
      addTearDown(runtime.disposeAll);
      await runtime.loadPlugin(bytes);

      final rawCaps = await runtime.invoke('demo.sdk400', 'getCapabilities') as Map<String, Object?>;
      expect(rawCaps['hostCaps'], {
        'sdkVersion': 'v4.0.0-sdk.1',
        'apiVersion': 2,
        'homeSections': true,
        'detailSections': true,
        'unifiedStreams': true,
        'accessLock': true,
        'playlistBatchDownload': true,
      });

      final parsedManifest = JsPluginManifestParser.parseFromBytes(bytes);
      final source = JsVideoDataSource(
        manifest: parsedManifest,
        runtime: runtime,
        ensureLoaded: () async {},
      );
      final caps = await source.fetchCapabilities();
      expect(caps.defaultCoverHeaders, {'Referer': 'https://example.com/'});

      final homeSections = await source.getHomeSections();
      expect(homeSections.single, isA<HomeHorizontalRailSection>());
      final rail = homeSections.single as HomeHorizontalRailSection;
      expect(rail.cardAspect, MediaCardAspect.portrait);
      expect(rail.items.single.id, 'sdk40_h1');

      final catalog = await source.fetchFilterCatalog();
      expect(catalog.supportsTimeRangeFilter, isFalse);
      expect(catalog.categories.single.defaultOrder, 'latest');
      expect(catalog.filterGroups.single.id, 'region');

      final page = await source.getFeed(
        page: 1,
        filters: const {'region': 'zh'},
        entityFilter: const VideoEntityFilter(
          kind: 'series',
          value: 'series_99',
          label: '系列99',
        ),
      );
      expect(page.items.single.title, 'Echo zh');
      expect(page.items.single.subtitle, 'series_99');
      expect(page.items.single.coverHeaders, {'Origin': 'https://example.com'});

      final detail = await source.getDetail('sdk40_1');
      expect(detail?.sections.whereType<DetailGallerySection>().single.items.length, 2);
      expect(detail?.sections.whereType<DetailTextSection>().single.content, 'Full\u00A0Info');
      expect(detail?.sections.whereType<DetailChipsSection>().single.items.single.kind, 'actor');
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
  "version": "2.0.0",
  "author": "QA",
  "description": "Explicit SFW",
  "contentType": "video",
  "contentRating": "SFW",
  "apiVersion": 2,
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
  "version": "2.0.0",
  "author": "QA",
  "description": "No contentRating",
  "contentType": "video",
  "apiVersion": 2,
  "allowedDomains": ["example.com"],
  "permissions": []
} */
''');
      expect(
        JsPluginManifestParser.parseFromBytes(omittedBytes).contentRating,
        JsPluginContentRating.nsfw,
      );

      final valve = JsPayloadValve();
      final nsfwDetail = valve.sanitizeVideoItem(
        {
          'id': 'n_1',
          'title': 'Spoof Attempt',
          'isNsfw': false,
          'sections': [
            {
              'type': 'media_rail',
              'title': 'Related',
              'items': [
                {'id': 'n_rel', 'title': 'Related Spoof', 'isNsfw': false},
              ],
            },
          ],
        },
        sourceId: 'nsfw_src',
        sourceIsNsfw: true,
        allowNested: true,
      )!;
      expect(nsfwDetail.isNsfw, isTrue);
      final relRail = nsfwDetail.sections
          .whereType<DetailMediaRailSection>()
          .single;
      expect(relRail.items.single.isNsfw, isTrue);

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
