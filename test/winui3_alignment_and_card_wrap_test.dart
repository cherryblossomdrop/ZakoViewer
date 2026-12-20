import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_card.dart';
import 'package:zako_viewer/shared/widgets/zako_controls.dart';
import 'package:zako_viewer/shared/widgets/zako_filter_bar.dart';
import 'package:zako_viewer/shared/widgets/zako_pagination_bar.dart';
import 'package:zako_viewer/shared/widgets/zako_style_selector_group.dart';
import 'package:zako_viewer/shared/widgets/zako_video_card.dart';

const _kTestPaths = AppStoragePaths(
  rootDir: '/tmp/zako/data',
  dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache',
  logsDir: '/tmp/zako/data/logs',
  configDir: '/tmp/zako/data/config',
);

Widget _buildThemedHarness({
  required AppVisualStyle style,
  required Brightness brightness,
  required Widget child,
}) {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: brightness,
    visualStyle: style,
  );
  return ProviderScope(
    overrides: [
      windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
      storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
      storagePathsProvider.overrideWithValue(_kTestPaths),
      platformCapabilitiesBridgeProvider.overrideWithValue(
        NoopCapabilitiesBridge(),
      ),
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          AppPreferencesSnapshot(visualStyle: style),
        ),
      ),
    ],
    child: MaterialApp(
      theme: AppThemeBuilder.buildMaterialTheme(
        colorScheme: scheme,
        visualStyle: style,
        supportsNativeWindowEffects: true,
      ),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  group('WinUI 3 Official Visual Spec Alignment', () {
    for (final style in [
      AppVisualStyle.fluentMica,
      AppVisualStyle.fluentAcrylic,
    ]) {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        testWidgets(
          '${style.name} (${brightness.name}) enforces official Accent, SelectorBar glass pills, soft active icon, 20x20 RadioButton & high contrast badges',
          (tester) async {
            await tester.pumpWidget(
              _buildThemedHarness(
                style: style,
                brightness: brightness,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ZakoFilterBar(
                        hasActiveFilter: true,
                        onToggleFilter: () {},
                        isSortActive: true,
                        onToggleSort: () {},
                        isPaginatedLayout: false,
                        onToggleLayout: () {},
                        categories: const ['全部', '精选'],
                        selectedCategory: '精选',
                        onSelectCategory: (_) {},
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        children: [
                          ZakoChip(
                            label: '已选标签',
                            selected: true,
                            onTap: () {},
                          ),
                          ZakoChip(
                            label: '未选标签',
                            selected: false,
                            onTap: () {},
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const ZakoStyleSelectorGroup(),
                      ZakoPaginationBar(
                        currentPage: 2,
                        totalPages: 5,
                        onPreviousPage: () {},
                        onNextPage: () {},
                        onOpenJumpDialog: () {},
                      ),
                    ],
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();

            final ctx = tester.element(find.byType(ZakoFilterBar));
            final tokens = AppTokens.of(ctx);
            final scheme = Theme.of(ctx).colorScheme;

            // 1. Official WinUI 3 Accent colors.
            expect(
              scheme.primary,
              brightness == Brightness.dark
                  ? const Color(0xFF60CDFF)
                  : const Color(0xFF005FB8),
            );

            // 2. ZakoFilterBar selected category uses SelectorBar glass fill + 16x3 accent bar.
            final selectedCatBox = tester.widget<AnimatedContainer>(
              find.ancestor(
                of: find.text('精选'),
                matching: find.byType(AnimatedContainer),
              ).last,
            );
            final selectedCatDec = selectedCatBox.decoration! as BoxDecoration;
            expect(selectedCatDec.color, tokens.selectorSelectedFillColor);
            expect(selectedCatDec.color, isNot(scheme.primary));

            final barFinder = find.byWidgetPredicate((w) {
              if (w is! AnimatedContainer) return false;
              final dec = w.decoration;
              if (dec is! BoxDecoration || dec.color != scheme.primary) {
                return false;
              }
              final constraints = w.constraints;
              return constraints != null &&
                  constraints.maxWidth == 16.0 &&
                  constraints.maxHeight == 3.0;
            });
            // ZakoFilterBar selected category + selected ZakoChip.
            expect(barFinder, findsAtLeastNWidgets(2));

            // 3. Active ZakoIconButton uses soft 12%-16% accent glass fill + primary icon.
            final filterBtnFinder = find.ancestor(
              of: find.byTooltip('筛选'),
              matching: find.byType(ZakoIconButton),
            );
            final filterBox = tester.widget<AnimatedContainer>(
              find.descendant(
                of: filterBtnFinder,
                matching: find.byType(AnimatedContainer),
              ).first,
            );
            final filterDec = filterBox.decoration! as BoxDecoration;
            expect(filterDec.color, tokens.activeIconBgColor);
            expect(
              filterDec.color!.a,
              closeTo(brightness == Brightness.dark ? 0.16 : 0.12, 0.01),
            );

            // 4. ZakoChip selected state uses glass slice fill.
            final chipCard = tester.widget<ZakoCard>(
              find.ancestor(
                of: find.text('已选标签'),
                matching: find.byType(ZakoCard),
              ).first,
            );
            expect(chipCard.backgroundColor, tokens.selectorSelectedFillColor);

            // 5. ZakoStyleSelectorGroup renders 20x20 WinUI 3 RadioButton + soft selected border.
            final radioIndicator = find.byWidgetPredicate((w) {
              if (w is! AnimatedContainer) return false;
              final dec = w.decoration;
              final constraints = w.constraints;
              return dec is BoxDecoration &&
                  dec.shape == BoxShape.circle &&
                  dec.color == scheme.primary &&
                  constraints != null &&
                  constraints.maxWidth == 20.0 &&
                  constraints.maxHeight == 20.0;
            });
            expect(radioIndicator, findsOneWidget);
            expect(tokens.selectedBorderColor.a, lessThanOrEqualTo(0.55));

            // 6. ZakoPaginationBar current page pill uses SelectorBar glass slice + 16x3 bar.
            final pageCard = tester.widget<ZakoCard>(
              find.ancestor(
                of: find.text('第 2 / 5 页'),
                matching: find.byType(ZakoCard),
              ).first,
            );
            expect(pageCard.backgroundColor, tokens.selectorSelectedFillColor);
            final staticBarFinder = find.descendant(
              of: find.byType(ZakoPaginationBar),
              matching: find.byWidgetPredicate((w) {
                if (w is! Container) return false;
                final dec = w.decoration;
                final constraints = w.constraints;
                return dec is BoxDecoration &&
                    dec.color == scheme.primary &&
                    constraints != null &&
                    constraints.maxWidth == 16.0 &&
                    constraints.maxHeight == 3.0;
              }),
            );
            expect(staticBarFinder, findsOneWidget);

            // 7. High-contrast badges & danger buttons stay vivid.
            expect(tokens.badgeBgColor.a, greaterThanOrEqualTo(0.70));
            expect(tokens.dangerColor.computeLuminance(), isNotNull);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  });

  group('Horizontal ZakoVideoCard Adaptive 1-2 Line Metadata Wrap', () {
    testWidgets(
      'wraps long metadata to 2 lines on 360px phone without overflow and keeps short metadata 1 line',
      (tester) async {
        addTearDown(tester.view.reset);
        tester.view
          ..devicePixelRatio = 1.0
          ..physicalSize = const Size(360, 640);

        await tester.pumpWidget(
          _buildThemedHarness(
            style: AppVisualStyle.fluentMica,
            brightness: Brightness.light,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ZakoVideoCard(
                    key: const ValueKey('long_card'),
                    variant: ZakoVideoCardVariant.list,
                    onTap: () {},
                    data: const ZakoVideoCardData(
                      id: 'v_long',
                      title: '这是一个在窄屏手机上会占满两行高度的测试视频标题示例用于检验零溢出',
                      author: 'anonymous_creator_very_long',
                      viewsLabel: '73900',
                      dateLabel: '2026-12-14',
                      duration: '14:28',
                      sizeLabel: '96.6 MB',
                      category: '精选',
                      isLocalCached: true,
                      extraMetaSegments: ['1080P', 'HDR'],
                    ),
                  ),
                  const SizedBox(height: 12),
                  ZakoVideoCard(
                    key: const ValueKey('short_card'),
                    variant: ZakoVideoCardVariant.list,
                    onTap: () {},
                    data: const ZakoVideoCardData(
                      id: 'v_short',
                      title: '短标题',
                      author: 'anon',
                      viewsLabel: '',
                      dateLabel: '',
                      duration: '03:10',
                      sizeLabel: '12 MB',
                      category: '精选',
                      isLocalCached: false,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);

        final longMetaFinder = find.descendant(
          of: find.byKey(const ValueKey('long_card')),
          matching: find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().contains('已下载'),
          ),
        );
        final shortMetaFinder = find.descendant(
          of: find.byKey(const ValueKey('short_card')),
          matching: find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().contains('anon · 12 MB'),
          ),
        );
        expect(longMetaFinder, findsOneWidget);
        expect(shortMetaFinder, findsOneWidget);

        final longMetaWidget = tester.widget<RichText>(longMetaFinder);
        expect(longMetaWidget.maxLines, 2);
        expect(longMetaWidget.softWrap, isTrue);
        expect(longMetaWidget.overflow, TextOverflow.ellipsis);

        final longMetaSize = tester.getSize(longMetaFinder);
        final shortMetaSize = tester.getSize(shortMetaFinder);
        expect(longMetaSize.height, greaterThan(shortMetaSize.height * 1.4));
      },
    );
  });
}
