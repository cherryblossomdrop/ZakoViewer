import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';

/// Style-aware text input: MD3 Outlined TextField vs WinUI 3 TextBox.
class ZakoTextField extends StatefulWidget {
  const ZakoTextField({
    super.key,
    this.controller,
    this.focusNode,
    this.autofocus = false,
    this.obscureText = false,
    this.keyboardType,
    this.textInputAction,
    this.labelText,
    this.hintText,
    this.helperText,
    this.errorText,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool obscureText;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final String? labelText;
  final String? hintText;
  final String? helperText;
  final String? errorText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<ZakoTextField> createState() => _ZakoTextFieldState();
}

class _ZakoTextFieldState extends State<ZakoTextField> {
  final GlobalKey _fieldKey = GlobalKey();
  FocusNode? _ownedFocusNode;
  bool _focused = false;

  FocusNode get _effectiveFocusNode => widget.focusNode ?? _ownedFocusNode!;

  @override
  void initState() {
    super.initState();
    _ownedFocusNode = widget.focusNode == null ? FocusNode() : null;
    _effectiveFocusNode.addListener(_handleFocusChange);
    _focused = _effectiveFocusNode.hasFocus;
  }

  @override
  void didUpdateWidget(covariant ZakoTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownedFocusNode)?.removeListener(_handleFocusChange);
      if (widget.focusNode == null && _ownedFocusNode == null) {
        _ownedFocusNode = FocusNode();
      }
      _effectiveFocusNode.addListener(_handleFocusChange);
      _focused = _effectiveFocusNode.hasFocus;
    }
  }

  void _handleFocusChange() {
    final hasFocus = _effectiveFocusNode.hasFocus;
    if (mounted && _focused != hasFocus) setState(() => _focused = hasFocus);
  }

  @override
  void dispose() {
    _effectiveFocusNode.removeListener(_handleFocusChange);
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasError = widget.errorText != null && widget.errorText!.isNotEmpty;

    if (!tokens.isFluent) {
      final radius = BorderRadius.circular(tokens.inputRadius);
      OutlineInputBorder side(Color c, double w) => OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: c, width: w),
      );
      return TextField(
        key: _fieldKey,
        controller: widget.controller,
        focusNode: _effectiveFocusNode,
        autofocus: widget.autofocus,
        obscureText: widget.obscureText,
        keyboardType: widget.keyboardType,
        textInputAction: widget.textInputAction,
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
        onTapOutside: (_) {},
        onTapUpOutside: (_) {
          if (_effectiveFocusNode.hasFocus) {
            _effectiveFocusNode.unfocus();
          }
        },
        style: theme.textTheme.bodyMedium,
        decoration: InputDecoration(
          labelText: widget.labelText,
          hintText: widget.hintText,
          helperText: widget.helperText,
          errorText: widget.errorText,
          border: OutlineInputBorder(borderRadius: radius),
          enabledBorder: side(tokens.searchBorderColor, tokens.borderWidth),
          focusedBorder: side(colorScheme.primary, tokens.focusUnderlineWidth),
          errorBorder: side(tokens.dangerColor, tokens.borderWidth),
          focusedErrorBorder: side(tokens.dangerColor, tokens.focusUnderlineWidth),
        ),
      );
    }

    final indicatorColor = hasError
        ? tokens.dangerColor
        : (_focused ? colorScheme.primary : tokens.controlStrongBorderColor);
    final captionText = hasError ? widget.errorText : widget.helperText;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.labelText != null && widget.labelText!.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(bottom: tokens.xs),
            child: Text(
              widget.labelText!,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: tokens.emphasisWeight,
                color: colorScheme.onSurface,
              ),
            ),
          ),
        ClipRRect(
          borderRadius: BorderRadius.circular(tokens.inputRadius),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: _focused ? tokens.cardColor : tokens.controlFillColor,
              borderRadius: BorderRadius.circular(tokens.inputRadius),
              border: Border.all(
                color: tokens.borderColor,
                width: tokens.borderWidth,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: _fieldKey,
                  controller: widget.controller,
                  focusNode: _effectiveFocusNode,
                  autofocus: widget.autofocus,
                  obscureText: widget.obscureText,
                  keyboardType: widget.keyboardType,
                  textInputAction: widget.textInputAction,
                  onChanged: widget.onChanged,
                  onSubmitted: widget.onSubmitted,
                  onTapOutside: (_) {},
                  onTapUpOutside: (_) {
                    if (_effectiveFocusNode.hasFocus) {
                      _effectiveFocusNode.unfocus();
                    }
                  },
                  style: theme.textTheme.bodyMedium,
                  decoration: InputDecoration(
                    hintText: widget.hintText,
                    hintStyle: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: tokens.md,
                      vertical: tokens.sm,
                    ),
                  ),
                ),
                AnimatedContainer(
                  duration: AppMotion.fast,
                  curve: AppMotion.standard,
                  height: _focused || hasError
                      ? tokens.focusUnderlineWidth
                      : tokens.borderWidth,
                  color: indicatorColor,
                ),
              ],
            ),
          ),
        ),
        if (captionText != null && captionText.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: tokens.xs),
            child: Text(
              captionText,
              style: theme.textTheme.bodySmall?.copyWith(
                color: hasError
                    ? tokens.dangerColor
                    : colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}
