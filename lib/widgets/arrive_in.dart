import 'dart:async';

import 'package:flutter/material.dart';

/// A bubble arriving while you read: it rises a few pixels and settles with
/// a small spring, once ([delay] later, for one of a burst). Only moves and
/// fades it: nothing is laid out again. Less motion: a plain fade.
class ArriveIn extends StatefulWidget {
  const ArriveIn(
      {super.key,
      required this.child,
      this.delay = Duration.zero,
      this.alignment = Alignment.bottomLeft,
      this.play = true});

  final Widget child;
  final Duration delay;

  /// false: already in its place (no rise). A bubble that arrived keeps its
  /// ArriveIn after the rise is over, so the bubble inside it (a photo, a
  /// voice note playing) isn't built again from nothing, which flashed it.
  final bool play;

  /// Where it grows from (an incoming bubble: its own side).
  final Alignment alignment;

  @override
  State<ArriveIn> createState() => _ArriveInState();
}

class _ArriveInState extends State<ArriveIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 420));
  Timer? _wait;

  // Up a little past its place, then settled (a soft spring, not a bounce).
  static const Curve _spring = Cubic(0.34, 1.56, 0.64, 1);

  @override
  void initState() {
    super.initState();
    if (!widget.play) {
      _c.value = 1;
    } else if (widget.delay == Duration.zero) {
      _c.forward();
    } else {
      _wait = Timer(widget.delay, () {
        if (mounted) _c.forward();
      });
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (_, child) {
        final t = _c.value;
        final fade = Curves.easeOut.transform((t / 0.5).clamp(0.0, 1.0));
        if (still) return Opacity(opacity: fade, child: child);
        final s = _spring.transform(t);
        return Opacity(
          opacity: fade,
          child: Transform.translate(
            offset: Offset(0, (1 - s) * 10),
            child: Transform.scale(
                scale: 0.94 + 0.06 * s,
                alignment: widget.alignment,
                child: child),
          ),
        );
      },
    );
  }
}
