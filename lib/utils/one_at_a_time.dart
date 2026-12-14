import 'dart:async';

/// Runs a refresh one at a time. Asked again while one is on its way (a
/// burst of live events, each wanting a refresh), the asks share ONE
/// follow-up run after it — never a pile of parallel downloads and repaints.
class OneAtATime {
  Future<void>? _run;
  Future<void>? _follow;

  Future<void> call(Future<void> Function() task) {
    final running = _run;
    if (running != null) {
      return _follow ??= running.catchError((_) {}).then((_) {
        _follow = null;
        return call(task);
      });
    }
    final run = Future<void>.sync(task);
    _run = run;
    run.whenComplete(() {
      if (identical(_run, run)) _run = null;
    }).ignore();
    return run;
  }
}
