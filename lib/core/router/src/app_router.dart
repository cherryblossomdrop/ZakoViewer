import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../features/detail/detail_api.dart';
import '../../../features/downloads/downloads_api.dart';
import '../../../features/favorites/favorites_api.dart';
import '../../../features/history/history_api.dart';
import '../../../features/home/home_api.dart';
import 'package:zako_viewer/features/news/news_api.dart';
import '../../../features/player/player_api.dart' show PlayerPage;
import '../../../features/settings/settings_api.dart';
import '../../../features/watchlater/watchlater_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';

final _rootNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'root');

final class _ZakoRouteLogObserver extends NavigatorObserver {
  _ZakoRouteLogObserver(this._log);

  final void Function(String message) _log;

  static String? _routeName(Route<dynamic>? route) {
    if (route is! PageRoute<dynamic>) return null;
    final name = route.settings.name?.trim() ?? '';
    if (name.isEmpty) return null;
    if (name == '/' ||
        name.startsWith('/video/') ||
        name.startsWith('/entity') ||
        name.startsWith('/player/') ||
        name == '/downloads' ||
        name == '/watch-history' ||
        name == '/favorites' ||
        name.startsWith('/settings') ||
        name == '/logs') {
      return name;
    }
    return null;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final name = _routeName(route);
    if (name != null) _log('push -> $name');
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final name = _routeName(route);
    if (name != null) _log('pop <- $name');
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final name = _routeName(newRoute);
    if (name != null) _log('replace -> $name');
  }
}

/// PageRoute-scoped observer so dialogs/sheets do not pause underlying players.
final appRouteObserverProvider = Provider<RouteObserver<PageRoute<dynamic>>>(
  (ref) => RouteObserver<PageRoute<dynamic>>(),
);

/// Creates the stateful 3-tab GoRouter and top-level pushed routes once per container.
final appRouterProvider = Provider<GoRouter>((ref) {
  final logs = ref.read(logsProvider.notifier);
  var routerDisposed = false;
  final router = GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: '/home',
    observers: [
      ref.read(appRouteObserverProvider),
      _ZakoRouteLogObserver(
        (msg) => Future.microtask(() {
          if (!routerDisposed) logs.info('Router', msg);
        }),
      ),
    ],
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) {
          return AdaptiveShell(navigationShell: navigationShell);
        },
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/home',
                builder: (context, state) {
                  final params = state.uri.queryParameters;
                  return HomePage(
                    initialQuery: params['q'] ?? '',
                    initialEntityKind: params['entityKind'] ?? '',
                    initialEntityValue: params['entityValue'] ?? '',
                    initialEntityLabel: params['entityLabel'] ?? '',
                    initialEntityTitle: params['entityTitle'] ?? '',
                    initialEntitySourceId: params['entitySourceId'] ?? '',
                  );
                },
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/favorites',
                builder: (context, state) => const FavoritesPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/profile',
                builder: (context, state) => const ProfilePage(),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/entity',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) {
          final params = state.uri.queryParameters;
          return HomePage(
            initialEntityKind: params['entityKind'] ?? '',
            initialEntityValue: params['entityValue'] ?? '',
            initialEntityLabel: params['entityLabel'] ?? '',
            initialEntityTitle: params['entityTitle'] ?? '',
            initialEntitySourceId: params['entitySourceId'] ?? '',
            isPushedEntityPage: true,
          );
        },
      ),
      GoRoute(
        path: '/news/:articleId',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => MsnNewsDetailPage(
          articleId: state.pathParameters['articleId'] ?? '',
        ),
      ),
      GoRoute(
        path: '/video/:videoId',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => VideoDetailPage(
          videoId: state.pathParameters['videoId'] ?? '',
          routeObserver: ref.read(appRouteObserverProvider),
        ),
      ),
      GoRoute(
        path: '/player/:videoId',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => PlayerPage(
          videoId: state.pathParameters['videoId'] ?? '',
          localPath: state.uri.queryParameters['localPath'] ?? '',
          forceOnline: state.uri.queryParameters['forceOnline'] == 'true',
          initialSeconds: double.tryParse(
            state.uri.queryParameters['startSec'] ?? '',
          ),
          initialCdnNode: state.uri.queryParameters['node'],
          initialSpeed: double.tryParse(
            state.uri.queryParameters['speed'] ?? '',
          ),
          initialAspectIndex: int.tryParse(
            state.uri.queryParameters['aspect'] ?? '',
          ),
          initialPlaying: switch (state.uri.queryParameters['playing']) {
            'true' => true,
            'false' => false,
            _ => null,
          },
        ),
      ),
      GoRoute(
        path: '/downloads',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const DownloadsPage(),
      ),
      GoRoute(
        path: '/watch-history',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const WatchHistoryPage(),
      ),
      GoRoute(
        path: '/watch-later',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const WatchLaterPage(),
      ),
      GoRoute(
        path: '/settings',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const SettingsHubPage(),
      ),
      GoRoute(
        path: '/settings/appearance',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const AppearanceSettingsPage(),
      ),
      GoRoute(
        path: '/settings/player',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const PlaybackSettingsPage(),
      ),
      GoRoute(
        path: '/settings/privacy',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const PrivacySettingsPage(),
      ),
      GoRoute(
        path: '/settings/share',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const ShareSettingsPage(),
      ),
      GoRoute(
        path: '/settings/download',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const DownloadSettingsPage(),
      ),
      GoRoute(
        path: '/settings/network',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const NetworkProxySettingsPage(),
      ),
      GoRoute(
        path: '/settings/datasource',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const DataSourceSettingsPage(),
      ),
      GoRoute(
        path: '/backup-restore',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const BackupRestorePage(),
      ),
      GoRoute(
        path: '/about',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const AboutPage(),
      ),
      GoRoute(
        path: '/logs',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (context, state) => const LogViewerPage(),
      ),
    ],
  );
  ref.onDispose(() {
    routerDisposed = true;
    router.dispose();
  });
  return router;
});
