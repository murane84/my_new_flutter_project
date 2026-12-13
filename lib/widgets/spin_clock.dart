import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// One shared, gentle clock for Ozily's little always-turning things: the
/// record rings round a friend who's listening, a spinning cover, the record
/// in the header during Listen Together, the "typing" record in a chat.
///
/// Each used to run its own animation at the screen's full rate (60–120
/// frames a second, for as long as it was shown). Slow turns don't need
/// that: this one clock ticks 30 times a second, only while something on
/// screen is turning, and stops while Ozily is in the background. All of
/// them move on the same tick, so the phone draws them together.
class SpinClock {
  SpinClock._();

  static final _Shared _clock = _Shared(const Duration(milliseconds: 33));

  /// Milliseconds on the clock; listeners repaint on each step (~30 a second).
  static ValueNotifier<int> get ms => _clock.ms;

  /// Something on screen started turning.
  static void join() => _clock.join();

  /// Something stopped turning (off screen, closed, or paused).
  static void leave() => _clock.leave();

  /// How far round (0..1) something turning once per [period] is now.
  static double turns(Duration period) {
    final p = period.inMilliseconds;
    return p <= 0 ? 0 : (_clock.elapsed % p) / p;
  }
}

/// The same idea once a second, for things that only creep (a song's
/// progress line under a listening friend's card): one timer for all of
/// them, only while one shows, never in the background.
class SecondClock {
  SecondClock._();

  static final _Shared _clock = _Shared(const Duration(seconds: 1));

  static ValueNotifier<int> get ms => _clock.ms;
  static void join() => _clock.join();
  static void leave() => _clock.leave();
}

class _Shared {
  _Shared(this.step);

  final Duration step;
  final ValueNotifier<int> ms = ValueNotifier<int>(0);
  final Stopwatch _sw = Stopwatch();
  Timer? _timer;
  int _users = 0;
  bool _awake = true;
  AppLifecycleListener? _life;

  int get elapsed => _sw.elapsedMilliseconds;

  void join() {
    _users++;
    _life ??= AppLifecycleListener(onStateChange: (s) {
      _awake = s == AppLifecycleState.resumed;
      _sync();
    });
    _sync();
  }

  void leave() {
    if (_users > 0) _users--;
    _sync();
  }

  void _sync() {
    final run = _users > 0 && _awake;
    if (run && _timer == null) {
      _sw.start();
      _timer = Timer.periodic(step, (_) => ms.value = _sw.elapsedMilliseconds);
    } else if (!run && _timer != null) {
      _timer!.cancel();
      _timer = null;
      _sw.stop(); // a pause keeps each thing where it was
    }
  }
}

/// Keeps a widget on its shared clock only while it should move: [running], its
/// route showing (TickerMode) and the phone not asking for less motion.
mixin _OnClock<T extends StatefulWidget> on State<T> {
  bool _on = false;

  bool get running;

  /// Which shared clock (SpinClock by default).
  bool get slow => false;

  bool get onClock => _on;

  void _join() => slow ? SecondClock.join() : SpinClock.join();
  void _leave() => slow ? SecondClock.leave() : SpinClock.leave();

  void _resync() {
    final want = running &&
        TickerMode.valuesOf(context).enabled &&
        !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    if (want == _on) return;
    _on = want;
    want ? _join() : _leave();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resync();
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _resync();
  }

  @override
  void dispose() {
    if (_on) _leave();
    _on = false;
    super.dispose();
  }
}

/// [child] turning once per [period] on the shared clock, in its own layer
/// (only it repaints). Stopped, it rests where it was.
class ClockSpin extends StatefulWidget {
  const ClockSpin({
    super.key,
    required this.period,
    required this.child,
    this.spinning = true,
  });

  final Duration period;
  final Widget child;
  final bool spinning;

  @override
  State<ClockSpin> createState() => _ClockSpinState();
}

class _ClockSpinState extends State<ClockSpin> with _OnClock<ClockSpin> {
  @override
  bool get running => widget.spinning;

  Widget _at(Widget? child) => Transform.rotate(
      angle: SpinClock.turns(widget.period) * 2 * math.pi, child: child);

  @override
  Widget build(BuildContext context) {
    if (!onClock) return _at(widget.child);
    return RepaintBoundary(
      child: ValueListenableBuilder<int>(
        valueListenable: SpinClock.ms,
        child: widget.child,
        builder: (_, _, child) => _at(child),
      ),
    );
  }
}

/// Builds on every step of the shared clock while [running] (for painters
/// that move more than a rotation). [builder] gets the clock's milliseconds.
class ClockBuilder extends StatefulWidget {
  const ClockBuilder({super.key, required this.builder, this.running = true});

  final Widget Function(BuildContext context, int ms) builder;
  final bool running;

  @override
  State<ClockBuilder> createState() => _ClockBuilderState();
}

class _ClockBuilderState extends State<ClockBuilder>
    with _OnClock<ClockBuilder> {
  @override
  bool get running => widget.running;

  @override
  Widget build(BuildContext context) {
    if (!onClock) return widget.builder(context, SpinClock.ms.value);
    return RepaintBoundary(
      child: ValueListenableBuilder<int>(
        valueListenable: SpinClock.ms,
        builder: (context, ms, _) => widget.builder(context, ms),
      ),
    );
  }
}

/// Something painted afresh on every step of [SecondClock] while [running]
/// (repaint only: nothing is rebuilt, in its own small layer).
class SecondPaint extends StatefulWidget {
  const SecondPaint({
    super.key,
    required this.painter,
    this.running = true,
    this.size = Size.zero,
  });

  /// Painted with the shared second clock as its repaint signal.
  final CustomPainter Function(Listenable repaint) painter;
  final bool running;
  final Size size;

  @override
  State<SecondPaint> createState() => _SecondPaintState();
}

class _SecondPaintState extends State<SecondPaint> with _OnClock<SecondPaint> {
  @override
  bool get running => widget.running;

  @override
  bool get slow => true;

  static final Listenable _never = ValueNotifier<int>(0);

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
          size: widget.size,
          painter: widget.painter(onClock ? SecondClock.ms : _never),
        ),
      );
}
