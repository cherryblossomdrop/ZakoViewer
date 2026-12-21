import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_controls.dart';

export 'package:zako_viewer/data/models/models_api.dart'
    show HomeTimeRange, HomeSortDimension, HomeSortDirection;
export 'home_filter_sheet.dart' show HomeFilterResult, showHomeFilterDialog;

/// Sort options returned by [showHomeSortDialog].
@immutable
class HomeSortResult {
  const HomeSortResult({
    required this.dimension,
    required this.direction,
    this.remoteOrder,
    this.isRemoteDynamic = false,
  });

  const HomeSortResult.remote(this.remoteOrder)
    : dimension = HomeSortDimension.views,
      direction = HomeSortDirection.desc,
      isRemoteDynamic = true;

  final HomeSortDimension dimension;
  final HomeSortDirection direction;
  final String? remoteOrder;
  final bool isRemoteDynamic;
}

/// Opens the Home sort selector dialog (dynamic plugin options or local dimension/direction).
Future<HomeSortResult?> showHomeSortDialog({
  required BuildContext context,
  required HomeSortDimension initialDimension,
  required HomeSortDirection initialDirection,
  List<SourceSortOption> dynamicSortOptions = const [],
  String? initialRemoteOrder,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<HomeSortResult>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => _HomeSortDialog(
      initialDimension: initialDimension,
      initialDirection: initialDirection,
      dynamicSortOptions: dynamicSortOptions,
      initialRemoteOrder: initialRemoteOrder,
    ),
  );
}

class _HomeSortDialog extends StatefulWidget {
  const _HomeSortDialog({
    required this.initialDimension,
    required this.initialDirection,
    required this.dynamicSortOptions,
    this.initialRemoteOrder,
  });

  final HomeSortDimension initialDimension;
  final HomeSortDirection initialDirection;
  final List<SourceSortOption> dynamicSortOptions;
  final String? initialRemoteOrder;

  @override
  State<_HomeSortDialog> createState() => _HomeSortDialogState();
}

class _HomeSortDialogState extends State<_HomeSortDialog> {
  late HomeSortDimension _dimension = widget.initialDimension;
  late HomeSortDirection _direction = widget.initialDirection;
  late String _selectedRemoteOrder = _resolveInitialRemoteOrder();

  String _resolveInitialRemoteOrder() {
    final options = widget.dynamicSortOptions;
    if (options.isEmpty) return '';
    final initial = widget.initialRemoteOrder?.trim() ?? '';
    if (initial.isNotEmpty &&
        options.any((opt) => opt.orderValue.trim() == initial)) {
      return initial;
    }
    return options.first.orderValue.trim();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final isDynamic = widget.dynamicSortOptions.isNotEmpty;

    return ZakoDialogShell(
      title: '排序方式',
      content: SingleChildScrollView(
        child: isDynamic
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '排序选项',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: tokens.headingWeight,
                    ),
                  ),
                  SizedBox(height: tokens.sm),
                  Wrap(
                    spacing: tokens.sm,
                    runSpacing: tokens.xs,
                    children: [
                      for (final option in widget.dynamicSortOptions)
                        ZakoChip(
                          label: option.label,
                          selected:
                              _selectedRemoteOrder == option.orderValue.trim(),
                          onTap: () => setState(
                            () => _selectedRemoteOrder =
                                option.orderValue.trim(),
                          ),
                        ),
                    ],
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '排序维度',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: tokens.headingWeight,
                    ),
                  ),
                  SizedBox(height: tokens.sm),
                  Wrap(
                    spacing: tokens.sm,
                    runSpacing: tokens.xs,
                    children: [
                      for (final dim in HomeSortDimension.values)
                        ZakoChip(
                          label: dim.label,
                          selected: _dimension == dim,
                          onTap: () => setState(() => _dimension = dim),
                        ),
                    ],
                  ),
                  SizedBox(height: tokens.md),
                  Text(
                    '排序方向',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: tokens.headingWeight,
                    ),
                  ),
                  SizedBox(height: tokens.sm),
                  Wrap(
                    spacing: tokens.sm,
                    runSpacing: tokens.xs,
                    children: [
                      for (final dir in HomeSortDirection.values)
                        ZakoChip(
                          label: dir.label,
                          selected: _direction == dir,
                          onTap: () => setState(() => _direction = dir),
                        ),
                    ],
                  ),
                ],
              ),
      ),
      actions: [
        ZakoButton(
          label: '取消操作',
          variant: ZakoButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        ZakoButton(
          label: '应用排序',
          variant: ZakoButtonVariant.filled,
          onPressed: () => Navigator.of(context).pop(
            isDynamic
                ? HomeSortResult.remote(_selectedRemoteOrder)
                : HomeSortResult(dimension: _dimension, direction: _direction),
          ),
        ),
      ],
    );
  }
}
