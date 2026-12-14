import 'dart:async';
import 'dart:collection';

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// Start-up work the first Home frames don't need (account syncs, snapshots,
/// reports, small local loads). It never competes with what you tap:
///
/// * Nothing runs until Home has drawn.
/// * A job starts only after a quiet spell — no touch, scroll or key for a
///   while — and only one runs at a time, in an idle moment between frames.
/// * If you tap while a job is running, the job simply finishes alongside
///   what you asked for; it is never stopped half-way.
/// * After each job the quiet spell starts again before the next one.
///
/// Two kinds of jobs:
/// * [soon] — things you can see on Home (status rings, live rooms, push
///   sign-up, a few settings): a short quiet spell of 3 s, and they run
///   within 20 s even if you keep tapping.
/// * later (the default) — background reconciling (account copies, reports,
///   unfinished downloads): a quiet minute, and within 5 minutes at most.
class AfterStart {
  AfterStart._();

  static const Duration _soonQuiet = Duration(seconds: 3);
  static const Duration _soonMax = Duration(seconds: 20);
  static const Duration _laterQuiet = Duration(minutes: 1);
  static const Duration _laterMax = Duration(minutes: 5);

  static final Queue<_Job> _soon = Queue();
  static final Queue<_Job> _later = Queue();
  static bool _watching = false;
  static bool _homeDrawn = false;
  static bool _running = false;
  static DateTime _lastActivity = DateTime.now();
  static DateTime _lastJobEnd = DateTime.now();
  static Timer? _wake;

  /// Home is (re)opening — a fresh start or signing in again: nothing
  /// queued runs until it has drawn, and the quiet spell counts from then.
  static void homeOpening() {
    _watch();
    _homeDrawn = false;
    _wake?.cancel();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _homeDrawn = true;
      _lastActivity = DateTime.now();
      _schedule();
    });
  }

  /// Queue a start-up job. [soon]: visible on Home — see the class notes.
  static void add(FutureOr<void> Function() job, {bool soon = false}) {
    (soon ? _soon : _later).add(_Job(job, DateTime.now()));
    _watch();
    _schedule();
  }

  static void _watch() {
    if (_watching) return;
    _watching = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    HardwareKeyboard.instance.addHandler(_onKey);
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _homeDrawn = true;
      _lastActivity = DateTime.now(); // the quiet spell counts from here
      _schedule();
    });
  }

  static void _onPointer(PointerEvent e) {
    if (e is PointerDownEvent ||
        e is PointerMoveEvent ||
        e is PointerScrollEvent ||
        e is PointerPanZoomUpdateEvent) {
      _lastActivity = DateTime.now();
    }
  }

  static bool _onKey(KeyEvent e) {
    _lastActivity = DateTime.now();
    return false; // never swallow the key
  }

  static void _schedule() {
    _wake?.cancel();
    if (!_homeDrawn || _running) return;
    final soon = _soon.isNotEmpty;
    final head = soon ? _soon.first : (_later.isEmpty ? null : _later.first);
    if (head == null) return;
    final quiet = soon ? _soonQuiet : _laterQuiet;
    final maxWait = soon ? _soonMax : _laterMax;
    final calmFrom =
        _lastActivity.isAfter(_lastJobEnd) ? _lastActivity : _lastJobEnd;
    final readyAt = calmFrom.add(quiet);
    final deadline = head.added.add(maxWait);
    final now = DateTime.now();
    if (!now.isBefore(readyAt) || !now.isBefore(deadline)) {
      _run(soon ? _soon.removeFirst() : _later.removeFirst());
      return;
    }
    // Look again when the quiet spell could be over (a touch in between
    // just moves it on) or the job's deadline arrives, whichever is first.
    final at = readyAt.isBefore(deadline) ? readyAt : deadline;
    _wake = Timer(at.difference(now), _schedule);
  }

  static void _run(_Job job) {
    _running = true;
    // An idle moment between frames — but Flutter holds idle tasks back
    // while anything animates (a spinning record, music playing), so after
    // half a second the job starts right after the next frame instead.
    Future.any<void>([
      SchedulerBinding.instance.scheduleTask<void>(() {}, Priority.idle),
      Future<void>.delayed(const Duration(milliseconds: 500))
          .then((_) => SchedulerBinding.instance.endOfFrame),
    ])
        .then((_) => Future.sync(job.run))
        // A slow network job never holds the rest of the queue for long.
        .timeout(const Duration(seconds: 10), onTimeout: () {})
        .catchError((_) {/* each job fails on its own */})
        .whenComplete(() {
      _running = false;
      _lastJobEnd = DateTime.now();
      _schedule();
    });
  }
}

class _Job {
  _Job(this.run, this.added);
  final FutureOr<void> Function() run;
  final DateTime added;
}
