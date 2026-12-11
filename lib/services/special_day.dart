import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The days Ozily marks: on them the red dot on the i changes (a heart, a
/// crescent, a star, a flower, a flame) or stays the dot, and the splash
/// greets the day instead of a tagline.
enum OzilyDay {
  newYear,
  valentine,
  eidFitr,
  eidAdha,
  muungano,
  mothersDay,
  sabaSaba,
  nyerere,
  uhuru,
  christmas,
}

/// What the dot becomes on the day (null: the usual red dot).
enum DayMark { heart, crescent, star, flower, flame }

extension OzilyDayInfo on OzilyDay {
  DayMark? get mark => switch (this) {
        OzilyDay.valentine => DayMark.heart,
        OzilyDay.eidFitr || OzilyDay.eidAdha => DayMark.crescent,
        OzilyDay.christmas => DayMark.star,
        OzilyDay.mothersDay => DayMark.flower,
        OzilyDay.nyerere => DayMark.flame,
        _ => null,
      };

  /// The splash's line for the day, in Kiswahili or English.
  String greeting({required bool sw}) => sw
      ? switch (this) {
          OzilyDay.newYear => 'Heri ya Mwaka Mpya',
          OzilyDay.valentine => 'Siku ya wapendanao njema',
          OzilyDay.eidFitr => 'Eid Mubarak',
          OzilyDay.eidAdha => 'Eid al-Adha Mubarak',
          OzilyDay.muungano => 'Heri ya Siku ya Muungano',
          OzilyDay.mothersDay => 'Heri ya Siku ya Mama',
          OzilyDay.sabaSaba => 'Heri ya Saba Saba',
          OzilyDay.nyerere => 'Tunamkumbuka Mwalimu Nyerere',
          OzilyDay.uhuru => 'Heri ya Siku ya Uhuru',
          OzilyDay.christmas => 'Heri ya Krismasi',
        }
      : switch (this) {
          OzilyDay.newYear => 'Happy New Year',
          OzilyDay.valentine => 'Happy Valentine’s Day',
          OzilyDay.eidFitr => 'Eid Mubarak',
          OzilyDay.eidAdha => 'Eid al-Adha Mubarak',
          OzilyDay.muungano => 'Happy Union Day',
          OzilyDay.mothersDay => 'Happy Mother’s Day',
          OzilyDay.sabaSaba => 'Happy Saba Saba',
          OzilyDay.nyerere => 'Remembering Mwalimu Nyerere',
          OzilyDay.uhuru => 'Happy Independence Day',
          OzilyDay.christmas => 'Merry Christmas',
        };
}

/// The two Eids follow the moon, so their dates come from this list
/// (expected dates for Tanzania). The sighting can move them a day either
/// way, so the mark is up from the day before to the day after.
const Map<OzilyDay, List<(int, int, int)>> _eids = {
  OzilyDay.eidFitr: [
    (2026, 3, 20), (2027, 3, 10), (2028, 2, 27), (2029, 2, 15),
    (2030, 2, 5), (2031, 1, 25), (2032, 1, 14),
  ],
  OzilyDay.eidAdha: [
    (2026, 5, 27), (2027, 5, 17), (2028, 5, 6), (2029, 4, 25),
    (2030, 4, 14), (2031, 4, 3), (2032, 3, 23),
  ],
};

/// Today's special day, if any (on the phone's own date).
OzilyDay? specialDayOn(DateTime now) {
  final m = now.month, d = now.day;
  if (m == 1 && d == 1) return OzilyDay.newYear;
  if (m == 2 && d == 14) return OzilyDay.valentine;
  if (m == 4 && d == 26) return OzilyDay.muungano;
  if (m == 7 && d == 7) return OzilyDay.sabaSaba;
  if (m == 10 && d == 14) return OzilyDay.nyerere;
  if (m == 12 && d == 9) return OzilyDay.uhuru;
  if (m == 12 && (d == 24 || d == 25)) return OzilyDay.christmas;
  // Mother's Day: the second Sunday of May.
  if (m == 5 && now.weekday == DateTime.sunday && d >= 8 && d <= 14) {
    return OzilyDay.mothersDay;
  }
  // Whole days in UTC, so a summer-time change can't make a gap 23 hours.
  final today = DateTime.utc(now.year, m, d);
  for (final e in _eids.entries) {
    for (final (y, mm, dd) in e.value) {
      final day = DateTime.utc(y, mm, dd);
      final diff = today.difference(day).inDays;
      if (diff >= -1 && diff <= 1) return e.key;
    }
  }
  return null;
}

/// For OzilyWordmark.dot: today's mark in the dot's place, or null on an
/// ordinary day (the red dot).
Widget Function(double dotSize)? todayMarkBuilder() {
  final m = specialDayOn(DateTime.now())?.mark;
  if (m == null) return null;
  return (s) => DayMarkGlyph(mark: m, size: s);
}

/// The day's mark, drawn to sit where the red dot is ([size] = the dot's
/// width; the mark is drawn a little bigger so its shape reads).
class DayMarkGlyph extends StatelessWidget {
  const DayMarkGlyph({super.key, required this.mark, required this.size});

  final DayMark mark;
  final double size;

  @override
  Widget build(BuildContext context) {
    // Big enough for its shape to read at header size (the dot is only ~3
    // px there), and lifted a little so it clears the top of the i's stem.
    // (Sized for Nunito Bold's dot; the name is Nunito Black now, whose dot
    // is 1.33× wider — the mark keeps the size that was tuned.)
    final s = size * 1.95;
    return OverflowBox(
      maxWidth: s,
      maxHeight: s,
      child: Transform.translate(
        offset: Offset(0, -size * 0.26),
        child: SizedBox.square(
          dimension: s,
          child: CustomPaint(painter: _MarkPainter(mark)),
        ),
      ),
    );
  }
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.mark);
  final DayMark mark;

  static const _red = Color(0xFFF50B0A);
  static const _gold = Color(0xFFF5B700);
  static const _pink = Color(0xFFFF5C8A);
  static const _flame = Color(0xFFFF7A00);

  Paint _shade(Rect r, Color c) => Paint()
    ..shader = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color.lerp(c, Colors.white, 0.35)!,
        c,
        Color.lerp(c, Colors.black, 0.35)!,
      ],
    ).createShader(r);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final r = Offset.zero & size;
    final c = r.center;
    switch (mark) {
      case DayMark.heart: {
        final p = Path()
          ..moveTo(c.dx, w * 0.86)
          ..cubicTo(w * 0.1, w * 0.58, w * 0.08, w * 0.22, w * 0.32, w * 0.2)
          ..cubicTo(w * 0.42, w * 0.19, w * 0.48, w * 0.26, c.dx, w * 0.34)
          ..cubicTo(w * 0.52, w * 0.26, w * 0.58, w * 0.19, w * 0.68, w * 0.2)
          ..cubicTo(w * 0.92, w * 0.22, w * 0.9, w * 0.58, c.dx, w * 0.86)
          ..close();
        canvas.drawPath(p, _shade(r, _red));
      }
      case DayMark.crescent: {
        final outer = Path()
          ..addOval(Rect.fromCircle(center: c, radius: w * 0.36));
        final inner = Path()
          ..addOval(Rect.fromCircle(
              center: c.translate(w * 0.16, -w * 0.08), radius: w * 0.3));
        canvas.drawPath(
            Path.combine(PathOperation.difference, outer, inner),
            _shade(r, _gold));
      }
      case DayMark.star: {
        final p = Path();
        for (var i = 0; i < 10; i++) {
          final rad = i.isEven ? w * 0.42 : w * 0.18;
          final a = -math.pi / 2 + i * math.pi / 5;
          final pt = c + Offset(math.cos(a), math.sin(a)) * rad;
          if (i == 0) {
            p.moveTo(pt.dx, pt.dy);
          } else {
            p.lineTo(pt.dx, pt.dy);
          }
        }
        p.close();
        canvas.drawPath(p, _shade(r, _gold));
      }
      case DayMark.flower: {
        final petal = _shade(r, _pink);
        for (var i = 0; i < 5; i++) {
          final a = -math.pi / 2 + i * 2 * math.pi / 5;
          canvas.drawCircle(
              c + Offset(math.cos(a), math.sin(a)) * w * 0.2, w * 0.16, petal);
        }
        canvas.drawCircle(c, w * 0.12, _shade(r, _gold));
      }
      case DayMark.flame: {
        // Nyerere Day: the Uhuru Torch's flame, with a golden heart.
        final p = Path()
          ..moveTo(c.dx, w * 0.06)
          ..cubicTo(w * 0.62, w * 0.3, w * 0.82, w * 0.45, w * 0.78, w * 0.66)
          ..cubicTo(w * 0.75, w * 0.84, w * 0.62, w * 0.94, c.dx, w * 0.94)
          ..cubicTo(w * 0.38, w * 0.94, w * 0.25, w * 0.84, w * 0.22, w * 0.66)
          ..cubicTo(w * 0.2, w * 0.5, w * 0.3, w * 0.42, w * 0.36, w * 0.3)
          ..cubicTo(w * 0.4, w * 0.42, w * 0.46, w * 0.46, c.dx, w * 0.44)
          ..cubicTo(c.dx, w * 0.3, w * 0.46, w * 0.18, c.dx, w * 0.06)
          ..close();
        canvas.drawPath(p, _shade(r, _flame));
        final core = Path()
          ..moveTo(c.dx, w * 0.5)
          ..cubicTo(w * 0.6, w * 0.6, w * 0.64, w * 0.72, w * 0.6, w * 0.8)
          ..cubicTo(w * 0.56, w * 0.88, w * 0.44, w * 0.88, w * 0.4, w * 0.8)
          ..cubicTo(w * 0.36, w * 0.72, w * 0.42, w * 0.62, c.dx, w * 0.5)
          ..close();
        canvas.drawPath(core, _shade(r, _gold));
      }
    }
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.mark != mark;
}
