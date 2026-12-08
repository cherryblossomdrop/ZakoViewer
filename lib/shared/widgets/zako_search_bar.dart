import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_icons.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_button.dart';

/// Unfocuses any active search field when the user starts scrolling.
class ZakoScrollUnfocusScope extends StatelessWidget {
  const ZakoScrollUnfocusScope({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return NotificationListener<UserScrollNotification>(
      onNotification: (notification) {
        if (notification.direction != ScrollDirection.idle &&
            notification.context?.findAncestorWidgetOfExactType<EditableText>() ==
                null) {
          FocusManager.instance.primaryFocus?.unfocus();
        }
        return false;
      },
      child: child,
    );
  }
}

/// Style-lookup search bar with a single persistent `TextField` Element across
/// MD3, Fluent Mica, and Fluent Acrylic hot-switches.
class ZakoSearchBar extends StatefulWidget {
  const ZakoSearchBar({
    super.key,
    required this.value,
    required this.onChanged,
    this.onSubmitted,
    this.placeholder = '',
  });

  final String value;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;
  final String placeholder;

  @override
  State<ZakoSearchBar> createState() => _ZakoSearchBarState();
}

class _ZakoSearchBarState extends State<ZakoSearchBar> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
    _focusNode = FocusNode()..addListener(_handleFocusChange);
  }

  @override
  void didUpdateWidget(covariant ZakoSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) {
      _controller.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  void _handleFocusChange() {
    if (mounted && _focused != _focusNode.hasFocus) {
      setState(() => _focused = _focusNode.hasFocus);
    }
  }

  void _unfocus() {
    if (_focusNode.hasFocus) {
      _focusNode.unfocus();
    }
  }

  void _clear() {
    _controller.clear();
    widget.onChanged('');
  }

  @override
  void dispose() {
    _focusNode
      ..removeListener(_handleFocusChange)
      ..dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasText = widget.value.isNotEmpty;

    final clearButton = AnimatedSwitcher(
      duration: AppMotion.fast,
      transitionBuilder: (child, animation) => ScaleTransition(
        scale: animation,
        child: RotationTransition(
          turns: Tween<double>(begin: 0.85, end: 1.0).animate(animation),
          child: child,
        ),
      ),
      child: hasText
          ? ZakoIconButton(
              key: const ValueKey<String>('clear_btn'),
              icon: icons.close,
              tooltip: '清空搜索',
              iconSize: tokens.iconIntermediate,
              iconColor: colorScheme.onSurfaceVariant,
              buttonSize: tokens.filterButtonSize,
              onPressed: _clear,
            )
          : const SizedBox.shrink(key: ValueKey<String>('empty_btn')),
    );

    final searchIcon = Icon(
      icons.search,
      size: tokens.iconMd,
      color: _focused ? colorScheme.primary : colorScheme.onSurfaceVariant,
    );

    final radius = BorderRadius.circular(tokens.searchRadius);
    final field = ClipRRect(
      borderRadius: radius,
      child: CustomPaint(
        foregroundPainter: tokens.isFluent
            ? _FluentSearchBottomLinePainter(
                color: _focused
                    ? colorScheme.primary
                    : tokens.controlStrongBorderColor,
                thickness: _focused
                    ? tokens.focusUnderlineWidth
                    : tokens.borderWidth,
              )
            : null,
        child: AnimatedContainer(
          duration: AppMotion.themeSwitch,
          curve: AppMotion.emphasized,
          decoration: BoxDecoration(
            color: tokens.searchFillColor,
            borderRadius: radius,
            border: Border.all(
              color: tokens.isFluent
                  ? tokens.borderColor
                  : (_focused ? colorScheme.primary : tokens.searchBorderColor),
              width: tokens.isFluent
                  ? tokens.borderWidth
                  : (_focused ? tokens.focusUnderlineWidth : tokens.borderWidth),
            ),
          ),
          child: TextField(
            controller: _controller,
            focusNode: _focusNode,
            onChanged: widget.onChanged,
            onTapOutside: (_) {},
            textInputAction: TextInputAction.search,
            onSubmitted: (value) {
              _unfocus();
              widget.onSubmitted?.call(value);
            },
            style: theme.textTheme.bodyMedium,
            decoration: InputDecoration(
              hintText: widget.placeholder.isEmpty ? null : widget.placeholder,
              hintStyle: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
              border: InputBorder.none,
              isDense: true,
              contentPadding: EdgeInsets.symmetric(
                horizontal: tokens.lg,
                vertical: tokens.md,
              ),
              prefixIcon: Padding(
                padding: EdgeInsets.only(
                  left: tokens.md,
                  right: tokens.xs,
                ),
                child: searchIcon,
              ),
              prefixIconConstraints: BoxConstraints(
                minWidth: tokens.filterButtonSize,
                minHeight: tokens.filterButtonSize,
              ),
              suffixIcon: clearButton,
            ),
          ),
        ),
      ),
    );

    return TextFieldTapRegion(
      onTapUpOutside: (_) => _unfocus(),
      child: field,
    );
  }
}

class _FluentSearchBottomLinePainter extends CustomPainter {
  const _FluentSearchBottomLinePainter({
    required this.color,
    required this.thickness,
  });

  final Color color;
  final double thickness;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    canvas.drawRect(
      Rect.fromLTWH(0, size.height - thickness, size.width, thickness),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _FluentSearchBottomLinePainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.thickness != thickness;
  }
}
