import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../utils/prefs_now.dart';

/// Lighter Ozily on phones that struggle.
///
/// Ozily watches how long its own frames take for a while after it opens
/// (Flutter's frame timings — nothing leaves the phone). When too many miss
/// the phone's frame budget, [light] turns on and is remembered for the next
/// start: the shared clock steps half as often, the splash keeps to its
/// quick opening (unless one was chosen on purpose) and its field is
/// thinner. A later start that runs smoothly turns it back off.
class PerfMode {
  PerfMode._();

  static const _k = 'perf_light_v1';

  /// The remembered choice, readable before [start] (the splash).
  static bool get savedLight => prefsNow?.getBool(_k) ?? false;

  /// On while this phone needs the lighter Ozily.
  static final ValueNotifier<bool> light = ValueNotifier<bool>(false);

  static bool _watching = false;

  /// Reads the remembered choice (call once prefs are warm) and starts
  /// measuring this run.
  static void start() {
    light.value = prefsNow?.getBool(_k) ?? false;
    // Debug builds are slow by nature: measuring them would wrongly turn
    // the lighter Ozily on.
    if (_watching || kIsWeb || kDebugMode) return;
    _watching = true;
    var seen = 0, slow = 0, skip = 120; // skip the opening's own frames
    late final TimingsCallback cb;
    cb = (List<FrameTiming> ts) {
      for (final t in ts) {
        if (skip > 0) {
          skip--;
          continue;
        }
        seen++;
        // A frame that took over 25 ms to build or to draw: missed 60 Hz
        // with room to spare.
        if (t.buildDuration.inMicroseconds > 25000 ||
            t.rasterDuration.inMicroseconds > 25000) {
          slow++;
        }
      }
      if (seen < 400) return;
      SchedulerBinding.instance.removeTimingsCallback(cb);
      final share = slow / seen;
      bool? next;
      if (share > 0.25) next = true; // more than 1 frame in 4 late
      if (share < 0.06) next = false; // smooth: the full Ozily again
      if (next != null && next != light.value) {
        light.value = next;
        prefsNow?.setBool(_k, next);
      }
    };
    SchedulerBinding.instance.addTimingsCallback(cb);
  }
}
