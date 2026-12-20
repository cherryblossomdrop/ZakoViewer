import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';

/// Thin feature wrapper delegating responsive chrome to [ZakoShellScaffold].
class AdaptiveShell extends StatelessWidget {
  const AdaptiveShell({
    super.key,
    required this.navigationShell,
  });

  final StatefulNavigationShell navigationShell;

  void _onSelectBranch(int index) {
    navigationShell.goBranch(
      index,
      initialLocation: index == navigationShell.currentIndex,
    );
  }

  @override
  Widget build(BuildContext context) {
    final icons = AppIcons.of(context);
    final destinations = [
      ZakoShellDestination(
        label: '推荐',
        icon: icons.home,
        selectedIcon: icons.homeSelected,
      ),
      ZakoShellDestination(
        label: '收藏夹',
        icon: icons.favorites,
        selectedIcon: icons.favoritesSelected,
      ),
      ZakoShellDestination(
        label: '我的',
        icon: icons.profile,
        selectedIcon: icons.profileSelected,
      ),
    ];

    return ZakoShellScaffold(
      destinations: destinations,
      currentIndex: navigationShell.currentIndex,
      onSelectIndex: _onSelectBranch,
      body: navigationShell,
    );
  }
}
