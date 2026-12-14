import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';
import 'zako_card.dart';
import 'zako_text_field.dart';

/// Shared paginated feed bottom bar with previous/next controls and page jump pill.
class ZakoPaginationBar extends StatelessWidget {
  const ZakoPaginationBar({
    super.key,
    required this.currentPage,
    required this.totalPages,
    required this.onPreviousPage,
    required this.onNextPage,
    required this.onOpenJumpDialog,
  });

  final int currentPage;
  final int totalPages;
  final VoidCallback onPreviousPage;
  final VoidCallback onNextPage;
  final VoidCallback onOpenJumpDialog;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.lg),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: tokens.sm,
        runSpacing: tokens.xs,
        children: [
          ZakoButton(
            label: '上一页',
            icon: icons.arrowBack,
            variant: ZakoButtonVariant.outlined,
            onPressed: currentPage > 1 ? onPreviousPage : null,
          ),
          ZakoCard(
            onTap: onOpenJumpDialog,
            backgroundColor: tokens.isFluent
                ? tokens.selectorSelectedFillColor
                : colorScheme.primaryContainer,
            borderColor: tokens.isFluent
                ? tokens.selectorSelectedBorderColor
                : tokens.borderColor,
            borderWidth: tokens.isFluent ? tokens.borderWidth : 0.0,
            borderRadius: BorderRadius.circular(tokens.controlRadius),
            padding: tokens.isFluent
                ? EdgeInsets.zero
                : EdgeInsets.symmetric(
                    horizontal: tokens.md,
                    vertical: tokens.sm,
                  ),
            child: tokens.isFluent
                ? Stack(
                    alignment: Alignment.center,
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          tokens.md,
                          tokens.sm,
                          tokens.md,
                          tokens.intermediate,
                        ),
                        child: Text(
                          '第 $currentPage / $totalPages 页',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: tokens.selectorSelectedFgColor,
                            fontWeight: tokens.headingWeight,
                          ),
                        ),
                      ),
                      Positioned(
                        bottom: 2.0,
                        child: Container(
                          width: tokens.pillIndicatorLength,
                          height: tokens.pillIndicatorThickness,
                          decoration: BoxDecoration(
                            color: colorScheme.primary,
                            borderRadius:
                                BorderRadius.circular(tokens.pillRadius),
                          ),
                        ),
                      ),
                    ],
                  )
                : Text(
                    '第 $currentPage / $totalPages 页',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
          ),
          ZakoButton(
            label: '下一页',
            icon: icons.arrowForward,
            trailingIcon: true,
            variant: ZakoButtonVariant.filled,
            onPressed: currentPage < totalPages ? onNextPage : null,
          ),
        ],
      ),
    );
  }
}

/// Prompts for a 1-based target page number in paginated feed mode.
Future<int?> showZakoJumpPageDialog({
  required BuildContext context,
  required int currentPage,
  required int totalPages,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<int>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => _ZakoJumpPageDialog(
      currentPage: currentPage,
      totalPages: totalPages,
    ),
  );
}

class _ZakoJumpPageDialog extends StatefulWidget {
  const _ZakoJumpPageDialog({
    required this.currentPage,
    required this.totalPages,
  });

  final int currentPage;
  final int totalPages;

  @override
  State<_ZakoJumpPageDialog> createState() => _ZakoJumpPageDialogState();
}

class _ZakoJumpPageDialogState extends State<_ZakoJumpPageDialog> {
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
