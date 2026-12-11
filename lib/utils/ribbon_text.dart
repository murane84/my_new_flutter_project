import 'package:flutter/material.dart';

/// Text in the "ribbon" look: a smooth shade across the letters, light at
/// the top left, through [tint], to deep at the bottom right — the way the
/// Ozily wordmark is drawn. Used for names that carry someone's own colour
/// (Our Space's title and the couple's names).
///
/// [onCard]: the text sits on a card filled with [tint] itself — then it's
/// white → a soft tint on a deep card, or deep tint letters on a light one,
/// so it always reads.
Widget ribbonText(
  String text,
  Color tint,
  TextStyle style, {
  bool dark = false,
  bool onCard = false,
  int maxLines = 1,
}) {
  final List<Color> colors;
  if (onCard) {
    colors = tint.computeLuminance() > 0.7
        ? [
            Color.lerp(tint, Colors.black, 0.35)!,
            Color.lerp(tint, Colors.black, 0.62)!,
          ]
        : [
            Colors.white,
            Colors.white,
            Color.lerp(tint, Colors.white, 0.72)!,
          ];
  } else if (dark) {
    colors = [
      Color.lerp(tint, Colors.white, 0.6)!,
      Color.lerp(tint, Colors.white, 0.25)!,
      tint,
    ];
  } else {
    colors = [
      Color.lerp(tint, Colors.white, 0.2)!,
      tint,
      Color.lerp(tint, Colors.black, 0.45)!,
    ];
  }
  return ShaderMask(
    blendMode: BlendMode.srcIn,
    shaderCallback: (r) => LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: colors,
    ).createShader(r),
    child: Text(
      text,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: style.copyWith(color: Colors.white),
    ),
  );
}
