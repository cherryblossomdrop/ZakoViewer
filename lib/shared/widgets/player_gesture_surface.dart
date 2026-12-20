import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';

const Set<PointerDeviceKind> _kTouchDragDevices = {
  PointerDeviceKind.touch,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
  PointerDeviceKind.trackpad,
  PointerDeviceKind.unknown,
};

/// Cross-platform adaptive gesture surface shared by inline & fullscreen players.
///
/// - Touch/stylus/trackpad: zoned double-tap (left -10s, center play/pause,
///   right +10s), long-press speed boost, horizontal seek, vertical bright/vol.
/// - Windows mouse: click toggles overlay, double-click toggles fullscreen,
///   hover wakes controls, wheel adjusts brightness (left) / volume (right).
/// - Physical keyboard: Space play/pause, Left -10s, Right short +10s / hold
///   speed boost, Up/Down volume only, Esc exit fullscreen.
class PlayerGestureSurface extends StatefulWidget {
  const PlayerGestureSurface({
    super.key,
    required this.videoChild,
    this.hudChild, this.overlayChild, this.isLocked = false,
    this.swipeBrightnessVolumeEnabled = true, this.autofocus = false,
    this.onTap, this.onDoubleTap, this.onDoubleTapLeft, this.onDoubleTapCenter,
    this.onDoubleTapRight, this.onMouseDoubleClick, this.onLongPressStart,
    this.onLongPressEnd, this.onVerticalDragStart, this.onVerticalDragUpdate,
    this.onHorizontalDragStart, this.onHorizontalDragUpdate, this.onHorizontalDragEnd,
    this.onBrightnessStep, this.onVolumeStep, this.onTogglePlayPause,
    this.onSeekStepSeconds, this.onPointerHover, this.onEscapePressed,
  });

  final Widget videoChild;
  final Widget? hudChild;
  final Widget? overlayChild;
  final bool isLocked;
  final bool swipeBrightnessVolumeEnabled;
  final bool autofocus;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final VoidCallback? onDoubleTapLeft;
  final VoidCallback? onDoubleTapCenter;
  final VoidCallback? onDoubleTapRight;
  final VoidCallback? onMouseDoubleClick;
  final VoidCallback? onLongPressStart;
  final VoidCallback? onLongPressEnd;
  final ValueChanged<bool>? onVerticalDragStart;
  final void Function(double deltaPx, double viewportHeight)? onVerticalDragUpdate;
  final VoidCallback? onHorizontalDragStart;
  final void Function(double deltaPx, double viewportWidth)? onHorizontalDragUpdate;
  final VoidCallback? onHorizontalDragEnd;
  final ValueChanged<double>? onBrightnessStep;
  final ValueChanged<double>? onVolumeStep;
  final VoidCallback? onTogglePlayPause;
  final ValueChanged<double>? onSeekStepSeconds;
  final VoidCallback? onPointerHover;
  final VoidCallback? onEscapePressed;

  @override
  State<PlayerGestureSurface> createState() => _PlayerGestureSurfaceState();
}

class _PlayerGestureSurfaceState extends State<PlayerGestureSurface> {
  late final FocusNode _focusNode = FocusNode(debugLabel: 'player_gesture_surface');
  PointerDeviceKind _lastPointerKind = PointerDeviceKind.touch;
  Offset? _lastDownLocalPosition;
  Offset? _lastDoubleTapPosition;
  double? _verticalDragOriginDx;
  bool _touchLongPressActive = false;
  bool _rightArrowDown = false;
  bool _rightArrowBoostActive = false;
  Timer? _rightArrowHoldTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _requestSafeFocus());
  }

  @override
  void dispose() {
    _cancelRightArrowHold();
    _focusNode.dispose();
    super.dispose();
  }

  void _requestSafeFocus() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (FocusManager.instance.primaryFocus?.context?.widget is EditableText) return;
    if (!_focusNode.hasFocus) _focusNode.requestFocus();
  }

  void _endTouchLongPress() {
    if (!_touchLongPressActive) return;
    _touchLongPressActive = false;
    widget.onLongPressEnd?.call();
  }

  void _cancelRightArrowHold() {
    _rightArrowHoldTimer?.cancel();
    _rightArrowHoldTimer = null;
    _rightArrowDown = false;
    if (_rightArrowBoostActive) {
      _rightArrowBoostActive = false;
      widget.onLongPressEnd?.call();
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return KeyEventResult.ignored;
    if (FocusManager.instance.primaryFocus?.context?.widget is EditableText) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent && !widget.isLocked) widget.onTogglePlayPause?.call();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if ((event is KeyDownEvent || event is KeyRepeatEvent) && !widget.isLocked) {
        widget.onSeekStepSeconds?.call(-10.0);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (event is KeyDownEvent) {
        if (widget.isLocked) return KeyEventResult.handled;
        _rightArrowHoldTimer?.cancel();
        _rightArrowDown = true;
        _rightArrowBoostActive = false;
        _rightArrowHoldTimer = Timer(const Duration(milliseconds: 220), () {
          if (!mounted || !_rightArrowDown || widget.isLocked) return;
          _rightArrowBoostActive = true;
          widget.onLongPressStart?.call();
        });
      } else if (event is KeyRepeatEvent) {
        if (!widget.isLocked && _rightArrowDown && !_rightArrowBoostActive) {
          _rightArrowHoldTimer?.cancel();
          _rightArrowHoldTimer = null;
          _rightArrowBoostActive = true;
          widget.onLongPressStart?.call();
        }
      } else if (event is KeyUpEvent) {
        _rightArrowHoldTimer?.cancel();
        _rightArrowHoldTimer = null;
        final wasDown = _rightArrowDown;
        final wasBoost = _rightArrowBoostActive;
        _rightArrowDown = false;
        _rightArrowBoostActive = false;
        if (!widget.isLocked && wasDown) {
          wasBoost ? widget.onLongPressEnd?.call() : widget.onSeekStepSeconds?.call(10.0);
        }
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
      if ((event is KeyDownEvent || event is KeyRepeatEvent) && !widget.isLocked) {
        widget.onVolumeStep?.call(key == LogicalKeyboardKey.arrowUp ? 0.05 : -0.05);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && widget.onEscapePressed != null) {
      if (event is KeyDownEvent) widget.onEscapePressed!.call();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _handleWheel(PointerScrollEvent event, double width) {
    _requestSafeFocus();
    widget.onPointerHover?.call();
    if (widget.isLocked || !widget.swipeBrightnessVolumeEnabled || event.scrollDelta.dy == 0) {
      return;
    }
    final rawSteps = (-event.scrollDelta.dy / 100.0).clamp(-3.0, 3.0);
    final delta = rawSteps.abs() < 0.2
        ? (event.scrollDelta.dy < 0 ? 0.02 : -0.02)
        : rawSteps * 0.05;
    if (event.localPosition.dx < width / 2) {
      widget.onBrightnessStep?.call(delta);
    } else {
      widget.onVolumeStep?.call(delta);
    }
  }

  void _handleDoubleTap(double width) {
    if (widget.isLocked) return;
    if (_lastPointerKind == PointerDeviceKind.mouse) {
      widget.onMouseDoubleClick?.call();
      return;
    }
    final dx = (_lastDoubleTapPosition ?? _lastDownLocalPosition)?.dx ?? (width / 2);
    if (dx < width / 3.0) {
      widget.onDoubleTapLeft?.call();
    } else if (dx <= width * 2.0 / 3.0) {
      (widget.onDoubleTapCenter ?? widget.onDoubleTap)?.call();
    } else {
      widget.onDoubleTapRight?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focusNode,
      autofocus: widget.autofocus,
      onFocusChange: (hasFocus) { if (!hasFocus) _cancelRightArrowHold(); },
      onKeyEvent: _handleKeyEvent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth > 0 ? constraints.maxWidth : 1.0;
          final height = constraints.maxHeight > 0 ? constraints.maxHeight : 1.0;
          final gestureSettings = MediaQuery.maybeGestureSettingsOf(context);

          return MouseRegion(
            onHover: (_) {
              _requestSafeFocus();
              widget.onPointerHover?.call();
            },
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) {
                _lastPointerKind = event.kind;
                _lastDownLocalPosition = event.localPosition;
                _requestSafeFocus();
              },
              onPointerSignal: (signal) {
                if (signal is PointerScrollEvent &&
                    !widget.isLocked &&
                    widget.swipeBrightnessVolumeEnabled) {
                  GestureBinding.instance.pointerSignalResolver.register(
                    signal,
                    (resolved) {
                      if (resolved is PointerScrollEvent) _handleWheel(resolved, width);
                    },
                  );
                }
              },
              child: RawGestureDetector(
                behavior: HitTestBehavior.opaque,
                gestures: <Type, GestureRecognizerFactory>{
                  if (!widget.isLocked && widget.swipeBrightnessVolumeEnabled)
                    VerticalDragGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<VerticalDragGestureRecognizer>(
                      () => VerticalDragGestureRecognizer(supportedDevices: _kTouchDragDevices)
                        ..gestureSettings = gestureSettings,
                      (inst) => inst
                        ..gestureSettings = gestureSettings
                        ..onDown = ((d) {
                          _verticalDragOriginDx = d.localPosition.dx;
                        })
                        ..onStart = ((d) {
                          if (!widget.isLocked) {
                            final originDx = _verticalDragOriginDx ?? d.localPosition.dx;
                            widget.onVerticalDragStart?.call(originDx < width / 2);
                          }
                        })
                        ..onUpdate = ((d) {
                          if (!widget.isLocked) {
                            widget.onVerticalDragUpdate?.call(d.delta.dy, height);
                          }
                        })
                        ..onEnd = ((_) {
                          _verticalDragOriginDx = null;
                        })
                        ..onCancel = (() {
                          _verticalDragOriginDx = null;
                        }),
                    ),
                  if (!widget.isLocked)
                    HorizontalDragGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<HorizontalDragGestureRecognizer>(
                      () => HorizontalDragGestureRecognizer(supportedDevices: _kTouchDragDevices)
                        ..gestureSettings = gestureSettings,
                      (inst) => inst
                        ..gestureSettings = gestureSettings
                        ..onStart = ((_) { if (!widget.isLocked) widget.onHorizontalDragStart?.call(); })
                        ..onUpdate = ((d) {
                          if (!widget.isLocked) widget.onHorizontalDragUpdate?.call(d.delta.dx, width);
                        })
                        ..onEnd = ((_) { if (!widget.isLocked) widget.onHorizontalDragEnd?.call(); })
                        ..onCancel = (() { if (!widget.isLocked) widget.onHorizontalDragEnd?.call(); }),
                    ),
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        _requestSafeFocus();
                        widget.onTap?.call();
                      },
                      onDoubleTapDown: (d) {
                        _lastDoubleTapPosition = d.localPosition;
                        if (d.kind != null) _lastPointerKind = d.kind!;
                      },
                      onDoubleTap: widget.isLocked ? null : () => _handleDoubleTap(width),
                      onLongPressStart: widget.isLocked ? null : (_) {
                        if (_lastPointerKind == PointerDeviceKind.mouse) return;
                        _touchLongPressActive = true;
                        widget.onLongPressStart?.call();
                      },
                      onLongPressEnd: widget.isLocked ? null : (_) => _endTouchLongPress(),
                      onLongPressCancel: widget.isLocked ? null : _endTouchLongPress,
                      child: widget.videoChild,
                    ),
                    IgnorePointer(
                      child: AnimatedSwitcher(
                        duration: AppMotion.fast,
                        switchInCurve: AppMotion.emphasized,
                        transitionBuilder: (child, anim) => FadeTransition(
                          opacity: anim,
                          child: ScaleTransition(
                            scale: Tween<double>(begin: 0.82, end: 1.0).animate(anim),
                            child: child,
                          ),
                        ),
                        child: widget.hudChild ?? const SizedBox.shrink(),
                      ),
                    ),
                    if (widget.overlayChild != null) widget.overlayChild!,
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
