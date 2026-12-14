import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'multi_select_top_bar.dart';
import 'zako_page_topbar.dart';
import 'zako_search_bar.dart';

/// Immutable selection transition result returned by [SingleIdSelectionHelper].
typedef SingleIdSelectionResult = ({
  bool isSelectionMode,
  Set<String> selectedIds,
});

/// Pure selection state helper for single-ID multi-select library pages.
abstract final class SingleIdSelectionHelper {
  static SingleIdSelectionResult enter(Set<String> current, String id) {
    return (
      isSelectionMode: true,
      selectedIds: Set<String>.unmodifiable({...current, id}),
    );
  }

  static SingleIdSelectionResult exit() {
    return const (isSelectionMode: false, selectedIds: <String>{});
  }

  static SingleIdSelectionResult toggle(Set<String> current, String id) {
    final next = Set<String>.of(current);
    if (!next.remove(id)) {
      next.add(id);
    }
    return (
      isSelectionMode: next.isNotEmpty,
      selectedIds: Set<String>.unmodifiable(next),
    );
  }

  static Set<String> toggleAll(
    Set<String> current,
    Iterable<String> visibleIds,
  ) {
    final ids = visibleIds.toSet();
    final allSelected = ids.isNotEmpty && ids.every(current.contains);
    final next = Set<String>.of(current);
    if (allSelected) {
      next.removeAll(ids);
    } else {
      next.addAll(ids);
    }
    return Set<String>.unmodifiable(next);
  }

  static bool isAllSelected(
    Set<String> current,
    Iterable<String> visibleIds,
  ) {
    final ids = visibleIds.toSet();
    return ids.isNotEmpty && ids.every(current.contains);
  }

  static SingleIdSelectionResult removeId({
    required bool isSelectionMode,
    required Set<String> current,
    required String id,
  }) {
    if (!current.contains(id)) {
      return (isSelectionMode: isSelectionMode, selectedIds: current);
    }
    final next = Set<String>.of(current)..remove(id);
    return (
      isSelectionMode: next.isNotEmpty && isSelectionMode,
      selectedIds: Set<String>.unmodifiable(next),
    );
  }

  static SingleIdSelectionResult prune(
    Set<String> current,
    Iterable<String> validIds, {
    required bool isSelectionMode,
  }) {
    final validSet = validIds.toSet();
    final next = current.where(validSet.contains).toSet();
    return (
      isSelectionMode: next.isNotEmpty && isSelectionMode,
      selectedIds: Set<String>.unmodifiable(next),
    );
  }
}

/// Shared scaffold shell for single-ID multi-selectable library pages.
class ZakoSelectablePageScaffold extends StatelessWidget {
  const ZakoSelectablePageScaffold({
    super.key,
    required this.title,
    this.topBarActions = const [],
    required this.isSelectionMode,
    required this.selectedCount,
    required this.allSelected,
    required this.onExitSelection,
    required this.onToggleSelectAll,
    required this.onOpenBatchMenu,
    this.multiSelectExtraActions = const [],
    this.header,
    this.isEmpty = false,
    this.emptyState,
    required this.body,
    this.unfocusOnScroll = false,
  });

  final String title;
  final List<Widget> topBarActions;
  final bool isSelectionMode;
  final int selectedCount;
  final bool allSelected;
  final VoidCallback onExitSelection;
  final VoidCallback onToggleSelectAll;
  final ValueChanged<Offset> onOpenBatchMenu;
  final List<Widget> multiSelectExtraActions;
  final Widget? header;
  final bool isEmpty;
  final Widget? emptyState;
  final Widget body;
  final bool unfocusOnScroll;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final content = isEmpty && emptyState != null ? emptyState! : body;

    final scaffold = Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: isSelectionMode
          ? MultiSelectTopBar(
              selectedCount: selectedCount,
              onExitSelection: onExitSelection,
              allSelected: allSelected,
              onToggleSelectAll: onToggleSelectAll,
              extraActions: multiSelectExtraActions,
              onOpenBatchMenu: onOpenBatchMenu,
            )
          : ZakoPageTopBar(
              title: title,
              actions: topBarActions,
            ),
      body: header == null
          ? content
          : Column(
              children: [
                header!,
                Expanded(child: content),
              ],
            ),
    );

    return ZakoSelectionEscapeScope(
      selectionMode: isSelectionMode,
      onExitSelection: onExitSelection,
      child: unfocusOnScroll
          ? ZakoScrollUnfocusScope(child: scaffold)
          : scaffold,
    );
  }
}
