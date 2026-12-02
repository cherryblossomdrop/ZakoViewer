import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/detail/presentation/video_detail_page.dart';
import '../../features/downloads/presentation/downloads_page.dart';
import '../../features/favorites/presentation/favorites_page.dart';
import '../../features/history/presentation/watch_history_page.dart';
import '../../features/home/presentation/adaptive_shell.dart';
import '../../features/home/presentation/home_page.dart';
import '../../features/news/presentation/msn_news_detail_page.dart';
import '../../features/player/presentation/player_page.dart';
import '../../features/settings/presentation/about_page.dart';
import '../../features/settings/presentation/appearance_settings_page.dart';
import '../../features/settings/presentation/backup_restore_page.dart';
import '../../features/settings/presentation/datasource_settings_page.dart';
import '../../features/settings/presentation/download_settings_page.dart';
import '../../features/settings/presentation/log_viewer_page.dart';
import '../../features/settings/presentation/playback_settings_page.dart';
import '../../features/settings/presentation/privacy_settings_page.dart';
import '../../features/settings/presentation/profile_page.dart';
import '../../features/settings/presentation/settings_hub_page.dart';
import '../../features/settings/presentation/share_settings_page.dart';
import '../../features/watchlater/presentation/watch_later_page.dart';
import '../config/app_settings_state.dart';

final _rootNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'root');

const Set<String> _kLockedExactRoutes = {
  '/downloads',
  '/watch-later',
  '/backup-restore',
  '/settings/player',
  '/settings/download',
  '/settings/datasource',
  '/settings/share',
};

bool _isBlockedWhileLocked(String location) {
  if (_kLockedExactRoutes.contains(location)) return true;
  return location.startsWith('/video/') || location.startsWith('/player/');
}

/// Creates the stateful 3-tab GoRouter and top-level pushed routes once per container.
final appRouterProvider = Provider<GoRouter>((ref) {
  final unlockNotifier = ValueNotifier<bool>(ref.read(isAppUnlockedProvider));
  ref.listen<bool>(isAppUnlockedProvider, (_, next) {
    if (unlockNotifier.value != next) {
      unlockNotifier.value = next;
    }
  });

  final router = GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: '/home',
    refreshListenable: unlockNotifier,
    redirect: (context, state) {
      if (!ref.read(isAppUnlockedProvider) &&
          _isBlockedWhileLocked(state.matchedLocation)) {
        return '/home';
      }
      return null;
    },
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
                builder: (context, state) => HomePage(
                  initialQuery: state.uri.queryParameters['q'] ?? '',
                ),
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
    router.dispose();
    unlockNotifier.dispose();
  });
  return router;
});
