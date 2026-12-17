import 'package:flutter/gestures.dart' show kDoubleTapSlop, kDoubleTapTimeout;
import 'package:flutter/widgets.dart';

/// A double-tap that never slows a single tap down.
///
/// Flutter's own double-tap (GestureDetector.onDoubleTap) holds back every
/// tap underneath it — a link, a quoted reply, "Read more" — for ~300 ms
/// while it waits to see whether a second tap follows. This one only
/// watches the finger (it takes part in no gesture contest), so taps inside
/// fire at once and a quick second tap on the same spot still counts.
class QuickDoubleTap extends StatefulWidget {
  const QuickDoubleTap({super.key, required this.onDoubleTap, required this.child});

  /// Null: no double-tap (the child is returned as is).
  final VoidCallback? onDoubleTap;
  final Widget child;

  @override
  State<QuickDoubleTap> createState() => _QuickDoubleTapState();
}

class _QuickDoubleTapState extends State<QuickDoubleTap> {
  int? _pointer;
  Offset _downAt = Offset.zero;
  Duration _downTime = Duration.zero;
  bool _moved = false;
  Offset? _lastTapAt;
  Duration _lastTapTime = Duration.zero;

  // A tap: a short press that didn't wander (a scroll or a hold isn't one).
  static const Duration _tapMax = Duration(milliseconds: 250);

  void _down(PointerDownEvent e) {
    if (_pointer != null) {
      _pointer = null; // a second finger: not a tap
      return;
    }
    _pointer = e.pointer;
    _downAt = e.position;
    _downTime = e.timeStamp;
    _moved = false;
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    if ((e.position - _downAt).distance > kDoubleTapSlop / 2) _moved = true;
  }

  void _up(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    if (_moved || e.timeStamp - _downTime > _tapMax) {
      _lastTapAt = null;
      return;
    }
    final last = _lastTapAt;
    if (last != null &&
        e.timeStamp - _lastTapTime <= kDoubleTapTimeout &&
        (e.position - last).distance <= kDoubleTapSlop) {
      _lastTapAt = null;
      widget.onDoubleTap?.call();
      return;
    }
    _lastTapAt = e.position;
    _lastTapTime = e.timeStamp;
  }

  void _cancel(PointerCancelEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    _lastTapAt = null;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onDoubleTap == null) return widget.child;
    return Listener(
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _up,
      onPointerCancel: _cancel,
      child: widget.child,
    );
  }
}
