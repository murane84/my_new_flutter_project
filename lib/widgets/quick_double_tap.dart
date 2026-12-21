import 'package:flutter/gestures.dart' show kDoubleTapSlop, kDoubleTapTimeout;
import 'package:flutter/widgets.dart';

/// A double-tap that never slows a single tap down.
///
/// Flutter's own double-tap (GestureDetector.onDoubleTap) holds back every
/// tap underneath it — a link, a quoted reply, "Read more" — for ~300 ms
/// while it waits to see whether a second tap follows. This one is a plain
/// tap that counts to two: whatever is tappable inside wins its own taps at
/// once and they never count here (two quick taps on a reaction or on
/// play / pause aren't a ❤️), and only the main mouse button counts.
///
/// It takes the single taps that land on nothing tappable, so a parent's
/// onTap doesn't get them — pass what they should do as [onTap].
class QuickDoubleTap extends StatefulWidget {
  const QuickDoubleTap(
      {super.key, required this.onDoubleTap, this.onTap, required this.child});

  /// Null: no double-tap (the child is returned as is).
  final VoidCallback? onDoubleTap;

  /// Every single tap that isn't the second of a double-tap; at once.
  final VoidCallback? onTap;
  final Widget child;

  @override
  State<QuickDoubleTap> createState() => _QuickDoubleTapState();
}

class _QuickDoubleTapState extends State<QuickDoubleTap> {
  final Stopwatch _since = Stopwatch();
  Offset? _lastAt;

  void _tapUp(TapUpDetails d) {
    final last = _lastAt;
    if (last != null &&
        _since.elapsed <= kDoubleTapTimeout &&
        (d.globalPosition - last).distance <= kDoubleTapSlop) {
      _lastAt = null;
      widget.onDoubleTap?.call();
      return;
    }
    _lastAt = d.globalPosition;
    _since
      ..reset()
      ..start();
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onDoubleTap == null) return widget.child;
    return GestureDetector(
      onTapUp: _tapUp,
      excludeFromSemantics: true,
      child: widget.child,
    );
  }
}
