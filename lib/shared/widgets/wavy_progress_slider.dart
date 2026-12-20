import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';

/// Dual-style video scrubber: animated MD3E wavy track vs crisp WinUI 3 slider.
class WavyProgressSlider extends StatefulWidget {
  const WavyProgressSlider({
    super.key,
    required this.progress,
    this.bufferedProgress = 0.0,
    this.isPlaying = true,
    this.onChanged,
    this.onChangeEnd,
    this.height = 36.0,
    this.activeColor,
    this.bufferedColor,
    this.inactiveColor,
  });

  final double progress;
  final double bufferedProgress;
  final bool isPlaying;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final double height;
  final Color? activeColor;
  final Color? bufferedColor;
  final Color? inactiveColor;

  @override
  State<WavyProgressSlider> createState() => _WavyProgressSliderState();
}

class _WavyProgressSliderState extends State<WavyProgressSlider>
    with TickerProviderStateMixin {
  late final AnimationController _phaseController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  late final AnimationController _ampController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  );

  bool _isDragging = false;
  double _dragProgress = 0.0;

  @override
  void initState() {
    super.initState();
    _syncWaveAnimations();
  }

  @override
  void didUpdateWidget(covariant WavyProgressSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying) {
      _syncWaveAnimations();
    }
  }

  void _syncWaveAnimations() {
    final shouldWave = widget.isPlaying && !_isDragging;
    if (shouldWave) {
      if (!_phaseController.isAnimating) {
        _phaseController.repeat();
      }
      _ampController.forward();
    } else {
      _ampController.reverse();
      if (!widget.isPlaying) {
        _phaseController.stop();
      }
    }
  }

  @override
  void dispose() {
    _phaseController.dispose();
    _ampController.dispose();
    super.dispose();
  }

  double _fractionFromLocalDx(double dx, double width) {
    if (width <= 0) return 0.0;
    return (dx / width).clamp(0.0, 1.0);
  }

  void _beginDrag(double localDx, double width) {
    final next = _fractionFromLocalDx(localDx, width);
    setState(() {
      _isDragging = true;
      _dragProgress = next;
    });
    _syncWaveAnimations();
    widget.onChanged?.call(next);
  }

  void _updateDrag(double localDx, double width) {
    final next = _fractionFromLocalDx(localDx, width);
    setState(() => _dragProgress = next);
    widget.onChanged?.call(next);
  }

  void _endDrag() {
    if (!_isDragging) return;
    final committed = _dragProgress;
    setState(() => _isDragging = false);
    _syncWaveAnimations();
    widget.onChangeEnd?.call(committed);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final active = widget.activeColor ?? colorScheme.primary;
    final buffered =
        widget.bufferedColor ?? active.withValues(alpha: 0.42);
    final inactive =
        widget.inactiveColor ?? tokens.badgeFgColor.withValues(alpha: 0.25);

    final displayProgress =
        (_isDragging ? _dragProgress : widget.progress).clamp(0.0, 1.0);
    final displayBuffered = math.max(
      widget.bufferedProgress.clamp(0.0, 1.0),
      displayProgress,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (details) => _beginDrag(details.localPosition.dx, width),
            onTapUp: (_) => _endDrag(),
            onHorizontalDragStart: (details) =>
                _beginDrag(details.localPosition.dx, width),
            onHorizontalDragUpdate: (details) =>
                _updateDrag(details.localPosition.dx, width),
            onHorizontalDragEnd: (_) => _endDrag(),
            onHorizontalDragCancel: _endDrag,
            child: SizedBox(
              height: widget.height,
              width: double.infinity,
              child: AnimatedBuilder(
                animation: Listenable.merge([_phaseController, _ampController]),
                builder: (context, _) {
                  return CustomPaint(
                    painter: _WavyTrackPainter(
                      progress: displayProgress,
                      bufferedProgress: displayBuffered,
                      wavePhase: _phaseController.value * 2 * math.pi,
                      waveAmplitude:
                          tokens.isFluent ? 0.0 : (_ampController.value * 3.5),
                      isDragging: _isDragging,
                      isFluent: tokens.isFluent,
                      activeColor: active,
                      bufferedColor: buffered,
                      inactiveColor: inactive,
                      thumbInnerColor: colorScheme.onPrimary,
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

class _WavyTrackPainter extends CustomPainter {
  const _WavyTrackPainter({
    required this.progress,
    required this.bufferedProgress,
    required this.wavePhase,
    required this.waveAmplitude,
    required this.isDragging,
    required this.isFluent,
    required this.activeColor,
    required this.bufferedColor,
    required this.inactiveColor,
    required this.thumbInnerColor,
  });

  final double progress;
  final double bufferedProgress;
  final double wavePhase;
  final double waveAmplitude;
  final bool isDragging;
  final bool isFluent;
  final Color activeColor;
  final Color bufferedColor;
  final Color inactiveColor;
  final Color thumbInnerColor;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width;
    final centerY = size.height / 2;
    if (width <= 0) return;

    const double trackThickness = 4.0;
    const double waveLength = 30.0;
    final double thumbRadius = isDragging ? 8.0 : 6.0;

    final progressX = (progress * width).clamp(0.0, width);
    final bufferX = (bufferedProgress * width).clamp(0.0, width);

    final trackPaint = Paint()
      ..strokeWidth = trackThickness
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    // 1. Inactive tail
    final inactiveStart = math.max(progressX, bufferX);
    if (inactiveStart < width) {
      canvas.drawLine(
        Offset(inactiveStart, centerY),
        Offset(width, centerY),
        trackPaint..color = inactiveColor,
      );
    }

    // 2. Buffered segment
    if (bufferX > progressX) {
      canvas.drawLine(
        Offset(progressX, centerY),
        Offset(bufferX, centerY),
        trackPaint..color = bufferedColor,
      );
    }

    // 3. Active segment (MD3E sine wave or WinUI straight accent track)
    if (progressX > 0) {
      if (!isFluent && waveAmplitude > 0.35) {
        final path = Path()..moveTo(0, centerY);
        const step = 3.0;
        for (double x = 0; x <= progressX; x += step) {
          final startTaper = (x / 20.0).clamp(0.0, 1.0);
          final endTaper = ((progressX - x) / 20.0).clamp(0.0, 1.0);
          final amp = waveAmplitude * startTaper * endTaper;
          final y = centerY +
              amp * math.sin((x / waveLength) * 2 * math.pi - wavePhase);
          path.lineTo(x, y);
        }
        path.lineTo(progressX, centerY);
        canvas.drawPath(
          path,
          trackPaint
            ..color = activeColor
            ..strokeJoin = StrokeJoin.round,
        );
      } else {
        canvas.drawLine(
          Offset(0, centerY),
          Offset(progressX, centerY),
          trackPaint..color = activeColor,
        );
      }
    }

    // 4. Thumb
    final thumbCenter = Offset(progressX, centerY);
    if (isDragging) {
      canvas.drawCircle(
        thumbCenter,
        thumbRadius + 4.0,
        Paint()..color = activeColor.withValues(alpha: 0.28),
      );
    }

    if (isFluent) {
      canvas.drawCircle(
        thumbCenter,
        thumbRadius + 1.0,
        Paint()..color = thumbInnerColor,
      );
      canvas.drawCircle(
        thumbCenter,
        isDragging ? 5.0 : 4.0,
        Paint()..color = activeColor,
      );
    } else {
      canvas.drawCircle(
        thumbCenter,
        thumbRadius,
        Paint()..color = activeColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WavyTrackPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.bufferedProgress != bufferedProgress ||
        oldDelegate.wavePhase != wavePhase ||
        oldDelegate.waveAmplitude != waveAmplitude ||
        oldDelegate.isDragging != isDragging ||
        oldDelegate.isFluent != isFluent ||
        oldDelegate.activeColor != activeColor;
  }
}
