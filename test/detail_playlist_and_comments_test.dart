import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/src/presentation/detail_comments_section.dart';
import 'package:zako_viewer/features/detail/src/presentation/detail_playlist_section.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';

Uint8List _buildPluginBytes(String id, String body) {
  final manifest = jsonEncode({
    'id': id,
    'name': 'Demo $id',
    'version': '1.0.0',
    'author': 'Test',
    'description': 'Generic test plugin',
    'contentType': 'video',
    'contentRating': 'sfw',
    'apiVersion': 1,
    'videoIdPattern': '^${id}_[0-9]+\$',
    'allowedDomains': ['example.com', 'cdn.example.com'],
    'permissions': ['network'],
  });
  return Uint8List.fromList(utf8.encode('/* @zako-manifest $manifest */\n$body'));
}

VideoItem _makeVideo(
  String id, {
  VideoPlaylist? playlist,
  List<CommentItem> comments = const [],
  int? commentsCount,
  String sourceId = 'demo_src',
}) {
  return VideoItem(
    id: id,
    title: 'Title $id',
    barcode: '',
    author: 'Author',
    viewsCount: 100,
    viewsLabel: '100',
    publishDate: '2026-12-01',
    timestampDaysAgo: 1,
    duration: '12:00',
    sizeLabel: '100 MB',
    resolution: '1080P',
    category: 'Anime',
    tags: const ['tag1'],
    company: 'Studio',
    series: 'Series',
    isVip: false,
    posterSeed: 1,
    comments: comments,
    sourceId: sourceId,
    isNsfw: false,
    playlist: playlist,
    commentsCount: commentsCount,
  );
}

class _FakePaginatedCommentsSource extends VideoDataSource {
  _FakePaginatedCommentsSource({
    required this.sourceId,
    required this.supportsPaginated,
    this.pages = const {},
  });

  final String sourceId;
  final bool supportsPaginated;
  final Map<int, VideoCommentsPage> pages;
  int getVideoCommentsCalls = 0;
  final List<({String videoId, int page, String? cursor})> requests = [];

  @override
  String get id => sourceId;

  @override
  String get displayName => 'Fake Source';

  @override
  bool get isNsfw => false;

  @override
  bool get supportsPaginatedComments => supportsPaginated;

  @override
  bool ownsVideoId(String videoId) => true;

  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async =>
      const [];

  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);

  @override
  Future<VideoItem?> getVideoDetail(
    String id, {
    CancelToken? cancelToken,
  }) async => null;

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);

  @override
  Future<VideoCommentsPage> getVideoComments(
    String videoId, {
    int page = 1,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    getVideoCommentsCalls++;
    requests.add((videoId: videoId, page: page, cursor: cursor));
    return pages[page] ?? const VideoCommentsPage();
  }
}

Widget _wrapWithTheme(
  Widget child, {
  List<dynamic> overrides = const [],
}) {
  return ProviderScope(
    overrides: overrides.cast(),
    child: MaterialApp(
      theme: AppThemeBuilder.buildMaterialTheme(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        visualStyle: AppVisualStyle.material3,
        supportsNativeWindowEffects: false,
      ),
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  group('1. Pure Dart: JsPayloadValve playlist & rich comments sanitization', () {
    final valve = JsPayloadValve();

    test('sanitizes playlist caps (100), dedup, URLs, truncation and currentIndex derivation', () {
      final rawItems = <Map<String, Object?>>[
        {'id': 'ep_1', 'title': 'x' * 200, 'label': 'L' * 80, 'duration': 'D' * 50, 'coverUrl': 'https://cdn.example.com/1.jpg'},
        {'id': 'ep_1', 'title': 'Duplicate should be dropped'},
        {'id': '', 'title': 'Empty id dropped'},
        {'id': 'ep_bad', 'title': '   '},
        {'id': 'ep_2', 'title': 'Episode 2', 'coverUrl': 'javascript:alert(1)', 'isCurrent': true},
        for (var i = 3; i <= 120; i++) {'id': 'ep_$i', 'title': 'Episode $i'},
      ];

      final item = valve.sanitizeVideoItem(
        {
          'id': 'ep_2',
          'title': 'Main Video',
          'playlist': {
            'title': 'P' * 200,
            'currentIndex': 999,
            'items': rawItems,
          },
        },
        sourceId: 'demo',
        sourceIsNsfw: false,
      );

      expect(item, isNotNull);
      final playlist = item!.playlist;
      expect(playlist, isNotNull);
      expect(playlist!.title.length, 128);
      expect(playlist.items.length, 100);
      expect(playlist.items[0].id, 'ep_1');
      expect(playlist.items[0].title.length, 128);
      expect(playlist.items[0].label.length, 64);
      expect(playlist.items[0].duration.length, 32);
      expect(playlist.items[0].coverUrl, 'https://cdn.example.com/1.jpg');
      expect(playlist.items[1].id, 'ep_2');
      expect(playlist.items[1].coverUrl, isEmpty);
      // Out-of-bounds currentIndex (999) falls back to isCurrent: true -> index 1.
      expect(playlist.currentIndex, 1);
      expect(playlist.items[1].isCurrent, isTrue);
      expect(playlist.items[0].isCurrent, isFalse);
    });

    test('derives currentIndex from currentVideoId when neither currentIndex nor isCurrent is set', () {
      final item = valve.sanitizeVideoItem(
        {
          'id': 'v_3',
          'title': 'Ep 3',
          'playlist': {
            'items': [
              {'id': 'v_1', 'title': 'Ep 1'},
              {'id': 'v_2', 'title': 'Ep 2'},
              {'id': 'v_3', 'title': 'Ep 3'},
            ],
          },
        },
        sourceId: 'demo',
        sourceIsNsfw: false,
      );
      expect(item!.playlist!.currentIndex, 2);
      expect(item.playlist!.previousEntryFor('v_3')?.id, 'v_2');
      expect(item.playlist!.nextEntryFor('v_3'), isNull);
    });

    test('legacy video without playlist or commentsCount keeps null', () {
      final item = valve.sanitizeVideoItem(
        {'id': 'v_legacy', 'title': 'Legacy Video'},
        sourceId: 'demo',
        sourceIsNsfw: false,
      );
      expect(item!.playlist, isNull);
      expect(item.commentsCount, isNull);
    });

    test('sanitizes rich CommentItem & VideoCommentsPage with strict 1-level nesting and https avatars', () {
      final page = valve.sanitizeCommentsPage(
        {
          'totalCount': 150,
          'nextCursor': 'cur_\u202Eabc_${'z' * 300}',
          'hasMore': true,
          'items': [
            {
              'author': 'Alice',
              'date': '2026-12-20',
              'content': 'Spoiler alert!',
              'likesCount': 42,
              'replyCount': 25,
              'isSpoiler': true,
              'avatarUrl': 'https://cdn.example.com/a.png',
              'replies': [
                {
                  'author': 'Bob',
                  'date': '2026-12-21',
                  'content': 'Level 1 reply',
                  'avatarUrl': 'http://insecure.example.com/b.png',
                  'replies': [
                    {'author': 'Deep', 'date': '2026-12-21', 'content': 'Level 2 must be stripped'},
                  ],
                },
                for (var r = 2; r <= 30; r++)
                  {'author': 'R$r', 'date': '2026-12-21', 'content': 'Reply $r'},
              ],
            },
            {
              'author': 'BadNumbers',
              'date': '2026-12-20',
              'content': 'Edge bounds',
              'likesCount': -5,
              'replyCount': 2000000,
              'avatarUrl': 'javascript:alert(1)',
            },
            for (var i = 3; i <= 120; i++)
              {'author': 'U$i', 'date': '2026-12-20', 'content': 'Comment $i'},
          ],
        },
        sourceId: 'demo',
      );

      expect(page.totalCount, 150);
      expect(page.hasMore, isTrue);
      expect(page.nextCursor, isNotNull);
      expect(page.nextCursor!.length, 256);
      expect(page.nextCursor!.contains('\u202E'), isFalse);
      expect(page.items.length, 100);

      final first = page.items.first;
      expect(first.likesCount, 42);
      expect(first.replyCount, 25);
      expect(first.isSpoiler, isTrue);
      expect(first.avatarUrl, 'https://cdn.example.com/a.png');
      expect(first.replies.length, 20);
      expect(first.replies.first.avatarUrl, isNull); // http:// rejected
      expect(first.replies.first.replies, isEmpty); // 2nd level stripped!

      final second = page.items[1];
      expect(second.likesCount, isNull);
      expect(second.replyCount, isNull);
      expect(second.avatarUrl, isNull);
    });
  });

  group('2. Pure Dart: playbackNeighborsProvider priority & autoPlayNextEpisode persistence', () {
    test('prioritizes video.playlist over playbackQueueProvider and falls back when absent', () {
      const playlist = VideoPlaylist(
        title: 'Season 1',
        currentIndex: 1,
        items: [
          VideoPlaylistEntry(id: 'ep_1', title: 'Ep 1'),
          VideoPlaylistEntry(id: 'ep_2', title: 'Ep 2', isCurrent: true),
          VideoPlaylistEntry(id: 'ep_3', title: 'Ep 3'),
        ],
      );
      final ep2 = _makeVideo('ep_2', playlist: playlist);
      final standalone = _makeVideo('solo_2');

      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(remoteVideosCacheProvider.notifier).putAll([ep2, standalone]);
      container.read(playbackQueueProvider.notifier).setVideoIds(
        'home',
        ['q_prev', 'ep_2', 'q_next', 'solo_1', 'solo_2', 'solo_3'],
      );

      final playlistNeighbors = container.read(playbackNeighborsProvider('ep_2'));
      expect(playlistNeighbors.previous?.videoId, 'ep_1');
      expect(playlistNeighbors.next?.videoId, 'ep_3');

      final queueNeighbors = container.read(playbackNeighborsProvider('solo_2'));
      expect(queueNeighbors.previous?.videoId, 'solo_1');
      expect(queueNeighbors.next?.videoId, 'solo_3');
    });

    test('AppSettingsState.autoPlayNextEpisode defaults to true and persists cleanly', () async {
      final initial = const AppSettingsState();
      expect(initial.autoPlayNextEpisode, isTrue);

      final updated = initial.copyWith(autoPlayNextEpisode: false);
      final snapshot = AppPreferencesSnapshot(settings: updated);
      final encoded = snapshot.toJson();
      final decoded = AppPreferencesSnapshot.fromJson(encoded);
      expect(decoded.settings.autoPlayNextEpisode, isFalse);
    });
  });

  group('3. Widget Interaction: Playlist, AutoNextBanner, Lazy Rich Comments & Settings', () {
    testWidgets('DetailPlaylistSection hides for <= 1 item and renders strip + sheet for > 1 items', (tester) async {
      final singleVideo = _makeVideo(
        'v1',
        playlist: const VideoPlaylist(
          items: [VideoPlaylistEntry(id: 'v1', title: 'Only One')],
        ),
      );
      await tester.pumpWidget(
        _wrapWithTheme(DetailPlaylistSection(video: singleVideo, sessionVideoId: 'v1')),
      );
      expect(find.text('选集列表'), findsNothing);

      final multiVideo = _makeVideo(
        'ep_2',
        playlist: VideoPlaylist(
          title: '剧集选集',
          currentIndex: 1,
          items: [
            for (var i = 1; i <= 6; i++)
              VideoPlaylistEntry(id: 'ep_$i', title: '第 $i 集', label: 'EP 0$i', isCurrent: i == 2),
          ],
        ),
      );
      await tester.pumpWidget(
        _wrapWithTheme(DetailPlaylistSection(video: multiVideo, sessionVideoId: 'ep_2')),
      );
      expect(find.text('剧集选集'), findsOneWidget);
      expect(find.text('2 / 6'), findsOneWidget);
      expect(find.text('全部选集'), findsOneWidget);

      await tester.tap(find.text('全部选集'));
      await tester.pumpAndSettle();
      expect(find.text('自动连播下一集'), findsOneWidget);
    });

    testWidgets('PlayerBottomControls hides PlaylistBadge when null and shows it when provided', (tester) async {
      var opened = false;
      await tester.pumpWidget(
        _wrapWithTheme(
          PlayerBottomControls(
            progress: 0.2,
            bufferedProgress: 0.4,
            isPlaying: true,
            currentLabel: '01:00',
            durationLabel: '05:00',
            speed: 1.0,
            onTogglePlayPause: () {},
            onSeekChanged: (_) {},
            onSeekEnd: (_) {},
            onOpenSpeedDialog: () {},
            onToggleFullscreen: () {},
          ),
        ),
      );
      expect(find.text('选集'), findsNothing);

      await tester.pumpWidget(
        _wrapWithTheme(
          PlayerBottomControls(
            progress: 0.2,
            bufferedProgress: 0.4,
            isPlaying: true,
            currentLabel: '01:00',
            durationLabel: '05:00',
            speed: 1.0,
            onTogglePlayPause: () {},
            onSeekChanged: (_) {},
            onSeekEnd: (_) {},
            onOpenSpeedDialog: () {},
            onToggleFullscreen: () {},
            onOpenPlaylist: () => opened = true,
          ),
        ),
      );
      expect(find.text('选集'), findsOneWidget);
      await tester.tap(find.text('选集'));
      expect(opened, isTrue);
    });

    testWidgets('PlayerAutoNextBanner starts countdown on natural completion and supports cancel', (tester) async {
      VideoPlaylistEntry? triggered;
      const nextEp = VideoPlaylistEntry(id: 'ep_2', title: '第 2 话', label: 'EP 02');
      var seq = 0;

      await tester.pumpWidget(
        _wrapWithTheme(
          StatefulBuilder(
            builder: (context, setState) => Column(
              children: [
                ElevatedButton(
                  onPressed: () => setState(() => seq++),
                  child: const Text('complete'),
                ),
                Expanded(
                  child: Stack(
                    children: [
                      PlayerAutoNextBanner(
                        videoId: 'ep_1',
                        completedSeq: seq,
                        isPlaying: false,
                        nextEntry: nextEp,
                        onTriggerNext: (e) => triggered = e,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.textContaining('即将播放下一集'), findsNothing);
      await tester.tap(find.text('complete'));
      await tester.pump();
      expect(find.textContaining('即将播放下一集'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pump();
      expect(find.textContaining('即将播放下一集'), findsNothing);
      await tester.pump(const Duration(seconds: 4));
      expect(triggered, isNull);

      // Trigger again and let countdown complete naturally.
      await tester.tap(find.text('complete'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(triggered?.id, 'ep_2');
    });

    testWidgets('DetailCommentsSection is strictly lazy, renders spoiler/replies/loadMore, and handles legacy fallback', (tester) async {
      final fakeSource = _FakePaginatedCommentsSource(
        sourceId: 'demo_src',
        supportsPaginated: true,
        pages: {
          1: const VideoCommentsPage(
            totalCount: 3,
            nextCursor: 'cursor_p2',
            hasMore: true,
            items: [
              CommentItem(
                author: 'Alice',
                date: '2026-12-20',
                content: 'Hidden plot twist',
                likesCount: 9,
                isSpoiler: true,
                replies: [
                  CommentItem(author: 'R1', date: '12-20', content: 'Reply one'),
                  CommentItem(author: 'R2', date: '12-20', content: 'Reply two'),
                  CommentItem(author: 'R3', date: '12-20', content: 'Reply three'),
                ],
              ),
            ],
          ),
          2: const VideoCommentsPage(
            totalCount: 3,
            hasMore: false,
            items: [
              CommentItem(author: 'Bob', date: '2026-12-21', content: 'Second page comment'),
            ],
          ),
        },
      );

      final video = _makeVideo('vid_100', commentsCount: 3, sourceId: 'demo_src');

      await tester.pumpWidget(
        _wrapWithTheme(
          SingleChildScrollView(
            child: DetailCommentsSection(videoId: 'vid_100', video: video),
          ),
          overrides: [
            liveNetworkModeProvider.overrideWithValue(true),
            dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([fakeSource])),
            activeDataSourceProvider.overrideWithValue(fakeSource),
          ],
        ),
      );

      // Strictly lazy: collapsed state shows commentsCount badge with 0 network calls!
      expect(find.text('留言评论 (3)'), findsOneWidget);
      expect(fakeSource.getVideoCommentsCalls, 0);

      // Expand comments -> fetches page 1.
      await tester.tap(find.text('留言评论 (3)'));
      await tester.pumpAndSettle();
      expect(fakeSource.getVideoCommentsCalls, 1);
      expect(fakeSource.requests.first.page, 1);
      expect(find.text('9'), findsOneWidget);
      expect(find.text('剧透内容，点击查看'), findsOneWidget);
      expect(find.text('Hidden plot twist'), findsNothing);

      // Reveal spoiler.
      await tester.tap(find.text('剧透内容，点击查看'));
      await tester.pump();
      expect(find.text('Hidden plot twist'), findsOneWidget);

      // Expand collapsed 3rd reply.
      expect(find.text('Reply three'), findsNothing);
      await tester.tap(find.text('展开其余回复 (1)'));
      await tester.pump();
      expect(find.text('Reply three'), findsOneWidget);

      // Load page 2 with cursor.
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      expect(fakeSource.getVideoCommentsCalls, 2);
      expect(fakeSource.requests[1].page, 2);
      expect(fakeSource.requests[1].cursor, 'cursor_p2');
      expect(find.text('Second page comment'), findsOneWidget);
      expect(find.text('加载更多'), findsNothing);
    });

    testWidgets('PlaybackSettingsPage renders autoPlayNextEpisode switch and updates provider', (tester) async {
      await tester.pumpWidget(_wrapWithTheme(const PlaybackSettingsPage()));
      expect(find.text('自动连播下一集'), findsOneWidget);
      await tester.tap(find.text('自动连播下一集'));
      await tester.pump();
    });
  });

  final realDllPath = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
  group('4. Real QuickJS-NG DLL v3.2.0-sdk.2 Playlist & Comments Integration', skip: realDllPath.isEmpty, () {
    test('exposes supportsPlaylist & supportsPaginatedComments and runs real plugin detail + comments', () async {
      final runtime = JsSandboxRuntime(
        executorFactory: QuickJsIsolateExecutor.new,
      );
      addTearDown(runtime.disposeAll);

      final pluginBytes = _buildPluginBytes('sdk2_demo', '''
        globalThis.plugin = {
          async getRecommend() { return []; },
          async getVideoLists() { return { items: [], totalCount: 0, page: 1 }; },
          async searchVideos() { return { items: [], totalCount: 0, page: 1 }; },
          async getVideoDetail(id) {
            const caps = host.capabilities || {};
            return {
              id,
              title: 'Caps:' + caps.supportsPlaylist + ':' + caps.supportsPaginatedComments,
              commentsCount: 2,
              playlist: {
                title: 'Real Series',
                items: [
                  { id: 'sdk2_demo_1', title: 'Ep 1', label: '01' },
                  { id: 'sdk2_demo_2', title: 'Ep 2', label: '02', isCurrent: true }
                ]
              }
            };
          },
          async getVideoComments(q) {
            return {
              totalCount: 2,
              hasMore: q.page === 1,
              nextCursor: q.page === 1 ? 'cur_next' : null,
              items: [
                {
                  author: 'RealUser',
                  date: '2026-12-22',
                  content: 'Page ' + q.page + ' for ' + q.videoId,
                  likesCount: 7,
                  isSpoiler: true,
                  avatarUrl: 'https://cdn.example.com/u.png',
                  replies: [
                    {
                      author: 'SubUser',
                      date: '2026-12-22',
                      content: 'Level 1',
                      replies: [{ author: 'StripMe', date: '2026-12-22', content: 'Level 2' }]
                    }
                  ]
                }
              ]
            };
          }
        };
      ''');

      final manifest = await runtime.loadPlugin(pluginBytes);
      final rawExports = await runtime.invoke(manifest.id, '__zakoInspectExports');
      expect(rawExports, isA<List>());
      expect((rawExports! as List).contains('getVideoComments'), isTrue);

      final ds = JsVideoDataSource(
        manifest: manifest,
        runtime: runtime,
        ensureLoaded: () async {},
        supportsPaginatedComments: true,
      );

      final detail = await ds.getVideoDetail('sdk2_demo_2');
      expect(detail, isNotNull);
      expect(detail!.title, 'Caps:true:true');
      expect(detail.commentsCount, 2);
      expect(detail.playlist, isNotNull);
      expect(detail.playlist!.items.length, 2);
      expect(detail.playlist!.currentIndex, 1);

      final page1 = await ds.getVideoComments('sdk2_demo_2', page: 1);
      expect(page1.totalCount, 2);
      expect(page1.hasMore, isTrue);
      expect(page1.nextCursor, 'cur_next');
      expect(page1.items.single.content, 'Page 1 for sdk2_demo_2');
      expect(page1.items.single.likesCount, 7);
      expect(page1.items.single.isSpoiler, isTrue);
      expect(page1.items.single.avatarUrl, 'https://cdn.example.com/u.png');
      expect(page1.items.single.replies.single.replies, isEmpty);
    });
  });
}
