import 'package:flutter/material.dart';

/// The logo's red: the dot on the i, the icon, the splash.
const Color kOzilyRed = Color(0xFFF50B0A);

/// The logo's Hero tag: the splash's logo glides on into the next screen's
/// (Preload, Lock, sign-in) instead of fading out and popping back in.
const String kOzilyLogoHero = 'ozily-logo';

/// The name's Hero tag: the loading screen's "Ozily" flies up into the
/// home header's.
const String kOzilyNameHero = 'ozily-name';

/// A flight that cross-fades from one look of the name to the other (white
/// on the loading screen → black ink in the header) while it travels.
Widget ozilyCrossFadeShuttle(
  BuildContext flightContext,
  Animation<double> animation,
  HeroFlightDirection direction,
  BuildContext fromContext,
  BuildContext toContext,
) {
  var from = (fromContext.widget as Hero).child;
  var to = (toContext.widget as Hero).child;
  // On a pop the animation runs backwards: keep "from" fading out.
  if (direction == HeroFlightDirection.pop) {
    final t = from;
    from = to;
    to = t;
  }
  return Stack(
    alignment: Alignment.center,
    children: [
      FadeTransition(
        opacity: ReverseAnimation(animation),
        child: FittedBox(child: from),
      ),
      FadeTransition(opacity: animation, child: FittedBox(child: to)),
    ],
  );
}

/// "Ozily" with a dotless i, so the dot can be drawn on its own in red.
const String kOzilyDotless = 'Ozıly';

/// The name's weight everywhere (header, splash, loading screen, sign-in,
/// About): Nunito Black, bundled with the app — so neither the reader's
/// text style nor the phone's own font ever changes it.
const FontWeight kOzilyWeight = FontWeight.w900;

/// Where Nunito Black puts the i's dot, in em: its centre is 0.141 right of
/// the glyph's left edge and 0.657 above the baseline; it's 0.193 across
/// (measured from the font file, like the Bold's 0.127 / 0.655 / 0.145).
const double _dotCx = 0.141, _dotCy = 0.657, _dotD = 0.193;

/// Nunito Black's O, in em: centre 0.404 right of its left edge and 0.3525
/// above the baseline; 0.727 tall. The record drawn in its place is 0.72.
const double _oCx = 0.404, _oCy = 0.3525, _oD = 0.72;

/// The square the red dot fills, for an 'ı' whose left edge is at [left] on
/// a line whose alphabetic baseline is at [baseline], at [fontSize].
Rect ozilyDotRect(double left, double baseline, double fontSize) {
  final d = _dotD * fontSize;
  return Rect.fromCenter(
    center: Offset(left + _dotCx * fontSize, baseline - _dotCy * fontSize),
    width: d,
    height: d,
  );
}

/// The red dot on the i, in the ribbon look (light at the top left → the
/// logo red → deep crimson).
class OzilyDot extends StatelessWidget {
  const OzilyDot({super.key, required this.size, this.color = kOzilyRed});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(color, Colors.white, 0.3)!,
            color,
            Color.lerp(color, Colors.black, 0.4)!,
          ],
          stops: const [0.0, 0.5, 1.0],
        ),
      ),
    );
  }
}

/// "Ozily" as the header shows it: black ink with the ribbon shading
/// (white → silver in dark mode), so it never fights the user's accent, and
/// the logo-red dot on the i. Always Nunito Black, whatever the app font, so
/// the dot lands exactly where the font's own dot would be.
class OzilyWordmark extends StatelessWidget {
  const OzilyWordmark({
    super.key,
    this.fontSize = 20,
    this.letterSpacing = 0.4,
    this.colors,
    this.dot,
    this.spinning = false,
  });

  final double fontSize;
  final double letterSpacing;

  /// The ink, top left → bottom right (default: black ink / light silver).
  final List<Color>? colors;

  /// Something in the dot's place (a special day's mark), given the dot's
  /// width; same spot.
  final Widget Function(double dotSize)? dot;

  /// Listening together: the O turns into a small spinning record.
  final bool spinning;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Follows the reader's text size, but never so far it crowds the bar.
    final fs = MediaQuery.textScalerOf(context)
        .clamp(maxScaleFactor: 1.3)
        .scale(fontSize);
    final style = TextStyle(
      fontFamily: 'Nunito',
      fontWeight: kOzilyWeight,
      fontSize: fs,
      height: 1.0,
      letterSpacing: letterSpacing,
      color: Colors.white,
    );
    // While spinning, the O is left out (same width, no ink) and the record
    // takes its place. Measured with the very spans drawn below, so a
    // colour change at the O can't nudge the letters after it.
    final span = TextSpan(children: [
      TextSpan(
          text: 'O',
          style: spinning
              ? style.copyWith(color: const Color(0x00000000))
              : null),
      const TextSpan(text: 'zıly'),
    ], style: style);
    final tp = TextPainter(
      text: span,
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      maxLines: 1,
    )..layout();
    final baseline = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    final boxes = tp.getBoxesForSelection(
        const TextSelection(baseOffset: 2, extentOffset: 3));
    final oBoxes = tp.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 1));
    final size = tp.size;
    tp.dispose();
    final oLeft = oBoxes.isEmpty ? 0.0 : oBoxes.first.left;
    final oRect = Rect.fromCenter(
      center: Offset(oLeft + _oCx * fs, baseline - _oCy * fs),
      width: _oD * fs,
      height: _oD * fs,
    );
    final dotRect = ozilyDotRect(
        boxes.isEmpty ? size.width * 0.42 : boxes.first.left, baseline, fs);
    final ink = colors ??
        (dark
            ? const [Color(0xFFFFFFFF), Color(0xFFE4E4EA), Color(0xFFB4B4C0)]
            : const [Color(0xFF4A4A4A), Color(0xFF1C1C1C), Color(0xFF000000)]);
    return Semantics(
      label: 'Ozily',
      child: ExcludeSemantics(
        child: SizedBox(
          width: size.width,
          height: size.height,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              ShaderMask(
                blendMode: BlendMode.srcIn,
                shaderCallback: (r) => LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: ink,
                ).createShader(r),
                child: Text.rich(
                  span,
                  maxLines: 1,
                  softWrap: false,
                  textScaler: TextScaler.noScaling,
                ),
              ),
              if (spinning)
                Positioned.fromRect(
                  rect: oRect,
                  child: _SpinningRecord(ink: ink, size: oRect.width),
                ),
              Positioned.fromRect(
                rect: dotRect,
                child: dot?.call(dotRect.width) ?? OzilyDot(size: dotRect.width),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The O as a small record while people listen together: grooves in the
/// wordmark's ink, a logo-red label, turning slowly (still when the phone
/// asks for less motion).
class _SpinningRecord extends StatefulWidget {
  const _SpinningRecord({required this.ink, required this.size});

  final List<Color> ink;
  final double size;

  @override
  State<_SpinningRecord> createState() => _SpinningRecordState();
}

class _SpinningRecordState extends State<_SpinningRecord>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 2400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still) {
      _spin.stop();
    } else if (!_spin.isAnimating) {
      _spin.repeat();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final disc = widget.ink.last;
    // Grooves in the opposite tone, so they show on a black or a silver disc.
    final groove = (disc.computeLuminance() < 0.5 ? Colors.white : Colors.black)
        .withValues(alpha: 0.28);
    // Its own layer: a session can last an hour, and only this tiny disc
    // should repaint each frame — not the whole header.
    return RepaintBoundary(
      child: RotationTransition(
        turns: _spin,
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: _RecordPainter(disc: disc, groove: groove),
        ),
      ),
    );
  }
}

class _RecordPainter extends CustomPainter {
  _RecordPainter({required this.disc, required this.groove});

  final Color disc;
  final Color groove;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    canvas.drawCircle(c, r, Paint()..color = disc);
    final g = Paint()
      ..color = groove
      ..style = PaintingStyle.stroke
      ..strokeWidth = r * 0.06;
    for (final k in const [0.82, 0.66]) {
      canvas.drawCircle(c, r * k, g);
    }
    // The label, and a light catching one side so the turn shows.
    canvas.drawCircle(c, r * 0.38, Paint()..color = kOzilyRed);
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: r * 0.9),
      -2.4,
      0.9,
      false,
      Paint()
        ..color = groove.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 0.09
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(c, r * 0.08, Paint()..color = disc);
  }

  @override
  bool shouldRepaint(_RecordPainter old) =>
      old.disc != disc || old.groove != groove;
}

/// Where the red dot's centre sits inside an [OzilyWordmark] of this size
/// (local to the wordmark's top-left) — so a page can grow out of the dot.
Offset ozilyDotCenter(
  BuildContext context, {
  double fontSize = 20,
  double letterSpacing = 0.4,
}) {
  final fs = MediaQuery.textScalerOf(context)
      .clamp(maxScaleFactor: 1.3)
      .scale(fontSize);
  final tp = TextPainter(
    text: TextSpan(
      text: kOzilyDotless,
      style: TextStyle(
        fontFamily: 'Nunito',
        fontWeight: kOzilyWeight,
        fontSize: fs,
        height: 1.0,
        letterSpacing: letterSpacing,
      ),
    ),
    textDirection: TextDirection.ltr,
    textScaler: TextScaler.noScaling,
    maxLines: 1,
  )..layout();
  final baseline = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
  final boxes = tp.getBoxesForSelection(
      const TextSelection(baseOffset: 2, extentOffset: 3));
  final w = tp.size.width;
  tp.dispose();
  return ozilyDotRect(boxes.isEmpty ? w * 0.42 : boxes.first.left, baseline, fs)
      .center;
}
