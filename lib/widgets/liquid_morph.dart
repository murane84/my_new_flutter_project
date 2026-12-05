import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Aluta's "water drop" move for a lit pill / key going from one choice to
/// the next. Instead of sliding as a rigid block, the pill behaves like a
/// drop of water:
///   1. its front reaches out towards the new choice while its back holds on
///      (it stretches, joined by a liquid bridge);
///   2. the bridge thins into a neck and pinches off;
///   3. the small droplet left behind rushes after and is absorbed;
///   4. the drop settles with a little wobble.
///
/// [target] is the lit rect in this widget's own coordinates (null until
/// measured). [paintBehind] paints the drop under [child] (a key behind its
/// labels); [paintFront] over it (a translucent tint + rim). Both get the
/// drop's outline and its current head rect.
class LiquidMorph extends StatefulWidget {
  const LiquidMorph({
    super.key,
    required this.target,
    required this.selectedIndex,
    required this.child,
    this.paintBehind,
    this.paintFront,
    this.duration = const Duration(milliseconds: 640),
  });

  final Rect? target;

  /// Only a change of choice flows; the same choice resized just follows.
  final int selectedIndex;
  final Widget child;
  final void Function(Canvas canvas, Path drop, Rect head)? paintBehind;
  final void Function(Canvas canvas, Path drop, Rect head)? paintFront;
  final Duration duration;

  @override
  State<LiquidMorph> createState() => _LiquidMorphState();
}

class _LiquidMorphState extends State<LiquidMorph>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: widget.duration, value: 1);
  Rect? _from;
  Rect? _to;

  @override
  void initState() {
    super.initState();
    _to = widget.target;
  }

  @override
  void didUpdateWidget(covariant LiquidMorph old) {
    super.didUpdateWidget(old);
    final t = widget.target;
    if (t == null) return;
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (widget.selectedIndex != old.selectedIndex &&
        _to != null &&
        !reduce) {
      // Flow from wherever the drop is now (even mid-flight).
      _from = _LiquidPainter.headAt(_from, _to!, _c.value);
      _to = t;
      _c.forward(from: 0);
    } else if (t != _to) {
      // Same choice, new size (a resize / a label folding): just follow.
      if (_c.isAnimating) {
        _to = t;
      } else {
        _from = null;
        _to = t;
      }
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // (Always the same tree, measured or not, so the child keeps its state.)
    return AnimatedBuilder(
      animation: _c,
      builder: (_, child) {
        final to = _to;
        return CustomPaint(
          painter: to == null || widget.paintBehind == null
              ? null
              : _LiquidPainter(_from, to, _c.value, widget.paintBehind!),
          foregroundPainter: to == null || widget.paintFront == null
              ? null
              : _LiquidPainter(_from, to, _c.value, widget.paintFront!),
          child: child,
        );
      },
      child: widget.child,
    );
  }
}

class _LiquidPainter extends CustomPainter {
  _LiquidPainter(this.from, this.to, this.t, this.paintDrop);

  final Rect? from;
  final Rect to;
  final double t;
  final void Function(Canvas, Path, Rect) paintDrop;

  static double _clamp(double v) => v.clamp(0.0, 1.0);

  static double _lerp(double a, double b, double t) => a + (b - a) * t;

  /// The front of the drop: it leaves first and arrives early.
  static double headT(double t) =>
      Curves.easeOutCubic.transform(_clamp(t / 0.6));

  /// When the bridge pinches off; after it, the droplet left behind is
  /// absorbed by this point.
  static const _pinch = 0.34;
  static const _absorbed = 0.84;

  static Rect headAt(Rect? from, Rect to, double t) =>
      from == null ? to : Rect.lerp(from, to, headT(t))!;

  static Path _capsule(Rect r) => Path()
    ..addRRect(RRect.fromRectAndRadius(r, Radius.circular(r.shortestSide / 2)));

  static Path _dot(Offset c, double r) =>
      Path()..addOval(Rect.fromCircle(center: c, radius: r));

  @override
  void paint(Canvas canvas, Size size) {
    final f = from;
    if (f == null || t >= 1) {
      paintDrop(canvas, _capsule(to), to);
      return;
    }
    var head = Rect.lerp(f, to, headT(t))!;
    final h = head.height;
    final cy = head.center.dy;

    // 4. Arrival: a small wobble — wider and flatter, then back (decaying).
    if (t > 0.6) {
      final k = (t - 0.6) / 0.4;
      final w = math.sin(k * math.pi * 2) * (1 - k) * 0.09;
      head = Rect.fromCenter(
          center: head.center,
          width: head.width * (1 + w),
          height: head.height * (1 - w * 0.6));
    }

    var drop = _capsule(head);
    if (t < _pinch) {
      // 1–2. The back holds on where it was, draining (narrowing) as the
      // front pulls away; a liquid bridge joins them, its neck thinning to
      // nothing at the pinch.
      final p = t / _pinch;
      final tw = _lerp(f.width, f.height * 0.9, Curves.easeIn.transform(p));
      final tail = Rect.fromCenter(
          center: f.center, width: tw, height: f.height * (1 - 0.12 * p));
      final neck = (h / 2) * 0.92 * (1 - Curves.easeIn.transform(p));
      final x1 = tail.center.dx, x2 = head.center.dx;
      final dx = x2 - x1;
      if (dx.abs() > 0.5 && neck > 0.4) {
        final hh = math.min(tail.height, head.height) / 2 * 0.98;
        final mid = (x1 + x2) / 2;
        final bridge = Path()
          ..moveTo(x1, cy - hh)
          ..cubicTo(x1 + dx * 0.35, cy - hh, mid - dx * 0.18, cy - neck, mid,
              cy - neck)
          ..cubicTo(mid + dx * 0.18, cy - neck, x2 - dx * 0.35, cy - hh, x2,
              cy - hh)
          ..lineTo(x2, cy + hh)
          ..cubicTo(x2 - dx * 0.35, cy + hh, mid + dx * 0.18, cy + neck, mid,
              cy + neck)
          ..cubicTo(mid - dx * 0.18, cy + neck, x1 + dx * 0.35, cy + hh, x1,
              cy + hh)
          ..close();
        drop = Path.combine(PathOperation.union, drop, bridge);
      }
      drop = Path.combine(PathOperation.union, drop, _capsule(tail));
    } else if (t < _absorbed) {
      // 3. Pinched off: the droplet left behind (and a tiny satellite, as
      // water does) rushes after the drop, shrinking, and is absorbed.
      final p =
          Curves.easeInOut.transform((t - _pinch) / (_absorbed - _pinch));
      final x = _lerp(f.center.dx, head.center.dx, p);
      drop = Path.combine(PathOperation.union, drop,
          _dot(Offset(x, cy), _lerp(h * 0.34, h * 0.12, p)));
      if (p < 0.6) {
        final sx = _lerp(f.center.dx, x, 0.55);
        drop = Path.combine(PathOperation.union, drop,
            _dot(Offset(sx, cy), h * 0.09 * (1 - p / 0.6)));
      }
    }
    paintDrop(canvas, drop, head);
  }

  @override
  bool shouldRepaint(covariant _LiquidPainter old) =>
      old.t != t || old.to != to || old.from != from;
}


/// A row of separate pills (Harmony · Circle · Glow · Wallet Diary) whose lit
/// state moves between them as a drop of water ([LiquidMorph]). The pills
/// are measured by their [keys]; [selected] is the lit one (-1: none).
class LiquidPillRow extends StatefulWidget {
  const LiquidPillRow({
    super.key,
    required this.selected,
    required this.keys,
    required this.child,
    this.paintBehind,
    this.paintFront,
  });

  final int selected;
  final List<GlobalKey> keys;
  final Widget child;
  final void Function(Canvas canvas, Path drop, Rect head)? paintBehind;
  final void Function(Canvas canvas, Path drop, Rect head)? paintFront;

  @override
  State<LiquidPillRow> createState() => _LiquidPillRowState();
}

class _LiquidPillRowState extends State<LiquidPillRow> {
  Rect? _target;

  void _measure() {
    if (!mounted) return;
    final i = widget.selected;
    Rect? r;
    if (i >= 0 && i < widget.keys.length) {
      final me = context.findRenderObject();
      final it = widget.keys[i].currentContext?.findRenderObject();
      if (me is RenderBox &&
          it is RenderBox &&
          me.hasSize &&
          it.hasSize &&
          it.attached) {
        r = it.localToGlobal(Offset.zero, ancestor: me) & it.size;
      }
    }
    if (r != _target) setState(() => _target = r);
  }

  @override
  Widget build(BuildContext context) {
    // Measured after layout (sizes change as labels fold / badges move).
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    return LiquidMorph(
      target: _target,
      selectedIndex: widget.selected,
      paintBehind: widget.paintBehind,
      paintFront: widget.paintFront,
      child: widget.child,
    );
  }
}
