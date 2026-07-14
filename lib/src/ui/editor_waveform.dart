import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// Interactive, canvas-rendered waveform used by the audio editor.
///
/// The widget only consumes an amplitude envelope. Decoded PCM remains on the
/// platform side and never crosses into Flutter.
class EditorWaveform extends StatefulWidget {
  const EditorWaveform({
    super.key,
    required this.envelope,
    required this.durationMs,
    required this.viewportStartMs,
    required this.viewportEndMs,
    required this.selectionStartMs,
    required this.selectionEndMs,
    required this.playheadMs,
    required this.onSeek,
    this.markersMs = const [],
    this.onSelectionChanged,
    this.onViewportChanged,
    this.overview = false,
    this.loadingProgress,
  });

  /// The detailed playhead is white with a dark outline so it cannot be
  /// confused with the accent-colored selection handles.
  static const Color detailedPlayheadColor = Colors.white;

  /// Maps analyzed amplitude to a restrained display height. Platform
  /// envelopes are dBFS; converting to linear amplitude and applying a visual
  /// gamma keeps the waveform body slim while preserving real peaks.
  static double displayAmplitude(double value, {bool normalized = false}) {
    const displayGamma = 2.2;
    if (!value.isFinite) return 0;
    if (normalized) {
      return math.pow(value.clamp(0.0, 1.0), displayGamma).toDouble();
    }
    if (value <= -60) return 0;
    final linear = math.pow(10, value.clamp(-60.0, 0.0) / 20).toDouble();
    return math.pow(linear, displayGamma).toDouble();
  }

  final List<double> envelope;
  final int durationMs;
  final double viewportStartMs;
  final double viewportEndMs;
  final double selectionStartMs;
  final double selectionEndMs;
  final int playheadMs;
  final List<int> markersMs;
  final ValueChanged<int> onSeek;
  final void Function(double startMs, double endMs)? onSelectionChanged;
  final void Function(double startMs, double endMs)? onViewportChanged;
  final bool overview;
  final double? loadingProgress;

  @override
  State<EditorWaveform> createState() => _EditorWaveformState();
}

enum _DragTarget { none, playhead, startHandle, endHandle, viewport }

class _EditorWaveformState extends State<EditorWaveform> {
  _DragTarget _dragTarget = _DragTarget.none;
  double _gestureWidth = 1;
  double _gestureViewportStart = 0;
  double _gestureViewportEnd = 1;
  double _gestureSelectionStart = 0;
  double _gestureSelectionEnd = 1;
  double _gestureFocalX = 0;
  bool _moved = false;
  int? _primaryPointer;
  Offset? _primaryPointerDown;
  final Map<int, Offset> _pointerLocations = <int, Offset>{};
  bool _pinching = false;
  bool _suppressDragUntilPointersUp = false;
  double _pinchInitialDistance = 1;
  double _pinchInitialFocalX = 0;
  double _pinchViewportStart = 0;
  double _pinchViewportEnd = 1;

  double get _visibleStart => widget.overview ? 0 : widget.viewportStartMs;
  double get _visibleEnd =>
      widget.overview ? widget.durationMs.toDouble() : widget.viewportEndMs;

  double _timeAt(double x, {double? start, double? end}) {
    final visibleStart = start ?? _visibleStart;
    final visibleEnd = end ?? _visibleEnd;
    final fraction = (x / _gestureWidth).clamp(0.0, 1.0);
    return visibleStart + ((visibleEnd - visibleStart) * fraction);
  }

  double _xAt(double timeMs) {
    final span = math.max(1.0, _visibleEnd - _visibleStart);
    return ((timeMs - _visibleStart) / span) * _gestureWidth;
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointerLocations[event.pointer] = event.localPosition;
    if (_primaryPointer == null) {
      _primaryPointer = event.pointer;
      _primaryPointerDown = event.localPosition;
      _moved = false;
    }
    if (!widget.overview && _pointerLocations.length == 2) {
      final points = _pointerLocations.values.take(2).toList(growable: false);
      _pinching = true;
      _suppressDragUntilPointersUp = true;
      _moved = true;
      _gestureWidth = math.max(1, context.size?.width ?? 1);
      _pinchInitialDistance = math.max(1, (points[1] - points[0]).distance);
      _pinchInitialFocalX = (points[0].dx + points[1].dx) / 2;
      _pinchViewportStart = widget.viewportStartMs;
      _pinchViewportEnd = widget.viewportEndMs;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_pointerLocations.containsKey(event.pointer)) return;
    _pointerLocations[event.pointer] = event.localPosition;
    if (!_pinching || _pointerLocations.length < 2) return;

    final points = _pointerLocations.values.take(2).toList(growable: false);
    final distance = math.max(1, (points[1] - points[0]).distance);
    final scale = distance / _pinchInitialDistance;
    final duration = widget.durationMs.toDouble();
    final initialSpan = _pinchViewportEnd - _pinchViewportStart;
    final minimumSpan = math.min(1500.0, duration);
    final span = (initialSpan / scale).clamp(minimumSpan, duration);
    final initialFraction = (_pinchInitialFocalX / _gestureWidth).clamp(
      0.0,
      1.0,
    );
    final anchorTime = _pinchViewportStart + initialSpan * initialFraction;
    final currentFocalX = (points[0].dx + points[1].dx) / 2;
    final currentFraction = (currentFocalX / _gestureWidth).clamp(0.0, 1.0);
    var start = anchorTime - span * currentFraction;
    start = start.clamp(0.0, math.max(0.0, duration - span));
    widget.onViewportChanged?.call(start, start + span);
  }

  void _onPointerEnd(PointerEvent event) {
    _pointerLocations.remove(event.pointer);
    if (_pointerLocations.length < 2) _pinching = false;
    if (_pointerLocations.isEmpty) _suppressDragUntilPointersUp = false;
    if (event.pointer != _primaryPointer) return;
    _primaryPointer = null;
    _primaryPointerDown = null;
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    if (_suppressDragUntilPointersUp) return;
    final initialPoint = _primaryPointerDown ?? details.localPosition;
    _gestureWidth = math.max(1, context.size?.width ?? 1);
    _gestureViewportStart = widget.viewportStartMs;
    _gestureViewportEnd = widget.viewportEndMs;
    _gestureSelectionStart = widget.selectionStartMs;
    _gestureSelectionEnd = widget.selectionEndMs;
    _gestureFocalX = initialPoint.dx;
    _moved = false;

    if (widget.overview) {
      _dragTarget = _DragTarget.viewport;
      return;
    }
    const handleHitWidth = 30.0;
    const handleHitHeight = 64.0;
    final waveformHeight = context.size?.height ?? 1;
    final withinHandleHeight =
        (initialPoint.dy - waveformHeight / 2).abs() <= handleHitHeight / 2;
    final startX = _xAt(widget.selectionStartMs);
    final endX = _xAt(widget.selectionEndMs);
    final startDistance = (initialPoint.dx - startX).abs();
    final endDistance = (initialPoint.dx - endX).abs();
    final startVisible = startX >= 0 && startX <= _gestureWidth;
    final endVisible = endX >= 0 && endX <= _gestureWidth;
    if (withinHandleHeight &&
        startVisible &&
        startDistance <= handleHitWidth &&
        (!endVisible || startDistance <= endDistance)) {
      _dragTarget = _DragTarget.startHandle;
    } else if (withinHandleHeight &&
        endVisible &&
        endDistance <= handleHitWidth) {
      _dragTarget = _DragTarget.endHandle;
    } else {
      const playheadHitWidth = 24.0;
      final playheadDistance =
          (initialPoint.dx - _xAt(widget.playheadMs.toDouble())).abs();
      _dragTarget = playheadDistance <= playheadHitWidth
          ? _DragTarget.playhead
          : _DragTarget.viewport;
    }
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (_suppressDragUntilPointersUp || _pinching) return;
    final duration = widget.durationMs.toDouble();
    if (duration <= 0) return;
    final deltaX = details.localPosition.dx - _gestureFocalX;
    _moved = true;

    if (_dragTarget == _DragTarget.playhead) {
      final next = _timeAt(
        details.localPosition.dx,
        start: _gestureViewportStart,
        end: _gestureViewportEnd,
      ).round().clamp(0, widget.durationMs);
      widget.onSeek(next);
      return;
    }

    if (_dragTarget == _DragTarget.startHandle &&
        widget.onSelectionChanged != null) {
      final next = _timeAt(
        details.localPosition.dx,
        start: _gestureViewportStart,
        end: _gestureViewportEnd,
      ).clamp(0.0, math.max(0.0, _gestureSelectionEnd - 10)).toDouble();
      widget.onSelectionChanged!(next, _gestureSelectionEnd);
      return;
    }
    if (_dragTarget == _DragTarget.endHandle &&
        widget.onSelectionChanged != null) {
      final next =
          _timeAt(
                details.localPosition.dx,
                start: _gestureViewportStart,
                end: _gestureViewportEnd,
              )
              .clamp(math.min(duration, _gestureSelectionStart + 10), duration)
              .toDouble();
      widget.onSelectionChanged!(_gestureSelectionStart, next);
      return;
    }

    final initialSpan = _gestureViewportEnd - _gestureViewportStart;
    if (widget.overview) {
      if (widget.onViewportChanged == null || initialSpan >= duration) return;
      final start = (_gestureViewportStart + deltaX / _gestureWidth * duration)
          .clamp(0.0, math.max(0.0, duration - initialSpan))
          .toDouble();
      widget.onViewportChanged!(start, start + initialSpan);
    } else if (widget.onViewportChanged != null) {
      var start = _gestureViewportStart - deltaX / _gestureWidth * initialSpan;
      start = start.clamp(0.0, math.max(0.0, duration - initialSpan));
      widget.onViewportChanged!(start, start + initialSpan);
    }
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    _dragTarget = _DragTarget.none;
  }

  void _onTapUp(TapUpDetails details) {
    if (_moved || widget.durationMs <= 0) return;
    _gestureWidth = math.max(1, context.size?.width ?? 1);
    final time = _timeAt(
      details.localPosition.dx,
    ).round().clamp(0, widget.durationMs);
    widget.onSeek(time);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = widget.overview
        ? 'Whole track overview. Drag to move the visible region.'
        : 'Detailed waveform. Tap to seek, drag the white playhead marker, drag orange selection handles, slide to pan, or pinch to zoom.';
    final value =
        'Playhead ${_spokenTime(widget.playheadMs)}. '
        'Selection ${_spokenTime(widget.selectionStartMs.round())} to '
        '${_spokenTime(widget.selectionEndMs.round())}';

    return Semantics(
      label: label,
      value: value,
      image: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.overview ? 10 : 14),
        child: Listener(
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerEnd,
          onPointerCancel: _onPointerEnd,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: _onTapUp,
            onHorizontalDragStart: _onHorizontalDragStart,
            onHorizontalDragUpdate: _onHorizontalDragUpdate,
            onHorizontalDragEnd: _onHorizontalDragEnd,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: theme.paper),
                CustomPaint(
                  painter: _WaveformPainter(
                    envelope: widget.envelope,
                    durationMs: widget.durationMs,
                    visibleStartMs: _visibleStart,
                    visibleEndMs: _visibleEnd,
                    viewportStartMs: widget.viewportStartMs,
                    viewportEndMs: widget.viewportEndMs,
                    selectionStartMs: widget.selectionStartMs,
                    selectionEndMs: widget.selectionEndMs,
                    playheadMs: widget.playheadMs,
                    markersMs: widget.markersMs,
                    overview: widget.overview,
                    accent: theme.accent,
                    ink: theme.ink,
                    muted: theme.inkMuted,
                    hairline: theme.hairline,
                    surface: theme.surface2,
                  ),
                ),
                if (widget.loadingProgress case final progress?)
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: LinearProgressIndicator(
                      value: progress > 0 ? progress.clamp(0.02, 0.98) : null,
                      minHeight: 3,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  const _WaveformPainter({
    required this.envelope,
    required this.durationMs,
    required this.visibleStartMs,
    required this.visibleEndMs,
    required this.viewportStartMs,
    required this.viewportEndMs,
    required this.selectionStartMs,
    required this.selectionEndMs,
    required this.playheadMs,
    required this.markersMs,
    required this.overview,
    required this.accent,
    required this.ink,
    required this.muted,
    required this.hairline,
    required this.surface,
  });

  final List<double> envelope;
  final int durationMs;
  final double visibleStartMs;
  final double visibleEndMs;
  final double viewportStartMs;
  final double viewportEndMs;
  final double selectionStartMs;
  final double selectionEndMs;
  final int playheadMs;
  final List<int> markersMs;
  final bool overview;
  final Color accent;
  final Color ink;
  final Color muted;
  final Color hairline;
  final Color surface;

  double _x(double timeMs, Size size) {
    final span = math.max(1.0, visibleEndMs - visibleStartMs);
    return (timeMs - visibleStartMs) / span * size.width;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final centerY = size.height / 2;
    canvas.drawLine(
      Offset(0, centerY),
      Offset(size.width, centerY),
      Paint()..color = hairline,
    );

    if (!overview) {
      _paintRuler(canvas, size);
    }

    if (envelope.isEmpty || durationMs <= 0) {
      _paintPlaceholder(canvas, size);
    } else {
      _paintEnvelope(canvas, size);
    }

    if (overview) {
      _paintOverviewViewport(canvas, size);
    } else {
      _paintSelection(canvas, size);
      _paintMarkers(canvas, size);
    }
    _paintPlayhead(canvas, size);
  }

  void _paintRuler(Canvas canvas, Size size) {
    final span = visibleEndMs - visibleStartMs;
    final targetTicks = math.max(2, (size.width / 100).floor());
    const steps = <int>[
      100,
      250,
      500,
      1000,
      2000,
      5000,
      10000,
      30000,
      60000,
      300000,
    ];
    final ideal = span / targetTicks;
    final step = steps.firstWhere((s) => s >= ideal, orElse: () => 600000);
    var tick = (visibleStartMs / step).ceil() * step;
    final linePaint = Paint()..color = hairline.withValues(alpha: 0.65);
    while (tick <= visibleEndMs) {
      final x = _x(tick.toDouble(), size);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), linePaint);
      final painter = TextPainter(
        text: TextSpan(
          text: _compactTime(tick),
          style: TextStyle(color: muted, fontSize: 10),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, Offset(x + 4, 4));
      tick += step;
    }
  }

  void _paintEnvelope(Canvas canvas, Size size) {
    final first = ((visibleStartMs / durationMs) * envelope.length)
        .floor()
        .clamp(0, envelope.length - 1);
    final last = ((visibleEndMs / durationMs) * envelope.length).ceil().clamp(
      first + 1,
      envelope.length,
    );
    final visibleBuckets = last - first;
    final columns = math.max(1, math.min(size.width.floor(), visibleBuckets));
    final bucketsPerColumn = visibleBuckets / columns;
    final topInset = overview ? 5.0 : 24.0;
    final usableHalf = math.max(4.0, (size.height - topInset - 10) / 2);
    final normal = Paint()
      ..color = overview
          ? muted.withValues(alpha: 0.66)
          : ink.withValues(alpha: 0.72)
      ..strokeWidth = overview ? 1.4 : 1.8
      ..strokeCap = StrokeCap.round;
    final selected = Paint()
      ..color = accent
      ..strokeWidth = overview ? 1.4 : 2
      ..strokeCap = StrokeCap.round;
    final normalizedEnvelope = envelope.every(
      (value) => value >= 0 && value <= 1,
    );
    for (var column = 0; column < columns; column++) {
      final bucketStart = first + (column * bucketsPerColumn).floor();
      final bucketEnd = math
          .max(
            bucketStart + 1,
            first + ((column + 1) * bucketsPerColumn).ceil(),
          )
          .clamp(0, envelope.length);
      var loudest = -100.0;
      for (var i = bucketStart; i < bucketEnd; i++) {
        loudest = math.max(loudest, envelope[i]);
      }
      // Envelopes are normally logarithmic dBFS values. The display gamma
      // prevents normal program material from becoming a solid center block.
      final amplitude = EditorWaveform.displayAmplitude(
        loudest,
        normalized: normalizedEnvelope,
      );
      final height = math.max(1.5, amplitude * usableHalf);
      final x = columns <= 1
          ? size.width / 2
          : column / (columns - 1) * size.width;
      final time =
          visibleStartMs + (visibleEndMs - visibleStartMs) * (column / columns);
      final paint = time >= selectionStartMs && time <= selectionEndMs
          ? selected
          : normal;
      canvas.drawLine(
        Offset(x, centerFor(size, topInset) - height),
        Offset(x, centerFor(size, topInset) + height),
        paint,
      );
    }
  }

  double centerFor(Size size, double topInset) =>
      topInset + (size.height - topInset) / 2;

  void _paintPlaceholder(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = muted.withValues(alpha: 0.35)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (var x = 2.0; x < size.width; x += 5) {
      final height = 4 + 8 * (0.5 + 0.5 * math.sin(x * 0.09));
      canvas.drawLine(
        Offset(x, size.height / 2 - height),
        Offset(x, size.height / 2 + height),
        paint,
      );
    }
  }

  void _paintSelection(Canvas canvas, Size size) {
    final rawLeft = _x(selectionStartMs, size);
    final rawRight = _x(selectionEndMs, size);
    final left = rawLeft.clamp(0.0, size.width);
    final right = rawRight.clamp(0.0, size.width);
    if (right <= 0 || left >= size.width) return;
    final rect = Rect.fromLTRB(left, 0, right, size.height);
    canvas.drawRect(rect, Paint()..color = accent.withValues(alpha: 0.10));
    final boundary = Paint()
      ..color = accent
      ..strokeWidth = 2;
    if (rawLeft >= 0 && rawLeft <= size.width) {
      canvas.drawLine(Offset(left, 0), Offset(left, size.height), boundary);
      _paintHandle(canvas, left, size, true);
    }
    if (rawRight >= 0 && rawRight <= size.width) {
      canvas.drawLine(Offset(right, 0), Offset(right, size.height), boundary);
      _paintHandle(canvas, right, size, false);
    }
  }

  void _paintHandle(Canvas canvas, double x, Size size, bool start) {
    final rect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(x + (start ? 7 : -7), size.height / 2),
        width: 14,
        height: 38,
      ),
      const Radius.circular(7),
    );
    canvas.drawRRect(rect, Paint()..color = accent);
    final grip = Paint()
      ..color = surface.withValues(alpha: 0.9)
      ..strokeWidth = 1;
    final gripX = x + (start ? 7 : -7);
    for (final dx in [-2.0, 0.0, 2.0]) {
      canvas.drawLine(
        Offset(gripX + dx, size.height / 2 - 6),
        Offset(gripX + dx, size.height / 2 + 6),
        grip,
      );
    }
  }

  void _paintMarkers(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = muted
      ..strokeWidth = 1;
    for (final marker in markersMs) {
      if (marker < visibleStartMs || marker > visibleEndMs) continue;
      final x = _x(marker.toDouble(), size);
      canvas.drawLine(Offset(x, 22), Offset(x, size.height), paint);
      final path = Path()
        ..moveTo(x, 18)
        ..lineTo(x + 6, 22)
        ..lineTo(x, 26)
        ..close();
      canvas.drawPath(path, Paint()..color = muted);
    }
  }

  void _paintOverviewViewport(Canvas canvas, Size size) {
    final left = _x(viewportStartMs, size).clamp(0.0, size.width);
    final right = _x(viewportEndMs, size).clamp(0.0, size.width);
    final rect = Rect.fromLTRB(left, 1, right, size.height - 1);
    canvas.drawRect(rect, Paint()..color = accent.withValues(alpha: 0.08));
    canvas.drawRect(
      rect,
      Paint()
        ..color = accent.withValues(alpha: 0.72)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  void _paintPlayhead(Canvas canvas, Size size) {
    if (playheadMs < visibleStartMs || playheadMs > visibleEndMs) return;
    final x = _x(playheadMs.toDouble(), size);
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.82)
        ..strokeWidth = overview ? 3 : 4,
    );
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = EditorWaveform.detailedPlayheadColor
        ..strokeWidth = overview ? 1.4 : 2,
    );
    if (!overview) {
      final path = Path()
        ..moveTo(x - 5, 0)
        ..lineTo(x + 5, 0)
        ..lineTo(x, 7)
        ..close();
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.black.withValues(alpha: 0.82)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
      canvas.drawPath(
        path,
        Paint()..color = EditorWaveform.detailedPlayheadColor,
      );
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter oldDelegate) =>
      oldDelegate.envelope != envelope ||
      oldDelegate.durationMs != durationMs ||
      oldDelegate.visibleStartMs != visibleStartMs ||
      oldDelegate.visibleEndMs != visibleEndMs ||
      oldDelegate.viewportStartMs != viewportStartMs ||
      oldDelegate.viewportEndMs != viewportEndMs ||
      oldDelegate.selectionStartMs != selectionStartMs ||
      oldDelegate.selectionEndMs != selectionEndMs ||
      oldDelegate.playheadMs != playheadMs ||
      oldDelegate.markersMs != markersMs ||
      oldDelegate.overview != overview ||
      oldDelegate.accent != accent ||
      oldDelegate.ink != ink;
}

String _compactTime(int milliseconds) {
  final duration = Duration(milliseconds: milliseconds);
  final minutes = duration.inMinutes;
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}

String _spokenTime(int milliseconds) {
  final duration = Duration(milliseconds: milliseconds);
  return '${duration.inMinutes} minutes '
      '${duration.inSeconds.remainder(60)} seconds '
      '${duration.inMilliseconds.remainder(1000)} milliseconds';
}
