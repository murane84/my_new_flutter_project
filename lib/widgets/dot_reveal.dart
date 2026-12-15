import 'dart:math' as math;

import 'package:flutter/material.dart';

/// A page that opens out of a point: the screen is covered in [color] with a
/// round window at [center] that widens until it has uncovered everything,
/// then the cover goes away. Used to grow Ozily's Wallet Diary out of the
/// red dot on the i when the app reopens where it was left.
void showDotReveal(
  BuildContext context,
  Offset center, {
  required Color color,
  Duration duration = const Duration(milliseconds: 520),
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  // The phone asks for less motion: no cover at all.
  if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return;
  late OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _DotReveal(
      center: center,
      color: color,
      duration: duration,
      onDone: () {
        if (entry.mounted) entry.remove();
      },
    ),
  );
  overlay.insert(entry);
}

class _DotReveal extends StatefulWidget {
  const _DotReveal({
    required this.center,
    required this.color,
    required this.duration,
    required this.onDone,
  });

  final Offset center;
  final Color color;
  final Duration duration;
  final VoidCallback onDone;

  @override
  State<_DotReveal> createState() => _DotRevealState();
}

class _DotRevealState extends State<_DotReveal>
    with SingleTickerProviderStateMixin {
  AnimationController? _cMade;
  AnimationController get _c =>
      _cMade ??= (AnimationController(vsync: this, duration: widget.duration)
        ..forward().whenComplete(widget.onDone));

  @override
  void dispose() {
    _cMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) => CustomPaint(
          size: Size.infinite,
          painter: _HolePainter(
            center: widget.center,
            t: Curves.easeInCubic.transform(_c.value),
            color: widget.color,
          ),
        ),
      ),
    );
  }
}

class _HolePainter extends CustomPainter {
  _HolePainter({required this.center, required this.t, required this.color});

  final Offset center;
  final double t;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // Far enough to clear the farthest corner.
    final far = [
      Offset.zero,
      Offset(size.width, 0),
      Offset(0, size.height),
      Offset(size.width, size.height),
    ].map((p) => (p - center).distance).reduce(math.max);
    final r = far * t;
    final cover = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addOval(Rect.fromCircle(center: center, radius: r));
    canvas.drawPath(cover, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_HolePainter old) =>
      old.t != t || old.center != center || old.color != color;
}
