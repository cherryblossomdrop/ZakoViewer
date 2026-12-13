import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/player/player_api.dart'
    show PlayerHudKind, PlayerHudState, formatPlaybackTimestamp;
import 'package:zako_viewer/core/theme/theme_api.dart';

/// Shared timer coordinator for playback ticker, overlay auto-hide, and HUD.
class PlayerSessionTimers {
  Timer? playback;
  Timer? overlayHide;
  Timer? hud;

  void cancelPlayback() {
    playback?.cancel();
    playback = null;
  }

  void cancelOverlayHide() {
    overlayHide?.cancel();
    overlayHide = null;
  }

  void cancelHud() {
    hud?.cancel();
    hud = null;
  }

  void armOverlayAutoHide(void Function() onHide) {
    overlayHide?.cancel();
    overlayHide = Timer(const Duration(seconds: 4), onHide);
  }

  void armHud(void Function() onClear) {
    hud?.cancel();
    hud = Timer(const Duration(milliseconds: 900), onClear);
  }

  void startPlaybackTicker(void Function() onTick) {
    playback?.cancel();
    playback = Timer.periodic(const Duration(seconds: 1), (_) => onTick());
  }

  void cancelAll() {
    cancelPlayback();
    cancelOverlayHide();
    cancelHud();
  }
}

/// Guards against stale pre-seek position ticks bouncing back within 800ms.
class SeekBounceGuard {
  double? _targetSeconds;
  DateTime? _until;

  void arm(double targetSeconds) {
    _targetSeconds = targetSeconds;
    _until = DateTime.now().add(const Duration(milliseconds: 800));
  }

  bool shouldIgnore(double positionSeconds) {
    final until = _until;
    final target = _targetSeconds;
    if (until == null || target == null) return false;
    if (DateTime.now().isAfter(until)) {
      _until = null;
      _targetSeconds = null;
      return false;
    }
    if ((positionSeconds - target).abs() <= 1.5) {
      _until = null;
      _targetSeconds = null;
      return false;
    }
    return true;
  }
}

/// Shared gesture tracking & HUD formatting helper for inline & fullscreen players.
class PlayerGestureMath {
  double dragStartSeconds = 0.0;
  double horizontalDragAccum = 0.0;
  bool isLeftVerticalDrag = true;
  double preLongPressSpeed = 1.0;
  double? _seekStepAnchorSeconds;
  DateTime? _lastSeekStepAt;

  void beginHorizontal(double currentSeconds) {
    dragStartSeconds = currentSeconds;
    horizontalDragAccum = 0.0;
  }

  ({double target, PlayerHudState hud}) updateHorizontal(
    double deltaPx,
    double viewportWidth,
    double totalSeconds,
  ) {
    final effectiveWidth = viewportWidth > 0 ? viewportWidth : 1.0;
    horizontalDragAccum += deltaPx;
    final deltaSec = (horizontalDragAccum / (effectiveWidth * 0.85)) * 120.0;
    final target = (dragStartSeconds + deltaSec).clamp(0.0, totalSeconds);
    return (target: target, hud: seekHud(target, dragStartSeconds, totalSeconds));
  }

  double verticalDelta(double deltaPx, double viewportHeight) {
    final effectiveHeight = viewportHeight > 0 ? viewportHeight : 1.0;
    return -deltaPx / (effectiveHeight * 0.65);
  }

  PlayerHudState cumulativeSeekHud(
    double currentSeconds,
    double nextSeconds,
    double totalSeconds, {
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    final withinWindow = _lastSeekStepAt != null &&
        ts.difference(_lastSeekStepAt!) < const Duration(milliseconds: 900);
    if (!withinWindow || _seekStepAnchorSeconds == null) {
      _seekStepAnchorSeconds = currentSeconds;
    }
    _lastSeekStepAt = ts;
    return seekHud(nextSeconds, _seekStepAnchorSeconds!, totalSeconds);
  }

  PlayerHudState seekHud(double target, double anchor, double totalSeconds) {
    final diff = (target - anchor).round();
    final sign = diff >= 0 ? '+' : '';
    final progress = totalSeconds > 0 ? target / totalSeconds : 0.0;
    return PlayerHudState(
      kind: PlayerHudKind.seek,
      label:
          '$sign${diff}s · ${formatPlaybackTimestamp(target)} / ${formatPlaybackTimestamp(totalSeconds)}',
      progress: progress,
    );
  }

  PlayerHudState brightnessHud(double value) => PlayerHudState(
    kind: PlayerHudKind.brightness,
    label: '亮度 ${(value * 100).round()}%',
    progress: value,
  );

  PlayerHudState volumeHud(double value) => PlayerHudState(
    kind: PlayerHudKind.volume,
    label: '音量 ${(value * 100).round()}%',
    progress: value,
  );

  PlayerHudState playPauseHud(bool playing) => PlayerHudState(
    kind: playing ? PlayerHudKind.play : PlayerHudKind.pause,
    label: playing ? '继续播放' : '已暂停',
  );

  PlayerHudState lockHud(bool locked) => PlayerHudState(
    kind: locked ? PlayerHudKind.lock : PlayerHudKind.unlock,
    label: locked ? '屏幕已锁定' : '屏幕已解锁',
  );

  PlayerHudState speedBoostHud(double speed) => PlayerHudState(
    kind: PlayerHudKind.speedBoost,
    label: '${speed}x 倍速播放中',
  );
}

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
