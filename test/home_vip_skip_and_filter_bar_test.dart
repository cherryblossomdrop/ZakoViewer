import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/shared/widgets/zako_filter_bar.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

VideoItem _makeVideo(String id, {bool locked = false}) {
  return VideoItem(
    id: id,
    sourceId: 'mock_video',
    title: 'Video $id',
    subtitle: locked ? 'locked' : 'Creator',
    publishDate: '2026-12-10',
    duration: '10:00',
    accessLock: locked
        ? const MediaAccessLock(badge: '受限', title: '受限内容')
        : null,
    posterSeed: 1,
  );
}

typedef _PageBuilder = Future<VideoPageResult> Function(
  int page,
  String category,
  String keyword,
  CancelToken? cancelToken,
);

class _ProbeMockDataSource extends VideoDataSource {
  _ProbeMockDataSource(this.onPage);

  final _PageBuilder onPage;
  final List<int> requestedPages = [];
  final List<CancelToken?> tokens = [];

  @override
  String get id => 'mock_video';

  @override
  String get displayName => 'Mock Video';

  @override
  SourceFilterCatalog get defaultFilterCatalog => const SourceFilterCatalog(
    sourceId: 'mock_video',
    categories: [
      SourceCategoryOption(label: '推荐'),
      SourceCategoryOption(label: '原创', value: 'original'),
      SourceCategoryOption(label: '科普', value: 'science'),
    ],
  );

  @override
  Future<VideoPageResult> getFeed({
    int page = 1,
    int limit = 20,
    String category = '',
    String sort = '',
    Map<String, Object?> filters = const {},
    VideoEntityFilter? entityFilter,
    String keyword = '',
    CancelToken? cancelToken,
  }) async {
    requestedPages.add(page);
    tokens.add(cancelToken);
    return onPage(page, category, keyword, cancelToken);
  }

  @override
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken}) async =>
      null;
}

Future<void> _waitUntilIdle(ProviderContainer container) async {
  for (var i = 0; i < 120; i++) {
    final s = container.read(homeFeedProvider);
    if (s.status != HomeFeedStatus.loading && !s.isLoadingMore) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Timed out waiting for HomeFeedNotifier');
}

ProviderContainer _createTestContainer({
  required VideoDataSource dataSource,
  HomeFeedProbeConfig probeConfig = const HomeFeedProbeConfig(
    probeDelay: Duration.zero,
    rateLimitBackoff: Duration.zero,
  ),
}) {
  final container = ProviderContainer(
    overrides: [
      appPreferencesStoreProvider.overrideWithValue(InMemoryAppPreferencesStore()),
      liveNetworkModeProvider.overrideWithValue(true),
      dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([dataSource])),
      activeContentSourceProvider.overrideWithValue(
        const ActiveContentSource(
          kind: ActiveContentSourceKind.video,
          sourceId: 'mock_video',
          displayName: 'Mock Video',
          isJsPlugin: true,
        ),
      ),
      homeFeedProbeConfigProvider.overrideWithValue(probeConfig),
    ],
  );
  container.read(settingsProvider.notifier).setActiveSourceId('mock_video');
  return container;
}

Widget _wrapMaterial(Widget child) {
  final scheme = AppThemeBuilder.resolveColorScheme(brightness: Brightness.light);
  return MaterialApp(
    theme: AppThemeBuilder.buildMaterialTheme(
      colorScheme: scheme,
      visualStyle: AppVisualStyle.material3,
      supportsNativeWindowEffects: false,
    ),
    home: Scaffold(body: child),
  );
}

void main() {
  group('Smart VIP page probing & waterfall backfill', () {
    test('paginated mode uses exponential+binary probe to skip 24 VIP-only pages', () async {
      const totalPages = 395;
      const pageSize = 30;
      final ds = _ProbeMockDataSource((page, tags, keyword, _) async {
        final vipOnly = page <= 24;
        return VideoPageResult(
          items: [
            for (var i = 0; i < pageSize; i++)
              _makeVideo('p${page}_$i', locked: vipOnly),
          ],
          totalCount: totalPages * pageSize,
          page: page,
          pageSize: pageSize,
        );
      });

      final container = _createTestContainer(dataSource: ds);
      addTearDown(container.dispose);
      final notifier = container.read(homeFeedProvider.notifier);
      await _waitUntilIdle(container);

      notifier.toggleLayoutMode();
      await _waitUntilIdle(container);
      ds.requestedPages.clear();

      notifier.submitSearch('-locked');
      await _waitUntilIdle(container);

      final state = container.read(homeFeedProvider);
      expect(state.status, HomeFeedStatus.ready);
      expect(state.currentPage, 25);
      expect(state.remoteItems.length, pageSize);
      expect(state.remoteItems.every((v) => !v.isAccessLocked), isTrue);
      expect(state.skipNoticeMessage, contains('24 页'));
      // Exponential + binary jump hits page 25 in ~10 requests instead of crawling 24 pages.
      expect(ds.requestedPages.length, lessThanOrEqualTo(12));
    });

    test('paginated navigation preserves boundary when going back into leading locked pages & skips middle gap', () async {
      const totalPages = 50;
      const pageSize = 20;
      final ds = _ProbeMockDataSource((page, category, keyword, _) async {
        // Pages 1..24 leading locked-only; pages 29..31 middle locked-only gap.
        final locked = page <= 24 || (page >= 29 && page <= 31);
        return VideoPageResult(
          items: [
            for (var i = 0; i < pageSize; i++)
              _makeVideo('p${page}_$i', locked: locked),
          ],
          totalCount: totalPages * pageSize,
          page: page,
          pageSize: pageSize,
        );
      });

      final container = _createTestContainer(dataSource: ds);
      addTearDown(container.dispose);
      final notifier = container.read(homeFeedProvider.notifier);
      await _waitUntilIdle(container);

      notifier.toggleLayoutMode();
      notifier.submitSearch('-locked');
      await _waitUntilIdle(container);
      expect(container.read(homeFeedProvider).currentPage, 25);

      // Going back from page 25 into 1..24 (all locked) restores page 25 instead of dead-end empty.
      notifier.goToPage(24, totalPages: totalPages, direction: -1);
      await _waitUntilIdle(container);
      expect(container.read(homeFeedProvider).currentPage, 25);
      expect(container.read(homeFeedProvider).remoteItems, isNotEmpty);
      expect(container.read(homeFeedProvider).skipNoticeMessage, contains('首个可看页'));

      // Navigate to page 28, then go forward to 29 -> skips gap 29..31 and lands on page 32.
      notifier.goToPage(28, totalPages: totalPages, direction: 1);
      await _waitUntilIdle(container);
      expect(container.read(homeFeedProvider).currentPage, 28);

      notifier.goToPage(29, totalPages: totalPages, direction: 1);
      await _waitUntilIdle(container);
      expect(container.read(homeFeedProvider).currentPage, 32);

      // Going back from 32 -> 31 skips 31..29 backward and lands cleanly on page 28.
      notifier.goToPage(31, totalPages: totalPages, direction: -1);
      await _waitUntilIdle(container);
      expect(container.read(homeFeedProvider).currentPage, 28);
    });

    test('probe cap exposes continueForwardProbe & handles 429 retry without false empty state', () async {
      const totalPages = 100;
      const pageSize = 20;
      var retried429Once = false;
      final ds = _ProbeMockDataSource((page, category, keyword, _) async {
        if (page == 19 && !retried429Once) {
          retried429Once = true;
          throw const DataSourceException(429, 'Too many requests');
        }
        final locked = page <= 18;
        return VideoPageResult(
          items: [
            for (var i = 0; i < pageSize; i++)
              _makeVideo('p${page}_$i', locked: locked),
          ],
          totalCount: totalPages * pageSize,
          page: page,
          pageSize: pageSize,
        );
      });

      final container = _createTestContainer(
        dataSource: ds,
        probeConfig: const HomeFeedProbeConfig(
          maxProbeRequests: 4,
          probeDelay: Duration.zero,
          rateLimitBackoff: Duration.zero,
        ),
      );
      addTearDown(container.dispose);
      final notifier = container.read(homeFeedProvider.notifier);
      await _waitUntilIdle(container);

      notifier.toggleLayoutMode();
      notifier.submitSearch('-locked');
      await _waitUntilIdle(container);

      final cappedState = container.read(homeFeedProvider);
      expect(cappedState.status, HomeFeedStatus.ready);
      expect(cappedState.remoteItems, isEmpty);
      expect(cappedState.canContinueProbeForward, isTrue);
      expect(cappedState.probeLastPage, 16);

      // Continuing forward from 17 resolves page 19 within 3 probes despite single 429.
      await notifier.continueForwardProbe();
      await _waitUntilIdle(container);
      final resumed = container.read(homeFeedProvider);
      expect(resumed.canContinueProbeForward, isFalse);
      expect(resumed.currentPage, 19);
      expect(resumed.remoteItems.length, pageSize);
    });

    test('waterfall mode auto-skips leading empty pages, backfills sparse first batch, and skips gaps on loadMore', () async {
      const totalPages = 60;
      const pageSize = 20;
      final ds = _ProbeMockDataSource((page, category, keyword, _) async {
        // Pages 1..24 are leading locked-only pages; pages 33..35 form a later gap.
        if (page <= 24 || (page >= 33 && page <= 35)) {
          return VideoPageResult(
            items: [
              for (var i = 0; i < pageSize; i++)
                _makeVideo('p${page}_$i', locked: true),
            ],
            totalCount: totalPages * pageSize,
            page: page,
            pageSize: pageSize,
          );
        }
        if (page == 25) {
          // Sparse page: 4 open + 16 locked -> triggers waterfall backfill from page 26.
          return VideoPageResult(
            items: [
              for (var i = 0; i < 4; i++) _makeVideo('p25_free_$i', locked: false),
              for (var i = 0; i < 16; i++) _makeVideo('p25_vip_$i', locked: true),
            ],
            totalCount: totalPages * pageSize,
            page: page,
            pageSize: pageSize,
          );
        }
        return VideoPageResult(
          items: [
            for (var i = 0; i < 15; i++) _makeVideo('p${page}_free_$i', locked: false),
          ],
          totalCount: totalPages * pageSize,
          page: page,
          pageSize: pageSize,
        );
      });

      final container = _createTestContainer(dataSource: ds);
      addTearDown(container.dispose);
      final notifier = container.read(homeFeedProvider.notifier);
      await _waitUntilIdle(container);

      notifier.submitSearch('-locked');
      await _waitUntilIdle(container);

      final firstBatch = container.read(homeFeedProvider);
      expect(firstBatch.currentPage, 26);
      expect(firstBatch.remoteItems.length, 19);
      expect(firstBatch.remoteItems.every((v) => !v.isAccessLocked), isTrue);

      // Advance through open pages 27..32 and verify loadMore skips gap 33..35 -> 36.
      for (var expected = 27; expected <= 32; expected++) {
        await notifier.loadMore();
        expect(container.read(homeFeedProvider).currentPage, expected);
      }
      await notifier.loadMore();
      final afterLoadMore = container.read(homeFeedProvider);
      expect(afterLoadMore.currentPage, 36);
      expect(afterLoadMore.remoteItems.length, 19 + 6 * 15 + 15);
    });

    test('applying client exclusion filter while already on page 1 immediately triggers smart jump', () async {
      const totalPages = 40;
      const pageSize = 20;
      final ds = _ProbeMockDataSource((page, category, keyword, _) async {
        final locked = page <= 24;
        return VideoPageResult(
          items: [
            for (var i = 0; i < pageSize; i++)
              _makeVideo('p${page}_$i', locked: locked),
          ],
          totalCount: totalPages * pageSize,
          page: page,
          pageSize: pageSize,
        );
      });

      final container = _createTestContainer(dataSource: ds);
      addTearDown(container.dispose);
      final notifier = container.read(homeFeedProvider.notifier);
      await _waitUntilIdle(container);

      notifier.selectCategory('原创');
      await _waitUntilIdle(container);
      expect(container.read(homeFeedProvider).currentPage, 1);

      // Apply NOT filter without changing category.
      notifier.submitSearch('-locked');
      await _waitUntilIdle(container);
      expect(container.read(homeFeedProvider).currentPage, 25);
      expect(container.read(homeFeedProvider).remoteItems.every((v) => !v.isAccessLocked), isTrue);
    });

    test('switching category mid-probe cancels in-flight CancelToken immediately', () async {
      final stalledCompleter = Completer<VideoPageResult>();
      CancelToken? exclusiveToken;
      final ds = _ProbeMockDataSource((page, category, keyword, cancelToken) async {
        if (category == 'original' && page == 2) {
          exclusiveToken = cancelToken;
          return stalledCompleter.future;
        }
        if (category == 'original' && page == 1) {
          return VideoPageResult(
            items: [_makeVideo('vip1', locked: true)],
            totalCount: 200,
            page: 1,
            pageSize: 20,
          );
        }
        return VideoPageResult(
          items: [_makeVideo('cn1', locked: false)],
          totalCount: 20,
          page: 1,
          pageSize: 20,
        );
      });

      final container = _createTestContainer(dataSource: ds);
      addTearDown(container.dispose);
      final notifier = container.read(homeFeedProvider.notifier);
      await _waitUntilIdle(container);

      notifier.selectCategory('原创');
      await _waitUntilIdle(container);
      notifier.submitSearch('-locked');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(exclusiveToken, isNotNull);
      expect(exclusiveToken!.isCancelled, isFalse);

      // Switch category while page-2 probe is suspended.
      notifier.selectCategory('科普');
      await _waitUntilIdle(container);

      expect(exclusiveToken!.isCancelled, isTrue);
      final settled = container.read(homeFeedProvider);
      expect(settled.selectedCategory, '科普');
      expect(settled.remoteItems.single.id, 'cn1');
    });
  });

  group('Simplified ZakoFilterBar & HomePage integration', () {
    testWidgets('ZakoFilterBar hides tag list by default and shows single clearable chip when active', (tester) async {
      var cleared = false;
      await tester.pumpWidget(
        _wrapMaterial(
          ZakoFilterBar(
            hasActiveFilter: false,
            onToggleFilter: () {},
            isSortActive: false,
            onToggleSort: () {},
            isPaginatedLayout: false,
            onToggleLayout: () {},
            categories: const ['推荐', '热门', '最新', '原创', '教程'],
            selectedCategory: '推荐',
            onSelectCategory: (_) {},
          ),
        ),
      );

      expect(find.text('推荐'), findsOneWidget);
      expect(find.text('原创'), findsOneWidget);
      expect(find.text('科技'), findsNothing);
      expect(find.text('纪录片'), findsNothing);

      await tester.pumpWidget(
        _wrapMaterial(
          ZakoFilterBar(
            hasActiveFilter: true,
            onToggleFilter: () {},
            isSortActive: false,
            onToggleSort: () {},
            isPaginatedLayout: false,
            onToggleLayout: () {},
            categories: const ['推荐', '热门', '最新', '原创', '教程'],
            selectedCategory: '推荐',
            onSelectCategory: (_) {},
            activeTag: '科技',
            onClearActiveTag: () => cleared = true,
          ),
        ),
      );

      expect(find.text('科技'), findsOneWidget);
      expect(find.text('纪录片'), findsNothing);

      await tester.tap(find.text('科技'));
      await tester.pump();
      expect(cleared, isTrue);
    });

    testWidgets('HomePage shows continue-probe action on cap and renders/clears single active tag chip', (tester) async {
      addTearDown(ZakoToast.dismiss);
      const totalPages = 60;
      const pageSize = 20;
      final ds = _ProbeMockDataSource((page, category, keyword, _) async {
        final locked = page <= 18;
        return VideoPageResult(
          items: [
            for (var i = 0; i < pageSize; i++)
              _makeVideo('p${page}_$i', locked: locked),
          ],
          totalCount: totalPages * pageSize,
          page: page,
          pageSize: pageSize,
        );
      });

      final container = _createTestContainer(
        dataSource: ds,
        probeConfig: const HomeFeedProbeConfig(
          maxProbeRequests: 4,
          probeDelay: Duration.zero,
          rateLimitBackoff: Duration.zero,
        ),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _wrapMaterial(const HomePage()),
        ),
      );
      await tester.pumpAndSettle();

      // Default bar has categories, no expanded sub-tags like 科技 / 纪录片.
      expect(find.text('原创'), findsOneWidget);
      expect(find.text('科技'), findsNothing);

      // Trigger capped empty-page probe -> shows continue button; tapping continues to page 19.
      container.read(homeFeedProvider.notifier).submitSearch('-locked');
      await tester.pumpAndSettle();
      expect(find.text('继续向后查找'), findsOneWidget);

      await tester.tap(find.text('继续向后查找'));
      await tester.pumpAndSettle();
      expect(container.read(homeFeedProvider).currentPage, 19);
      expect(find.text('Video p19_0'), findsOneWidget);
      ZakoToast.dismiss();
      await tester.pump(const Duration(seconds: 3));
    });
  });
}
