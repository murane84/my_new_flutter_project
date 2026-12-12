import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;

import '../services/special_day.dart';

/// A special day's look on the splash, on top of the dot on the i:
/// something in the air ([DayAmbient]: snow at Christmas, confetti at New
/// Year, hearts on Valentine's…) and, on some days, something worn by the
/// logo ([DayOnLogoPainter]: a Santa hat on the ribbon's tip, the Eid
/// crescent beside it).

/// The air around the logo for [day]. Gentle, behind everything else; with
/// [still] (the phone asks for less motion) one calm frame, no movement.
class DayAmbient extends StatefulWidget {
  const DayAmbient({super.key, this.day, this.birthday = false,
      this.still = false});

  /// One of Ozily's days, or null with [birthday] (your own day: confetti).
  final OzilyDay? day;
  final bool birthday;
  final bool still;

  @override
  State<DayAmbient> createState() => _DayAmbientState();
}

class _DayAmbientState extends State<DayAmbient>
    with SingleTickerProviderStateMixin {
  Ticker? _ticker;
  final ValueNotifier<double> _t = ValueNotifier<double>(1.6);

  @override
  void initState() {
    super.initState();
    if (!widget.still) {
      _ticker = createTicker((d) => _t.value = d.inMicroseconds / 1e6)
        ..start();
    }
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _AirPainter(
              widget.birthday ? _Air.confetti : _airFor(widget.day), _t),
        ),
      ),
    );
  }
}

enum _Air { snow, confetti, hearts, stars, petals, embers, flag }

_Air? _airFor(OzilyDay? d) => switch (d) {
      null => null,
      OzilyDay.christmas => _Air.snow,
      OzilyDay.newYear => _Air.confetti,
      OzilyDay.valentine => _Air.hearts,
      OzilyDay.eidFitr || OzilyDay.eidAdha => _Air.stars,
      OzilyDay.mothersDay => _Air.petals,
      OzilyDay.nyerere => _Air.embers,
      OzilyDay.muungano || OzilyDay.sabaSaba || OzilyDay.uhuru => _Air.flag,
    };

class _AirPainter extends CustomPainter {
  _AirPainter(this.air, this.t) : super(repaint: t);

  final _Air? air;
  final ValueNotifier<double> t;

  // Tanzania's flag: green, gold, black, blue.
  static const _flag = [
    Color(0xFF1EB53A),
    Color(0xFFFCD116),
    Color(0xFF111111),
    Color(0xFF00A3DD),
  ];
  static const _party = [
    Color(0xFFF50B0A),
    Color(0xFFFFC83D),
    Color(0xFF3DD6FF),
    Color(0xFFB57CFF),
    Color(0xFFFFFFFF),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final air = this.air;
    if (air == null || size.isEmpty) return;
    final time = t.value;
    // Comes in softly over the first second.
    final fade = (time / 1.0).clamp(0.0, 1.0);
    final rnd = math.Random(7);
    final n = switch (air) {
      _Air.snow => 70,
      _Air.stars => 36,
      _Air.embers => 34,
      _ => 44,
    };
    final p = Paint();
    for (var i = 0; i < n; i++) {
      final x0 = rnd.nextDouble();
      final y0 = rnd.nextDouble();
      final speed = 0.5 + rnd.nextDouble();
      final phase = rnd.nextDouble() * math.pi * 2;
      final s = 0.6 + rnd.nextDouble() * 0.9; // size factor
      final c = rnd.nextInt(5);
      switch (air) {
        case _Air.snow:
          // Falls slowly, swaying.
          final y = (y0 + time * 0.045 * speed) % 1.08 - 0.04;
          final x = x0 + math.sin(time * 0.9 * speed + phase) * 0.012;
          p.color = Colors.white.withValues(alpha: 0.75 * fade * (0.5 + s / 3));
          canvas.drawCircle(
              Offset(x * size.width, y * size.height), 1.6 * s + 0.6, p);
        case _Air.confetti:
        case _Air.flag:
          final y = (y0 + time * 0.07 * speed) % 1.1 - 0.05;
          final x = x0 + math.sin(time * 1.3 + phase) * 0.02;
          final col = air == _Air.flag ? _flag[c % 4] : _party[c];
          p.color = col.withValues(alpha: 0.85 * fade);
          canvas.save();
          canvas.translate(x * size.width, y * size.height);
          canvas.rotate(time * 2.2 * speed + phase);
          // A strip turning in the air: its width breathes as it spins.
          final w = 7.0 * s * (0.35 + 0.65 * math.cos(time * 3 * speed + phase).abs());
          canvas.drawRRect(
              RRect.fromRectAndRadius(
                  Rect.fromCenter(center: Offset.zero, width: w, height: 3.2 * s),
                  const Radius.circular(1)),
              p);
          canvas.restore();
        case _Air.hearts:
          // Rise and fade near the top.
          final y = 1.05 - ((y0 + time * 0.05 * speed) % 1.1);
          final x = x0 + math.sin(time * 1.1 + phase) * 0.02;
          final a = (y / 0.35).clamp(0.0, 1.0) * fade;
          p.color = (c.isEven ? const Color(0xFFFF4D6D) : const Color(0xFFF50B0A))
              .withValues(alpha: 0.7 * a);
          _heart(canvas, Offset(x * size.width, y * size.height), 5.5 * s, p);
        case _Air.stars:
          // Still stars that twinkle.
          final tw = 0.35 + 0.65 * (0.5 + 0.5 * math.sin(time * 2.2 * speed + phase));
          p.color = const Color(0xFFFFD86B).withValues(alpha: 0.85 * tw * fade);
          _star(canvas, Offset(x0 * size.width, y0 * size.height * 0.85),
              2.4 * s + 0.8, p);
        case _Air.petals:
          final y = (y0 + time * 0.04 * speed) % 1.08 - 0.04;
          final x = x0 + math.sin(time * 0.8 + phase) * 0.03;
          p.color = (c.isEven ? const Color(0xFFFFB3C7) : const Color(0xFFFF7AA2))
              .withValues(alpha: 0.75 * fade);
          canvas.save();
          canvas.translate(x * size.width, y * size.height);
          canvas.rotate(math.sin(time + phase) * 1.2);
          canvas.drawOval(
              Rect.fromCenter(center: Offset.zero, width: 8 * s, height: 4.6 * s),
              p);
          canvas.restore();
        case _Air.embers:
          // The Uhuru Torch's sparks: rise from below, cooling as they go.
          final y = 1.05 - ((y0 + time * 0.06 * speed) % 1.1);
          final x = x0 + math.sin(time * 1.7 + phase) * 0.015;
          final heat = y.clamp(0.0, 1.0);
          p.color = Color.lerp(const Color(0xFFFFE08A), const Color(0xFFFF5A1F), 1 - heat)!
              .withValues(alpha: 0.8 * heat * fade);
          canvas.drawCircle(Offset(x * size.width, y * size.height), 1.4 * s + 0.4, p);
      }
    }
  }

  static void _heart(Canvas c, Offset o, double r, Paint p) {
    final path = Path()
      ..moveTo(o.dx, o.dy + r * 0.9)
      ..cubicTo(o.dx - r * 1.6, o.dy - r * 0.2, o.dx - r * 0.7, o.dy - r * 1.3,
          o.dx, o.dy - r * 0.45)
      ..cubicTo(o.dx + r * 0.7, o.dy - r * 1.3, o.dx + r * 1.6, o.dy - r * 0.2,
          o.dx, o.dy + r * 0.9)
      ..close();
    c.drawPath(path, p);
  }

  static void _star(Canvas c, Offset o, double r, Paint p) {
    final path = Path();
    for (var k = 0; k < 8; k++) {
      final a = -math.pi / 2 + k * math.pi / 4;
      final rr = k.isEven ? r : r * 0.32;
      final pt = o + Offset(math.cos(a) * rr, math.sin(a) * rr);
      if (k == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    path.close();
    c.drawPath(path, p);
  }

  @override
  bool shouldRepaint(_AirPainter old) => old.air != air;
}

/// What the logo wears on [day], drawn in the logo's own square (logo.png's
/// coordinates). [appear] 0 → 1 brings it on (the hat drops onto the
/// ribbon's tip with a little bounce). Only days where [wears] is true.
class DayOnLogoPainter extends CustomPainter {
  DayOnLogoPainter(this.day, this.appear);

  final OzilyDay day;
  final double appear;

  static bool wears(OzilyDay d) =>
      d == OzilyDay.christmas || d == OzilyDay.eidFitr || d == OzilyDay.eidAdha;

  @override
  void paint(Canvas canvas, Size size) {
    if (appear <= 0) return;
    final s = size.width;
    switch (day) {
      case OzilyDay.christmas:
        _santaHat(canvas, s);
      case OzilyDay.eidFitr || OzilyDay.eidAdha:
        _crescent(canvas, s);
      default:
        break;
    }
  }

  // The hat sits on the taller (right) tip of the ribbon, at 23.5% across and
  // 12.6% down in logo.png, leaning the way the flame leans, its tip flopping
  // over to the right with the pom-pom.
  void _santaHat(Canvas canvas, double s) {
    final drop = Curves.easeOutBack.transform(appear.clamp(0.0, 1.0));
    final o = appear.clamp(0.0, 1.0);
    canvas.save();
    canvas.translate(0, -(1 - drop) * s * 0.22);
    // Around the tip, tilted a little with the flame.
    canvas.translate(s * 0.245, s * 0.175);
    canvas.rotate(0.18);
    Offset q(double x, double y) => Offset(x * s, y * s);

    // The cone: from the brim, up, flopping over to the right.
    final cone = Path()
      ..moveTo(q(-0.10, 0.0).dx, q(-0.10, 0.0).dy)
      ..cubicTo(q(-0.08, -0.10).dx, q(-0.08, -0.10).dy, q(-0.01, -0.19).dx,
          q(-0.01, -0.19).dy, q(0.06, -0.20).dx, q(0.06, -0.20).dy)
      ..cubicTo(q(0.12, -0.21).dx, q(0.12, -0.21).dy, q(0.16, -0.17).dx,
          q(0.16, -0.17).dy, q(0.17, -0.11).dx, q(0.17, -0.11).dy)
      ..cubicTo(q(0.12, -0.15).dx, q(0.12, -0.15).dy, q(0.07, -0.12).dx,
          q(0.07, -0.12).dy, q(0.10, 0.0).dx, q(0.10, 0.0).dy)
      ..close();
    final coneRect = Rect.fromLTRB(-0.10 * s, -0.21 * s, 0.17 * s, 0.0);
    canvas.drawPath(
        cone,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.fromRGBO(232, 52, 58, o),
              Color.fromRGBO(196, 18, 30, o),
              Color.fromRGBO(120, 6, 14, o),
            ],
          ).createShader(coneRect));

    // The white fur brim: a soft band of overlapping puffs.
    final fur = Paint()..color = Color.fromRGBO(255, 255, 255, o);
    final shade = Paint()..color = Color.fromRGBO(214, 214, 222, o);
    for (var i = 0; i <= 6; i++) {
      final x = -0.115 + i * (0.23 / 6);
      canvas.drawCircle(q(x, 0.012), s * 0.032, shade);
    }
    for (var i = 0; i <= 6; i++) {
      final x = -0.115 + i * (0.23 / 6);
      canvas.drawCircle(q(x, 0.0), s * 0.03, fur);
    }
    // The pom-pom on the flopped tip.
    canvas.drawCircle(q(0.175, -0.098), s * 0.036, shade);
    canvas.drawCircle(q(0.172, -0.104), s * 0.033, fur);
    canvas.restore();
  }

  // Eid: a small gold crescent and star above the right side of the logo.
  void _crescent(Canvas canvas, double s) {
    final o = appear.clamp(0.0, 1.0);
    final c = Offset(s * 0.76, s * 0.2 - (1 - o) * s * 0.05);
    final r = s * 0.075;
    final gold = Paint()..color = Color.fromRGBO(255, 205, 90, o);
    final moon = Path.combine(
      PathOperation.difference,
      Path()..addOval(Rect.fromCircle(center: c, radius: r)),
      Path()..addOval(Rect.fromCircle(center: c + Offset(r * 0.45, -r * 0.2), radius: r * 0.85)),
    );
    canvas.drawPath(moon, gold);
    _AirPainter._star(canvas, c + Offset(r * 1.25, -r * 0.55), r * 0.38, gold);
  }

  @override
  bool shouldRepaint(DayOnLogoPainter old) =>
      old.appear != appear || old.day != day;
}
