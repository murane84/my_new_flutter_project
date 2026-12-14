import 'dart:async';

/// At most [width] jobs at once; the rest wait. Waiting jobs start newest
/// first — when you scroll a chat, the photos now on screen load before the
/// ones you already scrolled past.
class Lanes {
  Lanes(this.width);
  final int width;
  int _busy = 0;
  final List<Completer<void>> _waiting = [];

  Future<T> run<T>(Future<T> Function() job) async {
    if (_busy >= width) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    } else {
      _busy++;
    }
    try {
      return await job();
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeLast().complete(); // the lane passes on directly
      } else {
        _busy--;
      }
    }
  }
}
