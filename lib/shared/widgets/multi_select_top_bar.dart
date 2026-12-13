import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_icons.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_button.dart';
import 'zako_glass_surface.dart';

/// Unified multi-select top bar porting Compose `MultiSelectTopBar`.
class MultiSelectTopBar extends StatelessWidget implements PreferredSizeWidget {
  const MultiSelectTopBar({
    super.key,
    required this.selectedCount,
    required this.onExitSelection,
    required this.allSelected,
    required this.onToggleSelectAll,
    this.extraActions = const [],
    this.onOpenBatchMenu,
  });

  final int selectedCount;
  final VoidCallback onExitSelection;
  final bool allSelected;
  final VoidCallback onToggleSelectAll;
  final List<Widget> extraActions;
  final ValueChanged<Offset>? onOpenBatchMenu;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);

    final actionWidgets = <Widget>[
      ZakoButton(
        onPressed: onToggleSelectAll,
        icon: allSelected ? icons.deselectAll : icons.selectAll,
        label: allSelected ? '取消全选' : '全选',
        variant: ZakoButtonVariant.ghost,
        compact: true,
      ),
      ...extraActions,
      if (onOpenBatchMenu != null)
        Builder(
          builder: (buttonContext) => ZakoIconButton(
            tooltip: '更多操作',
            onPressed: selectedCount > 0
                ? () {
                    final box =
                        buttonContext.findRenderObject() as RenderBox?;
                    if (box == null || !box.hasSize) return;
                    final topRight = box.localToGlobal(
                      Offset(box.size.width, box.size.height),
                    );
                    onOpenBatchMenu!(topRight);
                  }
                : null,
            icon: icons.moreVert,
            iconSize: tokens.iconMd,
          ),
        ),
    ];

    final titleWidget = Text(
      '已选 $selectedCount 项',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleMedium?.copyWith(
        fontWeight: tokens.headingWeight,
      ),
    );

    if (!tokens.isFluent) {
      return AppBar(
        backgroundColor: tokens.navSurfaceColor,
        surfaceTintColor: tokens.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        leading: ZakoIconButton(
          tooltip: '退出多选',
          onPressed: onExitSelection,
          icon: icons.close,
          iconSize: tokens.iconMd,
        ),
        title: titleWidget,
        actions: actionWidgets,
      );
    }

    return ZakoChromeBarSurface(
      showBottomBorder: true,
      enableBlur: false,
      colorOverride: tokens.topBarScrolledColor,
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: kToolbarHeight,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.sm),
            child: Row(
              children: [
                ZakoIconButton(
                  tooltip: '退出多选',
                  onPressed: onExitSelection,
                  icon: icons.close,
                  iconSize: tokens.iconMd,
                ),
                SizedBox(width: tokens.xs),
                Expanded(child: titleWidget),
                ...actionWidgets,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Exits active multi-select mode when the user presses `Esc` or triggers system back.
class ZakoSelectionEscapeScope extends StatefulWidget {
  const ZakoSelectionEscapeScope({
    super.key,
    required this.selectionMode,
    required this.onExitSelection,
    required this.child,
  });

  final bool selectionMode;
  final VoidCallback onExitSelection;
  final Widget child;

  @override
  State<ZakoSelectionEscapeScope> createState() =>
      _ZakoSelectionEscapeScopeState();
}

class _ZakoSelectionEscapeScopeState extends State<ZakoSelectionEscapeScope> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    super.dispose();
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (!mounted || !widget.selectionMode) return false;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) {
        return false;
      }
      final localNav = Navigator.of(context);
      final rootNav = Navigator.of(context, rootNavigator: true);
      if (localNav != rootNav && rootNav.canPop()) {
        return false;
      }
      widget.onExitSelection();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !widget.selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && widget.selectionMode) {
          widget.onExitSelection();
        }
      },
      child: widget.child,
    );
  }
}
