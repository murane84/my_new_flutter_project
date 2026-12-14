import 'dart:async';

/// Lets the screen draw in the middle of a long run of work.
///
/// Opening locked messages (key exchange, signatures, message keys) runs on
/// the thread that draws the screen, and the crypto in Dart never pauses by
/// itself: a batch of 100 messages after reconnecting ran as one block and
/// the screen froze until it was done. Call [breathe] between items: once
/// about [budgetMs] of work has passed, it steps aside for one turn of the
/// event loop, so a waiting frame (and taps) go first; then work continues.
/// The work itself, and its order, are unchanged.
class Breather {
  Breather({this.budgetMs = 6});
  final int budgetMs;
  final Stopwatch _sw = Stopwatch()..start();

  Future<void> breathe() async {
    if (_sw.elapsedMilliseconds < budgetMs) return;
    await Future<void>.delayed(Duration.zero);
    _sw
      ..reset()
      ..start();
  }
}
