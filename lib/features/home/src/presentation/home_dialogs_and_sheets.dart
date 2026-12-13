import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_text_field.dart';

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

/// Prompts for a 1-based target page number in paginated Home mode.
Future<int?> showHomeJumpPageDialog({
  required BuildContext context,
  required int currentPage,
  required int totalPages,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<int>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => _HomeJumpPageDialog(
      currentPage: currentPage,
      totalPages: totalPages,
    ),
  );
}

class _HomeJumpPageDialog extends StatefulWidget {
  const _HomeJumpPageDialog({
    required this.currentPage,
    required this.totalPages,
  });

  final int currentPage;
  final int totalPages;

  @override
  State<_HomeJumpPageDialog> createState() => _HomeJumpPageDialogState();
}

class _HomeJumpPageDialogState extends State<_HomeJumpPageDialog> {
  late final TextEditingController _controller = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final raw = _controller.text.trim();
    if (raw.isEmpty) {
      setState(() => _errorText = '请输入目标页码');
      return;
    }
    final parsed = int.tryParse(raw);
    if (parsed == null || parsed < 1) {
      setState(() => _errorText = '页码必须为正整数 (>= 1)');
      return;
    }
    if (parsed > widget.totalPages) {
      setState(() => _errorText = '页码超出上限，请输入 1 ~ ${widget.totalPages}');
      return;
    }
    Navigator.of(context).pop(parsed);
  }

  @override
  Widget build(BuildContext context) {
    return ZakoDialogShell(
      title: '跳转到指定页',
      content: ZakoTextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.go,
        onChanged: (_) {
          if (_errorText != null) {
            setState(() => _errorText = null);
          }
        },
        onSubmitted: (_) => _submit(),
        labelText: '目标页码',
        hintText: '${widget.currentPage} (1 ~ ${widget.totalPages})',
        helperText: '有效页码范围: 1 ~ ${widget.totalPages}',
        errorText: _errorText,
      ),
      actions: [
        ZakoButton(
          label: '取消操作',
          variant: ZakoButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        ZakoButton(
          label: '确认跳转',
          variant: ZakoButtonVariant.filled,
          onPressed: _submit,
        ),
      ],
    );
  }
}
