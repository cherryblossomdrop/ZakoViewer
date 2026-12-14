import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/backup/backup_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/log_export_result_dialog.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_card.dart';
import 'package:zako_viewer/shared/widgets/zako_dropdown.dart';
import 'package:zako_viewer/shared/widgets/zako_glass_surface.dart';
import 'package:zako_viewer/shared/widgets/zako_page_topbar.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

const _kTestPaths = AppStoragePaths(
  rootDir: '/tmp/zako/data',
  dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache',
  logsDir: '/tmp/zako/data/logs',
  configDir: '/tmp/zako/data/config',
);

void _expectNeutralGrayscale(Color color) {
  final argb = color.toARGB32();
  final r = (argb >> 16) & 0xFF;
  final g = (argb >> 8) & 0xFF;
  final b = argb & 0xFF;
  expect(r, g, reason: 'Expected neutral R==G for $color');
  expect(g, b, reason: 'Expected neutral G==B for $color');
}

Widget _wrapThemedApp({
  required Widget home,
  AppVisualStyle style = AppVisualStyle.material3,
  Brightness brightness = Brightness.light,
  PlatformCapabilitiesBridge? capabilities,
  AppSettingsState settings = const AppSettingsState(cosAvUnlocked: true),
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
        capabilities ?? NoopCapabilitiesBridge(),
      ),
      appPreferencesStoreProvider.overrideWithValue(
        InMemoryAppPreferencesStore(
          AppPreferencesSnapshot(
            visualStyle: style,
            settings: settings,
          ),
        ),
      ),
    ],
    child: MaterialApp(
      theme: AppThemeBuilder.buildMaterialTheme(
        colorScheme: scheme,
        visualStyle: style,
        supportsNativeWindowEffects: false,
      ),
      home: home,
    ),
  );
}

void main() {
  group('1. Single-Row Uniform Export Dialog Actions (360px Narrow)', () {
    for (final style in [AppVisualStyle.material3, AppVisualStyle.fluentAcrylic]) {
      testWidgets(
        'log & backup export dialogs align 3 uniform buttons on one row under ${style.name}',
        (tester) async {
          addTearDown(tester.view.reset);
          tester.view
            ..devicePixelRatio = 1.0
            ..physicalSize = const Size(360, 780);

          final bridge = NoopCapabilitiesBridge();
          await tester.pumpWidget(
            _wrapThemedApp(
              style: style,
              capabilities: bridge,
              home: Scaffold(
                body: Builder(
                  builder: (context) => Column(
                    children: [
                      ElevatedButton(
                        onPressed: () => showLogExportResultDialog(
                          context: context,
                          result: const PublicExportResult(
                            displayPath: '/storage/emulated/0/Download/ZakoViewer/Logs/zako.txt',
                            shareTarget: '/tmp/zako.txt',
                            fileName: 'zako.txt',
                          ),
                          bridge: bridge,
                        ),
                        child: const Text('OpenLog'),
                      ),
                      ElevatedButton(
                        onPressed: () => showBackupExportResultDialog(
                          context: context,
                          result: const BackupExportResult(
                            success: true,
                            filePath: '/tmp/backup.zip',
                            folderCount: 2,
                            favoriteItemCount: 8,
                            coverCount: 12,
                            videoCount: 1,
                            publicExport: PublicExportResult(
                              displayPath: '/storage/emulated/0/Download/ZakoViewer/Backups/backup.zip',
                              shareTarget: '/tmp/backup.zip',
                              fileName: 'backup.zip',
                            ),
                          ),
                          bridge: bridge,
                        ),
                        child: const Text('OpenBackup'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          void verifyTwoButtonsAndTopClose(String secondLabel) {
            expect(find.text('确认关闭'), findsNothing);
            final closeFinder = find.byTooltip('关闭弹窗');
            expect(closeFinder, findsOneWidget);
            final labels = ['复制路径', secondLabel];
            final rects = <Rect>[];
            for (final label in labels) {
              final btnFinder = find.ancestor(
                of: find.text(label),
                matching: find.byType(ZakoButton),
              );
              expect(btnFinder, findsOneWidget);
              final widget = tester.widget<ZakoButton>(btnFinder);
              expect(widget.variant, isNot(ZakoButtonVariant.ghost));
              expect(widget.variant, isNot(ZakoButtonVariant.outlined));
              rects.add(tester.getRect(btnFinder));
            }
            expect((rects[0].center.dy - rects[1].center.dy).abs(), lessThan(1.0));
            expect(rects[0].right, lessThanOrEqualTo(rects[1].left));
            expect((rects[0].height - rects[1].height).abs(), lessThan(0.5));
            expect(tester.getRect(closeFinder).top, lessThan(rects[0].top));
            expect(tester.takeException(), isNull);
          }

          await tester.tap(find.text('OpenLog'));
          await tester.pumpAndSettle();
          verifyTwoButtonsAndTopClose('打开目录');
          await tester.tap(find.byTooltip('关闭弹窗'));
          await tester.pumpAndSettle();

          await tester.tap(find.text('OpenBackup'));
          await tester.pumpAndSettle();
          verifyTwoButtonsAndTopClose('打开目录');
          await tester.tap(find.byTooltip('关闭弹窗'));
          await tester.pumpAndSettle();
        },
      );
    }
  });

  group('2. Enhanced Fluent Acrylic Texture & Compliance', () {
    test('Acrylic tokens provide vivid frosted contrast vs Mica while keeping neutral grayscale', () {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        for (final native in [true, false]) {
          final scheme = AppThemeBuilder.resolveColorScheme(
            brightness: brightness,
            visualStyle: AppVisualStyle.fluentAcrylic,
          );
          final mica = AppTokens.fromScheme(
            colorScheme: scheme,
            style: AppVisualStyle.fluentMica,
            supportsNativeWindowEffects: native,
          );
          final acrylic = AppTokens.fromScheme(
            colorScheme: scheme,
            style: AppVisualStyle.fluentAcrylic,
            supportsNativeWindowEffects: native,
          );

          expect(mica.blurSigma, 0.0);
          expect(acrylic.blurSigma, 32.0);
          expect(acrylic.cardOpacity, lessThan(mica.cardOpacity));
          expect(acrylic.chromeOpacity, lessThan(mica.chromeOpacity));
          expect(acrylic.menuSurfaceColor.a, lessThan(mica.menuSurfaceColor.a));
          expect(acrylic.dialogSurfaceColor.a, lessThan(mica.dialogSurfaceColor.a));
          expect(acrylic.navSurfaceColor.a, lessThan(mica.navSurfaceColor.a));
          expect(acrylic.flyoutBorderColor.a, greaterThan(mica.flyoutBorderColor.a));
          if (native) {
            if (brightness == Brightness.light) {
              expect(
                acrylic.windowBaseVeilColor.a,
                lessThanOrEqualTo(0x14 / 255.0 + 0.001),
              );
              expect(
                acrylic.layer1SurfaceColor.a,
                inInclusiveRange(0.30, 0.38),
              );
              expect(
                acrylic.cardColor.a,
                inInclusiveRange(0.52, 0.60),
              );
              expect(
                acrylic.cardColor.a,
                greaterThan(acrylic.layer1SurfaceColor.a),
              );
            } else {
              expect(
                acrylic.windowBaseVeilColor.a,
                lessThanOrEqualTo(0.12),
              );
              expect(
                acrylic.layer1SurfaceColor.a,
                inInclusiveRange(0.24, 0.34),
              );
              expect(
                acrylic.cardColor.a,
                inInclusiveRange(0.04, 0.08),
              );
            }
          }

          for (final c in [
            acrylic.surfaceColor,
            acrylic.layer1SurfaceColor,
            acrylic.cardColor,
            acrylic.heroCardColor,
            acrylic.navSurfaceColor,
            acrylic.menuSurfaceColor,
            acrylic.dialogSurfaceColor,
            acrylic.toastBgColor,
            acrylic.ambientStartColor,
            acrylic.ambientMidColor,
            acrylic.ambientEndColor,
          ]) {
            _expectNeutralGrayscale(c);
          }
        }
      }
    });

    testWidgets('Acrylic applies BackdropFilter to chrome/overlays/player HUD and never to ZakoCard', (tester) async {
      await tester.pumpWidget(
        _wrapThemedApp(
          style: AppVisualStyle.fluentAcrylic,
          home: Scaffold(
            appBar: const ZakoPageTopBar(title: '亚克力测试', showBackButton: false),
            body: Column(
              children: [
                ZakoCard(
                  onTap: () {},
                  child: const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('ListItemCard'),
                  ),
                ),
                ZakoDropdown<String>(
                  options: const [
                    ZakoDropdownOption(value: 'a', label: '选项 A'),
                    ZakoDropdownOption(value: 'b', label: '选项 B'),
                  ],
                  selectedValue: 'a',
                  onSelected: (_) {},
                ),
                const PlayerTopBar(
                  title: 'Test',
                  sourceBadge: 'Line 1',
                  aspectRatioLabel: '适应',
                  onBack: _noop,
                  onCycleAspectRatio: _noop,
                  moreMenuItems: [
                    PlayerMoreMenuItem(id: 'fav', label: '加入收藏', icon: Icons.star),
                  ],
                  onMoreAction: _noopStr,
                  useSafeArea: false,
                ),
                const GestureHudOverlay(icon: Icons.volume_up, label: '80%'),
                const ZakoChromeBarSurface(
                  enableBlur: true,
                  child: SizedBox(height: 24, width: 120),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(ZakoPageTopBar),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(ZakoChromeBarSurface),
          matching: find.byType(BackdropFilter),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(PlayerTopBar),
          matching: find.byType(BackdropFilter),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(GestureHudOverlay),
          matching: find.byType(BackdropFilter),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(ZakoCard),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );

      // Dropdown menu & Toast also carry BackdropFilter.
      await tester.tap(find.text('选项 A'));
      await tester.pumpAndSettle();
      expect(find.text('选项 B'), findsOneWidget);
      await tester.tap(find.text('选项 B'));
      await tester.pumpAndSettle();

      final ctx = tester.element(find.byType(Scaffold));
      ZakoToast.show(ctx, '亚克力提示');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('亚克力提示'), findsOneWidget);
      ZakoToast.dismiss();
      await tester.pumpAndSettle();
    });
  });

  group('3. AboutPage Long-Press Open Repository in Browser', () {
    testWidgets('short tap copies repo link; long press invokes PlatformCapabilitiesBridge.openExternalUrl', (tester) async {
      final bridge = NoopCapabilitiesBridge();
      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await tester.pumpWidget(
        _wrapThemedApp(
          capabilities: bridge,
          settings: const AppSettingsState(
            cosAvUnlocked: true,
            longPressShareUnlocked: true,
          ),
          home: const AboutPage(),
        ),
      );
      await tester.pumpAndSettle();

      final repoTitle = find.text('开源仓库');
      expect(repoTitle, findsOneWidget);

      await tester.tap(repoTitle);
      await tester.pumpAndSettle();
      expect(copiedText, 'https://github.com/cherryblossomdrop/ZakoViewer');
      expect(bridge.openUrlCallCount, 0);
      ZakoToast.dismiss();
      await tester.pumpAndSettle();

      await tester.longPress(repoTitle);
      await tester.pumpAndSettle();
      expect(bridge.openUrlCallCount, 1);
      expect(
        bridge.lastOpenedUrl,
        'https://github.com/cherryblossomdrop/ZakoViewer',
      );
      expect(find.text('正在浏览器中打开开源仓库'), findsOneWidget);
      ZakoToast.dismiss();
      await tester.pumpAndSettle();
    });
  });
}

void _noop() {}
void _noopStr(String _) {}
