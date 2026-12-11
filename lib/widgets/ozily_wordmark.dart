import 'package:flutter/material.dart';

/// The logo's red: the dot on the i, the icon, the splash.
const Color kOzilyRed = Color(0xFFF50B0A);

/// "Ozily" with a dotless i, so the dot can be drawn on its own in red.
const String kOzilyDotless = 'Ozıly';

/// Where Nunito Bold puts the i's dot, in em: its centre is 0.127 right of
/// the glyph's left edge and 0.655 above the baseline; it's 0.145 across.
const double _dotCx = 0.127, _dotCy = 0.655, _dotD = 0.145;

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
/// the logo-red dot on the i. Always Nunito Bold, whatever the app font, so
/// the dot lands exactly where the font's own dot would be.
class OzilyWordmark extends StatelessWidget {
  const OzilyWordmark({
    super.key,
    this.fontSize = 20,
    this.letterSpacing = 0.4,
    this.colors,
    this.dot,
  });

  final double fontSize;
  final double letterSpacing;

  /// The ink, top left → bottom right (default: black ink / light silver).
  final List<Color>? colors;

  /// Something in the dot's place (a special day's mark); same spot.
  final Widget? dot;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Follows the reader's text size, but never so far it crowds the bar.
    final fs = MediaQuery.textScalerOf(context)
        .clamp(maxScaleFactor: 1.3)
        .scale(fontSize);
    final style = TextStyle(
      fontFamily: 'Nunito',
      fontWeight: FontWeight.w700,
      fontSize: fs,
      height: 1.0,
      letterSpacing: letterSpacing,
      color: Colors.white,
    );
    final tp = TextPainter(
      text: TextSpan(text: kOzilyDotless, style: style),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      maxLines: 1,
    )..layout();
    final baseline = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    final boxes = tp.getBoxesForSelection(
        const TextSelection(baseOffset: 2, extentOffset: 3));
    final size = tp.size;
    tp.dispose();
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
                child: Text(
                  kOzilyDotless,
                  style: style,
                  maxLines: 1,
                  softWrap: false,
                  textScaler: TextScaler.noScaling,
                ),
              ),
              Positioned.fromRect(
                rect: dotRect,
                child: dot ?? OzilyDot(size: dotRect.width),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
