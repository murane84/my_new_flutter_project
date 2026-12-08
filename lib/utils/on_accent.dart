import 'package:flutter/material.dart';

import 'readable.dart';

/// White or dark ink, whichever reads on [c] — for icons / text on a solid
/// accent fill. Works for every theme colour, in light and dark mode (a tint
/// of the accent under an accent-coloured icon vanished on some themes).
///
/// The same choice as [readableOn] everywhere: white on dark and vivid
/// fills (neon pink included), dark ink only on light ones.
Color onAccent(Color c) => readableOn(c);
