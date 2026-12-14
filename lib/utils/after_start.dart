import 'dart:async';
import 'dart:collection';

import 'package:flutter/scheduler.dart';

/// Start-up work the first Home frames don't need (account syncs, snapshots,
/// reports, little local loads). Instead of all of it starting in the same
/// frame as Home — which is what made the first seconds after opening stutter
/// — it waits until Home has drawn and settled, then runs ONE job at a time,
/// each in an idle moment between frames.
///
/// Jobs added after the queue has opened simply run at the next idle moment.
class AfterStart {
  AfterStart._();

  /// How long after the first frame the queue opens.
  static const Duration settle = Duration(milliseconds: 1500);

  static final Queue<FutureOr<void> Function()> _jobs = Queue();
  static bool _armed = false;
  static bool _open = false;
  static bool _running = false;

  static void add(FutureOr<void> Function() job) {
    _jobs.add(job);
    if (_open) {
      _pump();
      return;
    }
    if (_armed) return;
    _armed = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      Timer(settle, () {
        _open = true;
        _pump();
      });
    });
  }

  static void _pump() {
    if (_running || _jobs.isEmpty) return;
    _running = true;
    final job = _jobs.removeFirst();
    // Wait for an idle moment between frames, then start the job; the next
    // one waits until this one is done.
    SchedulerBinding.instance
        .scheduleTask<void>(() {}, Priority.idle)
        .then((_) => Future.sync(job))
        // A slow network job never holds the rest of the queue for long.
        .timeout(const Duration(seconds: 3), onTimeout: () {})
        .catchError((_) {/* each job fails on its own */})
        .whenComplete(() {
      _running = false;
      _pump();
    });
  }
}
