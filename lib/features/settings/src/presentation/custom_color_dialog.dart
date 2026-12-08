import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_controls.dart';

/// Shows an HSV custom seed color picker dialog and returns the chosen ARGB int.
Future<int?> showCustomColorDialog(
  BuildContext context, {
  int? initialColorArgb,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<int>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (_) => _CustomColorDialog(initialColorArgb: initialColorArgb),
  );
}

class _CustomColorDialog extends StatefulWidget {
  const _CustomColorDialog({this.initialColorArgb});

  final int? initialColorArgb;

  @override
  State<_CustomColorDialog> createState() => _CustomColorDialogState();
}

class _CustomColorDialogState extends State<_CustomColorDialog> {
  double _hue = 210.0;
  double _saturation = 0.72;
  double _value = 0.85;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final initial = widget.initialColorArgb != null
        ? Color.from(
            alpha: 1.0,
            red: ((widget.initialColorArgb! >> 16) & 0xFF) / 255.0,
            green: ((widget.initialColorArgb! >> 8) & 0xFF) / 255.0,
            blue: (widget.initialColorArgb! & 0xFF) / 255.0,
          )
        : Theme.of(context).colorScheme.primary;
    final hsv = HSVColor.fromColor(initial);
    _hue = hsv.hue;
    _saturation = hsv.saturation;
    _value = hsv.value;
  }

  String _formatHex(Color color) {
    final argb = color.toARGB32() & 0x00FFFFFF;
    return '#${argb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final previewColor =
        HSVColor.fromAHSV(1.0, _hue, _saturation, _value).toColor();
    final hexLabel = _formatHex(previewColor);

    return ZakoDialogShell(
      icon: icons.palette,
      title: '自定义调色',
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: EdgeInsets.all(tokens.md),
              decoration: BoxDecoration(
                color: tokens.controlFillColor,
                borderRadius: BorderRadius.circular(tokens.cardRadius),
                border: Border.all(
                  color: tokens.borderColor,
                  width: tokens.borderWidth,
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: tokens.filterButtonSize * 1.25,
                    height: tokens.filterButtonSize * 1.25,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: previewColor,
                      border: Border.all(
                        color: tokens.specularHighlightColor,
                        width: tokens.focusUnderlineWidth,
                      ),
                    ),
                  ),
                  SizedBox(width: tokens.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '实时配色预览',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: tokens.emphasisWeight,
                          ),
                        ),
                        SizedBox(height: tokens.xxs),
                        Text(
                          hexLabel,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: tokens.md),
            _HsvSliderRow(
              label: '色相 (H)',
              valueText: '${_hue.round()}°',
              value: _hue,
              max: 360.0,
              activeColor:
                  HSVColor.fromAHSV(1.0, _hue, 0.85, 0.90).toColor(),
              onChanged: (v) => setState(() => _hue = v),
            ),
            _HsvSliderRow(
              label: '饱和度 (S)',
              valueText: '${(_saturation * 100).round()}%',
              value: _saturation,
              max: 1.0,
              activeColor: previewColor,
              onChanged: (v) => setState(() => _saturation = v),
            ),
            _HsvSliderRow(
              label: '明度 (V)',
              valueText: '${(_value * 100).round()}%',
              value: _value,
              max: 1.0,
              activeColor: previewColor,
              onChanged: (v) => setState(() => _value = v),
            ),
          ],
        ),
      ),
      actions: [
        ZakoButton(
          label: '取消操作',
          variant: ZakoButtonVariant.outlined,
          onPressed: () => Navigator.of(context).pop(),
        ),
        ZakoButton(
          label: '确认应用',
          variant: ZakoButtonVariant.filled,
          backgroundColor: previewColor,
          onPressed: () =>
              Navigator.of(context).pop(previewColor.toARGB32()),
        ),
      ],
    );
  }
}

class _HsvSliderRow extends StatelessWidget {
  const _HsvSliderRow({
    required this.label,
    required this.valueText,
    required this.value,
    required this.max,
    required this.activeColor,
    required this.onChanged,
  });

  final String label;
  final String valueText;
  final double value;
  final double max;
  final Color activeColor;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.xs),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              Text(
                valueText,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: tokens.emphasisWeight,
                ),
              ),
            ],
          ),
        ),
        ZakoSlider(
          value: value.clamp(0.0, max),
          min: 0.0,
          max: max,
          activeColor: activeColor,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
