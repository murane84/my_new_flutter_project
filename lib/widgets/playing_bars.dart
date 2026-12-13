import 'package:flutter/material.dart';

import 'spin_clock.dart';

/// The "this song is playing" mark used in every playlist / queue: four
/// small bars that gently dance (the web queue's look, now shared by the
/// Android / Windows playlist, Up next and Listen Together queues).
/// [scale] 1.0 = 3 px bars up to 19 px tall (for a ~42 px disc).
///
/// On the one shared, gentle clock (spin_clock.dart) and painted, not laid
/// out: only its own small layer repaints each step; still under another
/// page or with less motion.
class PlayingBars extends StatelessWidget {
  const PlayingBars({super.key, required this.color, this.scale = 1.0});
  final Color color;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final s = scale;
    return SizedBox(
      width: 19.5 * s,
      height: 19 * s,
      child: ClockBuilder(
        builder: (_, ms) => CustomPaint(
          painter: _BarsPainter(t: (ms % 900) / 900, color: color, s: s),
        ),
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({required this.t, required this.color, required this.s});

  final double t;
  final Color color;
  final double s;

  static const int _n = 4;
  static const List<double> _phase = [0.0, 0.55, 0.25, 0.8];

  // Triangle wave 0..1.
  static double _wave(double x) {
    x = x - x.floorToDouble();
    return x < 0.5 ? x * 2 : (1 - x) * 2;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = color;
    final w = 3 * s, gap = 2.5 * s, r = Radius.circular(2 * s);
    for (var i = 0; i < _n; i++) {
      final h = (6.0 + _wave(t + _phase[i]) * 13.0) * s;
      final x = i * (w + gap);
      final y = (size.height - h) / 2;
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), r), p);
    }
  }

  @override
  bool shouldRepaint(_BarsPainter o) =>
      o.t != t || o.color != color || o.s != s;
}
