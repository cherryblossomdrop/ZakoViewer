import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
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
  });

  final HomeSortDimension dimension;
  final HomeSortDirection direction;
}

/// Opens the Home sort dimension and direction selector dialog.
Future<HomeSortResult?> showHomeSortDialog({
  required BuildContext context,
  required HomeSortDimension initialDimension,
  required HomeSortDirection initialDirection,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<HomeSortResult>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => _HomeSortDialog(
      initialDimension: initialDimension,
      initialDirection: initialDirection,
    ),
  );
}

class _HomeSortDialog extends StatefulWidget {
  const _HomeSortDialog({
    required this.initialDimension,
    required this.initialDirection,
  });

  final HomeSortDimension initialDimension;
  final HomeSortDirection initialDirection;

  @override
  State<_HomeSortDialog> createState() => _HomeSortDialogState();
}

class _HomeSortDialogState extends State<_HomeSortDialog> {
  late HomeSortDimension _dimension = widget.initialDimension;
  late HomeSortDirection _direction = widget.initialDirection;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);

    return ZakoDialogShell(
      title: '排序方式',
      content: Column(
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
            HomeSortResult(dimension: _dimension, direction: _direction),
          ),
        ),
      ],
    );
  }
}
