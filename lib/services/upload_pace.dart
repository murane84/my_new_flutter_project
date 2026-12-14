import 'dart:async';
import 'dart:math' as math;

import '../utils/prefs_now.dart';

/// How fast this phone's uploads really go, so the upload bar can move with
/// the file instead of guessing.
///
/// The bytes of an upload are handed to the network in one go (the phone
/// buffers them), so "bytes handed over" jumps to the end at once and says
/// nothing about the file actually travelling — the bar used to snap to 90%,
/// sit still, then snap to 100%. Instead the bar follows time against this
/// phone's measured upload speed (learned from each finished upload), easing
/// towards 90% and never stopping; the server's answer carries it the rest.
class UploadPace {
  UploadPace._();

  static const String _key = 'upload_pace_bps_v1';
  static const double _default = 250 * 1024; // a modest mobile link

  static double get _bps =>
      prefsNow?.getDouble(_key) ?? _default;

  /// Drive [report] with an estimated 0..0.90 while [upload] runs, then learn
  /// the real speed from how long it took.
  static Future<T> track<T>(int bytes, void Function(double p) report,
      Future<T> Function() upload) async {
    final started = DateTime.now();
    // Expected seconds, plus a little for the round trip.
    final expected = math.max(0.8, bytes / _bps + 0.4);
    final timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      final t = DateTime.now().difference(started).inMilliseconds / 1000;
      // ~80% at the expected time, easing on towards 90% if it takes longer.
      report(0.90 * (1 - math.exp(-2.3 * t / expected)));
    });
    try {
      final r = await upload();
      _learn(bytes, DateTime.now().difference(started));
      return r;
    } finally {
      timer.cancel();
    }
  }

  static void _learn(int bytes, Duration took) {
    // Small files are mostly round-trip time: they say little about speed.
    if (bytes < 200 * 1024 || took.inMilliseconds < 300) return;
    final seen = (bytes / (took.inMilliseconds / 1000))
        .clamp(30 * 1024, 20 * 1024 * 1024)
        .toDouble();
    final next = _bps * 0.6 + seen * 0.4;
    try {
      prefsNow?.setDouble(_key, next);
    } catch (_) {}
  }
}
