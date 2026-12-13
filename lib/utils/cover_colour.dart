import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// A cover's lively colour (Now Playing's accent), worked out the light
/// way: the picture is decoded tiny (48 px wide) by the engine, and the
/// colour counting runs on a background isolate — the drawing thread only
/// waits. Prefers a vibrant hue (well saturated, mid light), else the
/// picture's overall colour. Replaces the palette_generator package
/// (discontinued; it did all its counting on the drawing thread).
Future<Color?> coverColour(ImageProvider provider) async {
  final img = await _resolve(ResizeImage(provider, width: 48));
  if (img == null) return null;
  try {
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    final argb = await compute(
        _pick, (data.buffer.asUint8List(), img.width, img.height));
    return argb == null ? null : Color(argb);
  } finally {
    img.dispose();
  }
}

Future<ui.Image?> _resolve(ImageProvider p) {
  final done = Completer<ui.Image?>();
  final stream = p.resolve(ImageConfiguration.empty);
  late final ImageStreamListener l;
  l = ImageStreamListener((info, _) {
    if (!done.isCompleted) done.complete(info.image.clone());
    info.dispose();
    stream.removeListener(l);
  }, onError: (_, _) {
    if (!done.isCompleted) done.complete(null);
    stream.removeListener(l);
  });
  stream.addListener(l);
  return done.future.timeout(const Duration(seconds: 8), onTimeout: () {
    stream.removeListener(l);
    return null;
  });
}

/// (rgba bytes, width, height) → ARGB, or null for an empty picture.
int? _pick((Uint8List, int, int) a) {
  final (px, w, h) = a;
  const buckets = 36; // 10° of hue each
  final weight = List<double>.filled(buckets, 0);
  final rs = List<double>.filled(buckets, 0),
      gs = List<double>.filled(buckets, 0),
      bs = List<double>.filled(buckets, 0);
  double ar = 0, ag = 0, ab = 0;
  var n = 0;
  for (var i = 0; i + 3 < px.length; i += 4) {
    if (px[i + 3] < 128) continue; // see-through
    final r = px[i] / 255, g = px[i + 1] / 255, b = px[i + 2] / 255;
    ar += r;
    ag += g;
    ab += b;
    n++;
    final mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
    final mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
    final l = (mx + mn) / 2;
    final d = mx - mn;
    if (d < 1e-6) continue;
    final s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn);
    if (s < 0.35 || l < 0.22 || l > 0.8) continue; // not lively
    double hue;
    if (mx == r) {
      hue = ((g - b) / d) % 6;
    } else if (mx == g) {
      hue = (b - r) / d + 2;
    } else {
      hue = (r - g) / d + 4;
    }
    final k = ((hue * 60) % 360 ~/ 10).clamp(0, buckets - 1);
    // Lively and mid-light counts most.
    final wgt = s * (1 - (l - 0.5).abs() * 1.4);
    weight[k] += wgt;
    rs[k] += r * wgt;
    gs[k] += g * wgt;
    bs[k] += b * wgt;
  }
  if (n == 0) return null;
  var best = -1;
  var top = 0.0; // the best hue's weight with its neighbours
  for (var k = 0; k < buckets; k++) {
    // A hue with its neighbours: a real colour area, not a few stray pixels.
    final around =
        weight[k] + 0.5 * (weight[(k + 1) % buckets] + weight[(k + buckets - 1) % buckets]);
    if (around > top) {
      top = around;
      best = k;
    }
  }
  int to255(double v) => (v * 255).round().clamp(0, 255);
  // Enough lively colour (a real patch of it, not a few pixels) → that hue.
  if (best >= 0 && weight[best] >= n * 0.015) {
    final wsum = weight[best];
    return 0xFF000000 |
        (to255(rs[best] / wsum) << 16) |
        (to255(gs[best] / wsum) << 8) |
        to255(bs[best] / wsum);
  }
  return 0xFF000000 |
      (to255(ar / n) << 16) |
      (to255(ag / n) << 8) |
      to255(ab / n);
}
