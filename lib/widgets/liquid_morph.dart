import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;

/// Aluta's "water drop" move for a lit pill / key going from one choice to
/// the next. Instead of sliding as a rigid block, the pill behaves like a
/// drop of water:
///   1. its front reaches out to the new choice and swells there, joined to
///      the old place by a strand of the same water;
///   2. the strand thins in the middle the further it stretches, and both
///      ends are pulled out of their pill shape — their shoulders ease into
///      the strand, balanced above and below;
///   3. the old place drains along it, leaning the way the water goes, its
///      back end narrowing to a small round tip (liquid never makes a sharp
///      corner) that follows the water in — the old pill left clean;
///   4. only then is the new one a whole pill again; it bulges a little and
///      settles. Short hops take ~0.5 s, a pour across the row ~0.75 s.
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
    this.duration,
    this.onLanded,
    this.instant = false,
  });

  /// The choice already arrived another way (a swipe carried the whole
  /// page over): the water is simply there — no pour from the old place.
  final bool instant;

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
  /// A fixed length for every move; null (the default) = by distance.
  final Duration? duration;

  /// Called once as the water lands at a new choice (the bulge) — where a
  /// row's tick belongs, so you feel it arrive rather than when you touch.
  final VoidCallback? onLanded;

  @override
  State<LiquidMorph> createState() => _LiquidMorphState();
}

class _LiquidMorphState extends State<LiquidMorph>
    with SingleTickerProviderStateMixin {
  AnimationController? _cMade;
  AnimationController get _c =>
      _cMade ??= (AnimationController(
      vsync: this,
      duration: widget.duration ?? const Duration(milliseconds: 640),
      value: 1)
    ..addListener(_watchLanding));
  Rect? _from;
  Rect? _to;
  bool _landed = true;

  /// A new choice whose place isn't measured yet (rows that measure their
  /// pills after layout get the new index one frame before its rect): the
  /// flow waits for the rect, so it knows how far it goes.
  Rect? _pendingFrom;

  /// A new choice arrived while the water was still stretched between two
  /// places: it gathers where it was going first (quickly), then pours on.
  bool _gathering = false;
  Rect? _staleTarget;

  /// This row's width, remembered after each frame (a size can't be read
  /// while the tree is building — e.g. in didUpdateWidget).
  double _rowW = 0;
  bool _sizeQueued = false;

  void _rememberSize() {
    if (_sizeQueued) return;
    _sizeQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _sizeQueued = false;
      if (!mounted) return;
      final box = context.findRenderObject();
      if (box is RenderBox && box.hasSize) _rowW = box.size.width;
    });
  }

  @override
  void initState() {
    super.initState();
    _to = widget.target;
  }

  void _watchLanding() {
    if (!_landed && _c.value >= 0.6) {
      _landed = true;
      widget.onLanded?.call();
    }
  }

  /// Short hops arrive sooner, long pours take a little longer.
  Duration _durationFor(Rect from, Rect to) {
    final fixed = widget.duration;
    if (fixed != null) return fixed;
    final rowW = _rowW > 0 ? _rowW : math.max(from.right, to.right);
    final d = (to.center.dx - from.center.dx).abs();
    final k = ((d - from.width * 0.5) / (rowW * 0.7)).clamp(0.0, 1.0);
    return Duration(milliseconds: (500 + 250 * k).round());
  }

  @override
  void didUpdateWidget(covariant LiquidMorph old) {
    super.didUpdateWidget(old);
    final t = widget.target;
    if (t == null) return;
    final reduce = (MediaQuery.maybeOf(context)?.disableAnimations ?? false) ||
        widget.instant;
    // Gathering: the next pour reads the latest choice when it starts.
    if (_gathering && !reduce) return;
    if (widget.selectedIndex != old.selectedIndex && _to != null && reduce) {
      _gathering = false;
      // Reduce motion: no water — it's simply there, and the row still
      // ticks (the tick belongs to the choice, not to the animation).
      _pendingFrom = null;
      _from = null;
      _to = t;
      _c.value = 1;
      widget.onLanded?.call();
    } else if (widget.selectedIndex != old.selectedIndex &&
        _to != null &&
        !reduce) {
      // Tapped again while the water is still stretched between two places:
      // starting over from its front would make the rest of it vanish. It
      // gathers where it was going first (~0.12 s), then pours on — and more
      // taps meanwhile just change where it goes next.
      if (_from != null &&
          _c.isAnimating &&
          _c.value < _LiquidPainter._drained) {
        _gather();
        return;
      }
      // Flow from wherever the drop is now.
      final here = _LiquidPainter.headAt(_from, _to!, _c.value);
      if (t == old.target) {
        // Not measured yet: hold still and flow once the new rect arrives.
        _pendingFrom = here;
        _staleTarget = t;
        _c.stop();
        _from = null;
        _to = here;
        return;
      }
      _flow(here, t);
    } else if (_pendingFrom != null && t != _staleTarget) {
      _flow(_pendingFrom!, t);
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

  void _gather() {
    _gathering = true;
    _pendingFrom = null;
    _landed = true; // no tick for a stop on the way
    _c
        .animateTo(_LiquidPainter._drained,
            duration: const Duration(milliseconds: 120), curve: Curves.linear)
        .then((_) {
      if (!mounted || !_gathering) return;
      _gathering = false;
      final here = _LiquidPainter.headAt(_from, _to!, _c.value);
      final next = widget.target;
      if (next == null) return;
      if (next == _to) {
        // The new place isn't measured yet: hold here, pour when it is.
        _pendingFrom = here;
        _staleTarget = next;
        _from = null;
        _to = here;
        _c.value = 1;
        return;
      }
      _flow(here, next);
    });
  }

  void _flow(Rect from, Rect to) {
    _pendingFrom = null;
    _gathering = false;
    _from = from;
    _to = to;
    _c.duration = _durationFor(from, to);
    _landed = false;
    _c.forward(from: 0);
  }

  @override
  void dispose() {
    _cMade?.removeListener(_watchLanding);
    _cMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _rememberSize();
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

    if (t >= _drained) return (_capsule(head), head);
    return (_body(f, head, t / _drained, cy), head);
  }

  static double _ein(double x) => x * x;
  static double _eo(double x) => 1 - (1 - x) * (1 - x);

  /// A pill's half-thickness at u: flat [u0, u1], a front cap (length lf,
  /// pull kf) and a back cap (lb, kb). A pulled end facing the strand eases
  /// off in a smooth shoulder; the tail's free back end becomes a teardrop
  /// whose tip stays round.
  static double _pr(double u, double u0, double u1, double r, double lf,
      double kf, double lb, double kb, bool backFree) {
    if (u >= u0 && u <= u1) return r;
    final front = u > u1;
    final d = front ? (u - u1) / lf : (u0 - u) / lb;
    if (d >= 1) return 0;
    final k = front ? kf : kb;
    final round = math.sqrt(1 - d * d);
    final pulled = (!front && backFree)
        ? round * (1 - 0.4 * math.pow(d, 1.6))
        : (1 + math.cos(math.pi * d)) / 2;
    return r * ((1 - k) * round + k * pulled);
  }

  /// A smooth max (rounds the seam where two thicknesses meet).
  static double _smax(double a, double b, double k) {
    if (k <= 0) return math.max(a, b);
    final h = math.max(k - (a - b).abs(), 0.0) / k;
    return math.max(a, b) + h * h * k / 4;
  }

  /// 1–3. One body of water, drawn as one outline: a thickness r(u) about
  /// the row's centre line, u running the way the water flows. [p] is how
  /// far the old place has drained (0 → 1).
  static Path _body(Rect f, Rect head, double p, double cy) {
    final fcx = f.center.dx, hcx = head.center.dx;
    final dir = hcx >= fcx ? 1.0 : -1.0;
    final rr = head.height / 2;
    final left = 1 - _ein(p); // what's still behind
    final tcx = _lerp(fcx, hcx, _ein(p) * 0.9);
    final th = f.height * left;
    final tw = math.max(th, _lerp(f.width, f.height, _eo(p)) * left);
    final tr = th / 2;
    // Local frame: u = dir·x, so "forward" is always +u.
    final hu = dir * hcx, tu = dir * tcx;
    final span = math.max(hu - tu, 0.0);
    final st = _clamp(span / (f.width * 2.2));
    // How hard the strand pulls the ends out of their pill shape.
    final pull = (1 - _ein(p)) * math.min(1.0, st * 2.5);
    final neck = math.max(
        0.0, math.min(math.min(tr * 0.9, rr * 0.98), rr * (0.82 - 0.58 * st)));
    final on = span > 0.5 && tr > 0.3;
    final nk = on ? neck : 0.0;
    // Head: round front; back drawn out into a shoulder easing into the strand.
    final h0 = hu - head.width / 2 + rr, h1 = hu + head.width / 2 - rr;
    final hlb = rr * (1 + 2.2 * pull), hkb = pull;
    // Tail: front drawn out into the strand; back a teardrop as it drains.
    final t0 = tu - tw / 2 + tr, t1 = tu + tw / 2 - tr;
    final sharp = math.min(0.8, _ein(p) * 1.3);
    final tlf = tr * (1 + 2.2 * pull), tkf = pull;
    final tlb = tr * (1 + 0.9 * sharp), tkb = sharp;
    final uMin = math.min(tr > 0.3 ? t0 - tlb : double.infinity, h0 - hlb);
    final uMax = h1 + rr;

    const n = 96;
    final top = <Offset>[], bot = <Offset>[];
    for (var i = 0; i <= n; i++) {
      final u = uMin + (uMax - uMin) * (1 - math.cos(math.pi * i / n)) / 2;
      var r = _pr(u, h0, h1, rr, rr, 0, hlb, hkb, false);
      if (tr > 0.3) {
        r = math.max(r, _pr(u, t0, t1, tr, tlf, tkf, tlb, tkb, true));
      }
      // The strand runs centre to centre (fading just past each), so it
      // always starts and ends inside water — no seam on short hops.
      if (on) {
        final o = u < tu
            ? (tu - u) / math.max(tr, 1)
            : (u > hu ? (u - hu) / rr : 0.0);
        final fade = o >= 1 ? 0.0 : 1 - o * o * (3 - 2 * o);
        final sv = nk * fade;
        if (sv > 0) r = _smax(r, sv, sv * 0.7);
      }
      // Balanced: as much room above the water as below.
      final x = dir * u;
      top.add(Offset(x, cy - r));
      bot.add(Offset(x, cy + r));
    }
    final pts = [...top, ...bot.reversed];
    // A smooth closed curve through the samples (midpoint quadratics).
    Offset mid(Offset a, Offset b) => Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
    final s0 = mid(pts.last, pts.first);
    final path = Path()..moveTo(s0.dx, s0.dy);
    for (var i = 0; i < pts.length; i++) {
      final a = pts[i], m = mid(a, pts[(i + 1) % pts.length]);
      path.quadraticBezierTo(a.dx, a.dy, m.dx, m.dy);
    }
    return path..close();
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

class _LiquidPillRowState extends State<LiquidPillRow>
    with SingleTickerProviderStateMixin {
  Rect? _target;

  // The pills change size as a choice moves (the lit one's label unfolds,
  // the old one's folds away), so for a moment after each change the lit
  // pill is measured every frame and the water follows it as it grows.
  // Made on the first change only (never in dispose: a ticker can't be
  // created once the widget is leaving the tree).
  Ticker? _follow;

  @override
  void didUpdateWidget(covariant LiquidPillRow old) {
    super.didUpdateWidget(old);
    if (old.selected != widget.selected) {
      final t = _follow ??= createTicker((elapsed) {
        _measure();
        if (elapsed > const Duration(milliseconds: 1000)) _follow?.stop();
      });
      t
        ..stop()
        ..start();
    }
  }

  @override
  void dispose() {
    _follow?.dispose();
    super.dispose();
  }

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
