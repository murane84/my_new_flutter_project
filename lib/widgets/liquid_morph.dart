import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Aluta's "water drop" move for a lit pill / key going from one choice to
/// the next. Instead of sliding as a rigid block, the pill behaves like a
/// drop of water:
///   1. its front reaches out to the new choice and swells there, joined to
///      the old place by a strand of the same water;
///   2. the strand thins in the middle the further it stretches;
///   3. the old place drains along it and is swallowed whole — never a drop
///      left behind, the old pill clean;
///   4. the new pill bulges a little and settles.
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
    this.wet,
    this.duration = const Duration(milliseconds: 640),
  });

  /// Shown over [child] only where the water is (clipped to the drop) — the
  /// labels' "on the key" look, so text turns light exactly as the water
  /// reaches it and goes back as it drains away.
  final Widget? wet;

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
        final shape =
            to == null ? null : _LiquidPainter.dropAt(_from, to, _c.value);
        final wet = widget.wet;
        return CustomPaint(
          painter: shape == null || widget.paintBehind == null
              ? null
              : _LiquidPainter(shape, widget.paintBehind!),
          foregroundPainter: shape == null || widget.paintFront == null
              ? null
              : _LiquidPainter(shape, widget.paintFront!),
          child: wet == null
              ? child
              : Stack(children: [
                  child!,
                  if (shape != null)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ClipPath(
                            clipper: _DropClip(shape.$1), child: wet),
                      ),
                    ),
                ]),
        );
      },
      child: widget.child,
    );
  }
}

class _DropClip extends CustomClipper<Path> {
  _DropClip(this.path);
  final Path path;
  @override
  Path getClip(Size size) => path;
  @override
  bool shouldReclip(covariant _DropClip old) => old.path != path;
}

class _LiquidPainter extends CustomPainter {
  _LiquidPainter(this.shape, this.paintDrop);

  /// The drop's outline and its head (the new pill) this frame.
  final (Path, Rect) shape;
  final void Function(Canvas, Path, Rect) paintDrop;

  @override
  void paint(Canvas canvas, Size size) =>
      paintDrop(canvas, shape.$1, shape.$2);

  @override
  bool shouldRepaint(covariant _LiquidPainter old) => true;

  static double _clamp(double v) => v.clamp(0.0, 1.0);

  static double _lerp(double a, double b, double t) => a + (b - a) * t;

  /// The front of the drop: it leaves first and arrives early.
  static double headT(double t) =>
      Curves.easeOutCubic.transform(_clamp(t / 0.6));

  /// By this point the old place has drained completely into the new one.
  static const _drained = 0.8;

  static Rect headAt(Rect? from, Rect to, double t) =>
      from == null ? to : Rect.lerp(from, to, headT(t))!;

  static Path _capsule(Rect r) => Path()
    ..addRRect(RRect.fromRectAndRadius(r, Radius.circular(r.shortestSide / 2)));

  /// The water this frame: its outline and its head (the new pill).
  static (Path, Rect) dropAt(Rect? from, Rect to, double t) {
    final f = from;
    if (f == null || t >= 1) return (_capsule(to), to);
    var head = Rect.lerp(f, to, headT(t))!;
    final cy = head.center.dy;

    // 4. Arrival: the new pill bulges a little, then settles (decaying) —
    // the side the water came in from swells first, as a real drop would.
    if (t > 0.6) {
      final k = (t - 0.6) / 0.4;
      final w = math.sin(k * math.pi * 2) * (1 - k) * 0.09;
      final dir = (to.center.dx - f.center.dx).sign;
      head = Rect.fromCenter(
          center: head.center.translate(-dir * w * head.width * 0.3, 0),
          width: head.width * (1 + w),
          height: head.height * (1 - w * 0.6));
    }

    var drop = _capsule(head);
    if (t < _drained) {
      // 1–3. One body of water, never broken: the old place drains (it
      // shrinks where it was and is drawn along the strand) while the front
      // swells at the new one; the strand between thins in the middle as it
      // stretches, and is swallowed whole — the old place left clean.
      final p = t / _drained;
      final left = 1 - Curves.easeIn.transform(p); // what's still behind
      final tcx = _lerp(f.center.dx, head.center.dx,
          Curves.easeIn.transform(p) * 0.9);
      final th = f.height * left;
      final tw = math.max(
          th, _lerp(f.width, f.height, Curves.easeOut.transform(p)) * left);
      if (th > 0.6) {
        final tail = Rect.fromCenter(
            center: Offset(tcx, cy), width: tw, height: th);
        drop = Path.combine(PathOperation.union, drop, _capsule(tail));
        // The strand: as thick as each end where it joins, thinnest in the
        // middle — thinner the further it stretches.
        final x1 = tcx, x2 = head.center.dx;
        final dx = x2 - x1;
        if (dx.abs() > 0.5) {
          final a = th / 2 * 0.98, b = head.height / 2 * 0.98;
          final stretch = _clamp(dx.abs() / (f.width * 2.2));
          final neck = math.min(math.min(a, b),
              head.height / 2 * (0.82 - 0.58 * stretch));
          final mid = (x1 + x2) / 2;
          final strand = Path()
            ..moveTo(x1, cy - a)
            ..cubicTo(x1 + dx * 0.3, cy - a, mid - dx * 0.2, cy - neck, mid,
                cy - neck)
            ..cubicTo(mid + dx * 0.2, cy - neck, x2 - dx * 0.3, cy - b, x2,
                cy - b)
            ..lineTo(x2, cy + b)
            ..cubicTo(x2 - dx * 0.3, cy + b, mid + dx * 0.2, cy + neck, mid,
                cy + neck)
            ..cubicTo(mid - dx * 0.2, cy + neck, x1 + dx * 0.3, cy + a, x1,
                cy + a)
            ..close();
          drop = Path.combine(PathOperation.union, drop, strand);
        }
      }
    }
    return (drop, head);
  }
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
