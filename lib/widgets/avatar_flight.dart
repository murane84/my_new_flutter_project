import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, Ticker;

import '../utils/motion.dart';
import '../utils/popup_shell.dart' show gLastTapDownGlobal;

/// Telegram-style profile entrance: the big profile photo FLIES out of the
/// spot the user tapped (the little avatar in a chat header, a friend row,
/// the profile pill) and grows into place while the page fades in; closing
/// plays it backwards, so the photo shrinks home again.
///
/// Wrap the page's big avatar in this. It follows the enclosing route's own
/// animation, so it works for any route type (popup, bottom sheet, page) and
/// both directions come for free. The start spot is, in order: the rect
/// recorded with [AvatarFlight.from] just before opening, else a small circle
/// at the last tap anywhere in the app. With neither, it simply shows.
class AvatarFlight extends StatefulWidget {
  const AvatarFlight(
      {super.key, required this.child, this.startSize = 40, this.start});

  /// Where it starts (global rect), when the caller knows it exactly.
  final Rect? start;

  final Widget child;

  /// Diameter of the starting circle when only the tap point is known.
  final double startSize;

  static Rect? _pending;

  /// Record [context]'s widget (the small avatar being tapped) as the exact
  /// start of the next flight. Optional — the tap point is used otherwise.
  static void from(BuildContext context) {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize && box.attached) {
      _pending = box.localToGlobal(Offset.zero) & box.size;
    }
  }

  @override
  State<AvatarFlight> createState() => _AvatarFlightState();
}

class _AvatarFlightState extends State<AvatarFlight> {
  Animation<double>? _anim;
  Rect? _src;
  OverlayEntry? _entry;
  OverlayState? _overlay;

  bool get _flying {
    final a = _anim;
    if (a == null || _src == null) return false;
    return a.status == AnimationStatus.forward ||
        a.status == AnimationStatus.reverse;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_anim != null) return;
    // Less motion asked for: it's simply there.
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      AvatarFlight._pending = null;
      return;
    }
    final a = ModalRoute.of(context)?.animation;
    final src = widget.start ??
        AvatarFlight._pending ??
        (gLastTapDownGlobal == null
            ? null
            : Rect.fromCenter(
                center: gLastTapDownGlobal!,
                width: widget.startSize,
                height: widget.startSize));
    AvatarFlight._pending = null;
    if (a == null || src == null) return;
    _overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (_overlay == null) return;
    _anim = a;
    _src = src;
    a.addListener(_tick);
    a.addStatusListener(_status);
    if (_flying) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _show());
    }
  }

  void _show() {
    if (!mounted || _entry != null || !_flying) return;
    _entry = OverlayEntry(builder: _flight);
    _overlay?.insert(_entry!);
  }

  void _hide() {
    _entry?.remove();
    _entry = null;
  }

  void _tick() => _entry?.markNeedsBuild();

  void _status(AnimationStatus s) {
    if (!mounted) return;
    if (s == AnimationStatus.completed || s == AnimationStatus.dismissed) {
      _hide();
    } else {
      _show(); // closing: fly back home
    }
    setState(() {});
  }

  Widget _flight(BuildContext _) {
    final box = context.findRenderObject();
    final a = _anim;
    final src = _src;
    if (box is! RenderBox || !box.attached || !box.hasSize ||
        a == null || src == null) {
      return const SizedBox.shrink();
    }
    final dst = box.localToGlobal(Offset.zero) & box.size;
    // The app's motion curves: arrive on enter, go home on exit.
    final curve =
        a.status == AnimationStatus.reverse ? Motion.exit : Motion.enter;
    final t = curve.transform(a.value.clamp(0.0, 1.0));
    final r = Rect.lerp(src, dst, t)!;
    return Positioned.fromRect(
      rect: r,
      child: IgnorePointer(
        child: FittedBox(
          fit: BoxFit.contain,
          child: SizedBox.fromSize(
              size: box.size, child: _Plain(child: widget.child)),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _anim?.removeListener(_tick);
    _anim?.removeStatusListener(_status);
    _hide();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The real avatar waits invisibly in place while its double is in flight.
    return Opacity(opacity: _flying ? 0 : 1, child: widget.child);
  }
}

/// Shared-element continuity for screens that open INSIDE a panel (not as
/// their own page, so a Hero can't fly): the photo I tapped in a list
/// glides into the header of what opens, then the real header photo takes
/// over. The header marks its photo with [AvatarFlightTarget].
/// (Profiles use the route-driven [AvatarFlight] widget above.)
class PanelFlight {
  PanelFlight._();

  /// The place a flight is landing in right now ([chat], or another page's
  /// own, e.g. 'space'); null when none is.
  static final ValueNotifier<String?> flying = ValueNotifier<String?>(null);

  /// The row / card a flight is going back to (its parts wait hidden, see
  /// [FlightHome]); null when none is.
  static final ValueNotifier<String?> homing = ValueNotifier<String?>(null);

  /// Whose header the flight home ([homing]) left: a chat's, or Our Space's
  /// (whose sections must never fade the chat still open beneath it).
  static String? homingPlace;

  /// How long a flight home takes (the same as the way in).
  static const Duration homeTime = Motion.emphasized;

  /// Bumped as a flight in really takes off (its header was found): the
  /// page under that header starts showing in step with it ([FlightReveal]).
  static final ValueNotifier<int> launched = ValueNotifier<int>(0);

  static const String chat = 'chat';

  // Per place: where its photo (or icon) and name land — reported while a
  // flight is on — and where they were last drawn (a flight home starts
  // there; the header itself is gone by then).
  static final Map<String, Rect> _target = {}, _last = {};
  static final Map<String, String?> _lastTag = {};
  // The header spots themselves, so a flight follows one still moving in.
  static final Map<String, (BuildContext, double?)> _spot = {};

  static Rect? _measure(String key) {
    final s = _spot[key];
    if (s == null || !s.$1.mounted) return null;
    final box = s.$1.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    final o = box.localToGlobal(Offset.zero);
    final sz = s.$2;
    return sz == null
        ? o & box.size
        : Rect.fromCenter(
            center: o + box.size.center(Offset.zero), width: sz, height: sz);
  }
  static final List<OverlayEntry> _entries = [];
  static int _gen = 0; // the latest flight in: an older one never ends it

  /// Where the open chat's header photo / name are drawn (global), for a
  /// page opened from that chat to glide them on (see [AvatarFlight.start]).
  static Rect? get headerFace => _last['$chat/face'];
  static Rect? get headerName => _last['$chat/name'];

  // The page a flight lands on says it has drawn its content ([ready]).
  static final Map<String, bool> _ready = {};
  static final Map<String, Completer<void>> _readyWait = {};

  /// Called by the page under [place]'s header once its first content is on
  /// screen (a chat: its first messages drawn).
  static void ready(String place) {
    _ready[place] = true;
    final w = _readyWait[place];
    if (w != null && !w.isCompleted) w.complete();
  }

  /// Completes once no flight is on its way into [place] (at once if none):
  /// a page holds heavy work (a big list's refresh) until its glide landed.
  static Future<void> landed(String place) {
    if (flying.value != place) return Future.value();
    final done = Completer<void>();
    void check() {
      if (flying.value != place && !done.isCompleted) {
        flying.removeListener(check);
        done.complete();
      }
    }

    flying.addListener(check);
    // Never longer than a flight could take (its wait for the chat to be
    // ready, at most ~0.6 s, and the glide itself).
    Timer(const Duration(milliseconds: 1500), () {
      flying.removeListener(check);
      if (!done.isCompleted) done.complete();
    });
    return done.future;
  }

  static void _hold(
      List<(Rect Function(), Widget, int)> parts, OverlayState overlay) {
    for (final (r, w, i) in parts) {
      final e = OverlayEntry(
        builder: (_) => IgnorePointer(
          child: _Plain(child: _HoldSpot(at: r, isFace: i == 0, child: w)),
        ),
      );
      _entries.add(e);
      overlay.insert(e);
    }
  }

  static void _clear() {
    for (final e in _entries) {
      e.remove();
    }
    _entries.clear();
  }

  static bool _still(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// Fly [face] from [from] (global rect) to wherever [place]'s header
  /// reports — and [name] from [nameFrom] to its name, alongside.
  static Future<void> fly(BuildContext context, Rect from, Widget face,
      {Rect? nameFrom,
      Widget? name,
      String place = chat,
      bool waitReady = false,
      Rect? Function()? fromNow,
      Rect? Function()? nameFromNow}) async {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null || _still(context)) return;
    // Measured before waiting, so no context is used across the gap.
    final ovBox = overlay.context.findRenderObject() as RenderBox?;
    // A row that isn't on screen (scrolled away, a page beside this one):
    // nothing flies in from out of view.
    if (ovBox != null && ovBox.hasSize) {
      final screen = ovBox.localToGlobal(Offset.zero) & ovBox.size;
      if (!screen.overlaps(from)) return;
    }
    _clear();
    final gen = ++_gen;
    homing.value = null;
    _target.remove('$place/face');
    _target.remove('$place/name');
    _ready.remove(place);
    flying.value = place;
    final origin0 = ovBox?.localToGlobal(Offset.zero) ?? Offset.zero;
    // Held where they were tapped while the page gets ready: on screen from
    // the very first frame, so they never vanish and pop back — and kept
    // on their row as the list settles under them (the bar above it changes
    // height as the chat opens, moving the row a little).
    final held = _Held(from.shift(-origin0), nameFrom?.shift(-origin0));
    Rect follow(Rect? Function()? now, Rect last) {
      final r = now?.call();
      return r == null ? last : r.shift(-origin0);
    }

    _hold([
      (() => held.face = follow(fromNow, held.face), face, 0),
      if (nameFrom != null && name != null)
        (() => held.name = follow(nameFromNow, held.name!), name, 1),
    ], overlay);
    // The header is built on the next frame or two: wait for it to report.
    for (var i = 0; i < 4 && _target['$place/face'] == null; i++) {
      await SchedulerBinding.instance.endOfFrame;
    }
    // A chat's first messages take a few heavy frames to lay out: the glide
    // starts once they're drawn (or after a short wait at most), so it never
    // stalls half-way while the page builds under it.
    if (waitReady && gen == _gen && _target['$place/face'] != null) {
      final w = _readyWait[place] ??= Completer<void>();
      if (_ready[place] != true) {
        await w.future.timeout(const Duration(milliseconds: 320),
            onTimeout: () {});
      }
      _readyWait.remove(place);
      // …and the frames have gone quiet (images settling, the list's last
      // layout): two in a row drawn in time, or a quarter second at most.
      final sw = Stopwatch()..start();
      var calm = 0;
      for (var i = 0; i < 16 && calm < 2 && sw.elapsedMilliseconds < 250; i++) {
        final t = sw.elapsedMilliseconds;
        await SchedulerBinding.instance.endOfFrame;
        calm = sw.elapsedMilliseconds - t <= 22 ? calm + 1 : 0;
        if (gen != _gen) return;
      }
    }
    if (gen != _gen) return; // a newer flight took over
    _clear();
    final to = _target['$place/face'];
    final nameTo = _target['$place/name'];
    if (to == null) {
      if (gen == _gen) {
        _clear();
        flying.value = null;
      }
      return;
    }
    final origin = ovBox?.localToGlobal(Offset.zero) ?? Offset.zero;
    // Followed live: a header that slides in as the page opens is met where
    // it is at each moment, not where it was when the flight began.
    Rect live(String k, Rect at) => (_measure(k) ?? at).shift(-origin);
    // From where they were held (their row, as it settled).
    final dO = origin - origin0;
    final legs = <(Rect, Rect Function(), Widget)>[
      (held.face.shift(-dO), () => live('$place/face', to), face),
      if (held.name != null && name != null && nameTo != null)
        (held.name!.shift(-dO), () => live('$place/name', nameTo), name),
    ];
    launched.value++;
    await _run(overlay, legs, Motion.emphasized, Motion.move);
    if (gen == _gen) flying.value = null;
  }

  /// The way back: [place]'s header photo (and name) fly home to the row or
  /// card [rowKey], landing on [faceTo] / [nameTo] (global rects, read at
  /// every step: the list may still be sliding into place).
  static Future<void> flyHome(BuildContext context, String rowKey,
      {required Rect? Function() faceTo,
      required Widget face,
      Rect? Function()? nameTo,
      Widget? name,
      String place = chat,
      String? tag}) async {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final f0 = _last['$place/face'];
    if (overlay == null || f0 == null || _still(context)) return;
    // The header last drawn there was another page's: nothing to bring home.
    if (tag != null && _lastTag['$place/face'] != tag) return;
    final ovBox = overlay.context.findRenderObject() as RenderBox?;
    final origin = ovBox?.localToGlobal(Offset.zero) ?? Offset.zero;
    final land = faceTo();
    // Gone, or off screen (scrolled away): no flight out of view.
    final screen = Offset.zero & (ovBox?.size ?? Size.zero);
    if (land == null || (ovBox != null && !screen.overlaps(land.shift(-origin)))) {
      return;
    }
    final nameLand = nameTo?.call();
    _clear();
    // The name only if it was this page's too (Our Diary's header has none).
    final n0 = _lastTag['$place/name'] == _lastTag['$place/face']
        ? _last['$place/name']
        : null;
    final legs = <(Rect, Rect Function(), Widget)>[
      (f0.shift(-origin), () => (faceTo() ?? land).shift(-origin), face),
      if (n0 != null && nameTo != null && nameLand != null && name != null)
        (n0.shift(-origin), () => (nameTo() ?? nameLand).shift(-origin), name),
    ];
    homingPlace = place;
    homing.value = rowKey;
    // The way in, played back: as long, the same ease ([FlightReveal] fades
    // the page away in step).
    await _run(overlay, legs, homeTime, Motion.move);
    if (homing.value == rowKey) homing.value = null;
  }

  static Future<void> _run(OverlayState overlay,
      List<(Rect, Rect Function(), Widget)> legs, Duration d, Curve curve) {
    final done = Completer<void>();
    // Never left waiting: a page closed mid-flight takes its doubles away
    // without their end, and the real photo / name must still come back.
    Timer(d + const Duration(milliseconds: 200), () {
      if (!done.isCompleted) done.complete();
    });
    for (final (i, (a, b, w)) in legs.indexed) {
      late final OverlayEntry entry;
      entry = OverlayEntry(
        builder: (_) => IgnorePointer(
          child: _Plain(child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: d,
            curve: curve,
            onEnd: () {
              entry.remove();
              _entries.remove(entry);
              if (i == 0 && !done.isCompleted) done.complete();
            },
            builder: (_, v, child) {
              final end = b();
              final r = Rect.lerp(a, end, v)!;
              if (i == 0) {
                return Stack(children: [
                  Positioned.fromRect(rect: r, child: FittedBox(child: child)),
                ]);
              }
              // A name: drawn in its landing spot's own size and eased from
              // the size it had where it started (15 → 16 px…), laid out as
              // wide as the spot allows and ending in "…" past it — never
              // squeezed down to fit (that read as it shrinking away).
              final s = end.height <= 0 ? 1.0 : r.height / end.height;
              final lw = s <= 0 ? r.width : r.width / s;
              return Stack(children: [
                Positioned.fromRect(
                  rect: r,
                  child: OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth: 0,
                    maxWidth: lw,
                    minHeight: 0,
                    maxHeight: end.height,
                    child: Transform.scale(
                      scale: s,
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                        width: lw,
                        height: end.height,
                        child: Align(
                            alignment: Alignment.centerLeft, child: child),
                      ),
                    ),
                  ),
                ),
              ]);
            },
            child: w,
          )),
        ),
      );
      _entries.add(entry);
      overlay.insert(entry);
    }
    return done.future;
  }
}

/// Marks the header photo (or icon) a flight lands on: reports where it is,
/// and stays hidden until the flying double arrives. [faceSize]: the photo
/// centred in a bigger slot; null: the widget's own box.
class AvatarFlightTarget extends StatelessWidget {
  const AvatarFlightTarget(
      {super.key,
      required this.child,
      this.place = PanelFlight.chat,
      this.faceSize = 34,
      this.tag});
  final Widget child;
  final String place;
  final double? faceSize;

  /// Which page's header this is (see [PanelFlight.flyHome]).
  final String? tag;

  @override
  Widget build(BuildContext context) => _FlightSpot(
      place: place, part: 'face', size: faceSize, tag: tag, child: child);
}

/// The same for the header's name.
class NameFlightTarget extends StatelessWidget {
  const NameFlightTarget(
      {super.key,
      required this.child,
      this.place = PanelFlight.chat,
      this.tag});
  final Widget child;
  final String place;
  final String? tag;

  @override
  Widget build(BuildContext context) =>
      _FlightSpot(place: place, part: 'name', tag: tag, child: child);
}

class _FlightSpot extends StatelessWidget {
  const _FlightSpot(
      {required this.place,
      required this.part,
      required this.child,
      this.size,
      this.tag});
  final String place, part;
  final String? tag;
  final double? size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: PanelFlight.flying,
      child: child,
      builder: (context, f, child) {
        final on = f == place;
        PanelFlight._spot['$place/$part'] = (context, size);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!context.mounted) return;
          final box = context.findRenderObject() as RenderBox?;
          if (box == null || !box.hasSize || !box.attached) return;
          final o = box.localToGlobal(Offset.zero);
          final sz = size;
          final r = sz == null
              ? o & box.size
              : Rect.fromCenter(
                  center: o + box.size.center(Offset.zero),
                  width: sz,
                  height: sz);
          PanelFlight._last['$place/$part'] = r;
          PanelFlight._lastTag['$place/$part'] = tag;
          if (on) PanelFlight._target['$place/$part'] = r;
        });
        return Opacity(opacity: on ? 0 : 1, child: child);
      },
    );
  }
}

/// A list row's photo or name: hidden while the header's double flies home
/// to it ([PanelFlight.flyHome] with the same [rowKey]).
class FlightHome extends StatelessWidget {
  const FlightHome({super.key, required this.rowKey, required this.child});
  final String rowKey;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String?>(
        valueListenable: PanelFlight.homing,
        child: child,
        builder: (context, k, child) =>
            Opacity(opacity: k == rowKey ? 0 : 1, child: child),
      );
}

/// A double flies in the app's top layer, above any page — where text has
/// no page style to inherit and Flutter's fallback draws it in another font
/// with a yellow double underline (a flying name showed exactly that). This
/// gives it the page's own text style, as the real name has.
class _Plain extends StatelessWidget {
  const _Plain({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Material(type: MaterialType.transparency, child: child);
}

/// The page under a header a photo is flying into (a chat's messages, its
/// header's buttons): held back while the photo and name are on their way,
/// then shown in step with them — fading (and rising [rise] px) in over the
/// flight's second part, so it is fully there as they land. When they fly
/// home it fades away over the first part. [awaitHome]: the page they fly
/// home TO (the chat list): hidden as it comes back, then fading in over the
/// flight home's second part, so they land on it as it settles. No flight
/// (less motion, a chat opened from elsewhere): simply there.
class FlightReveal extends StatefulWidget {
  const FlightReveal(
      {super.key,
      required this.child,
      this.place = PanelFlight.chat,
      this.enabled = true,
      this.awaitHome = false,
      this.rise = 12});
  final Widget child;
  final String place;

  /// false: not a page a flight lands on (the list the photo leaves keeps
  /// its own fade-out).
  final bool enabled;
  final bool awaitHome;
  final double rise;

  @override
  State<FlightReveal> createState() => _FlightRevealState();
}

class _FlightRevealState extends State<FlightReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this,
      value: (widget.enabled && PanelFlight.flying.value == widget.place) ||
              widget.awaitHome
          ? 0
          : 1);
  int _seen = PanelFlight.launched.value;
  bool _waitHome = false;
  Timer? _noFlight;
  // Mostly unseen (still coming, or going): taps pass it by — never a tap
  // on a row or a button that can't be seen yet.
  late bool _blocked = _c.value < 0.6;

  void _onValue() {
    final b = _c.value < 0.6;
    if (b != _blocked && mounted) setState(() => _blocked = b);
  }

  // From a third of the way in to just after the landing.
  static const Curve _inStep = Interval(0.3, 1, curve: Curves.easeOutCubic);
  // Leaving: gone over the first part of the flight home.
  static const Curve _outStep = Interval(0, 0.6, curve: Curves.easeInCubic);
  // Coming back under a flight home: from a third of the way to the landing.
  static const Curve _backStep = Interval(0.3, 1, curve: Curves.easeOutCubic);

  @override
  void initState() {
    super.initState();
    PanelFlight.flying.addListener(_onFlying);
    PanelFlight.launched.addListener(_onLaunch);
    PanelFlight.homing.addListener(_onHoming);
    _c.addListener(_onValue);
    if (widget.awaitHome) _armHome();
  }

  /// Wait for the flight home; if none comes (the row is off screen, less
  /// motion), show at once.
  void _armHome() {
    _waitHome = true;
    _noFlight?.cancel();
    _noFlight = Timer(const Duration(milliseconds: 150), () {
      if (!mounted || !_waitHome) return;
      _waitHome = false;
      _c.animateTo(1, duration: Motion.quick, curve: Curves.easeOutCubic);
    });
  }

  void _onHoming() {
    if (!mounted ||
        PanelFlight.homing.value == null ||
        PanelFlight.homingPlace != widget.place) {
      return;
    }
    if (_waitHome) {
      _waitHome = false;
      _noFlight?.cancel();
      _c.value = 0;
      _c.animateTo(1, duration: PanelFlight.homeTime, curve: _backStep);
      return;
    }
    if (!widget.enabled || _c.value <= 0) return;
    _c.animateBack(0, duration: PanelFlight.homeTime, curve: _outStep);
  }

  void _onFlying() {
    if (!mounted || !widget.enabled) return;
    if (PanelFlight.flying.value == widget.place) {
      // Another chat opened while this one shows (computers): it gives way.
      _c.value = 0;
    } else if (_c.value < 1 && !_c.isAnimating) {
      // The flight never took off (no header found): show it now.
      _c.animateTo(1, duration: Motion.quick, curve: Curves.easeOutCubic);
    }
  }

  @override
  void didUpdateWidget(FlightReveal old) {
    super.didUpdateWidget(old);
    // One spot that changes role (the header row: a chat's, then the
    // list's): it takes on the new role's start.
    if (widget.awaitHome && !old.awaitHome) {
      _c.value = 0;
      _armHome();
      return;
    }
    if (widget.enabled &&
        !old.enabled &&
        PanelFlight.flying.value == widget.place) {
      _c.value = 0; // a chat opening: wait for its photo to take off
      return;
    }
    // Built again as the page that's showing (a page on its way out is
    // never rebuilt): if nothing is flying, it must be in full view.
    if (!_waitHome &&
        _c.value < 1 &&
        !_c.isAnimating &&
        PanelFlight.flying.value != widget.place &&
        PanelFlight.homing.value == null) {
      _c.value = 1;
    }
  }

  void _onLaunch() {
    if (!mounted || !widget.enabled || PanelFlight.launched.value == _seen) {
      return;
    }
    _seen = PanelFlight.launched.value;
    if (PanelFlight.flying.value != widget.place || _c.value >= 1) return;
    _c.value = 0;
    _c.animateTo(1,
        duration: Motion.emphasized + const Duration(milliseconds: 60),
        curve: _inStep);
  }

  @override
  void dispose() {
    _noFlight?.cancel();
    PanelFlight.flying.removeListener(_onFlying);
    PanelFlight.launched.removeListener(_onLaunch);
    PanelFlight.homing.removeListener(_onHoming);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        // Fades without building anything again; nothing is painted at all
        // while hidden, and at full view it costs nothing.
        opacity: _c,
        child: IgnorePointer(
          ignoring: _blocked,
          child: widget.rise == 0
            ? widget.child
            : AnimatedBuilder(
                animation: _c,
                child: widget.child,
                // The same widgets all the way (never rebuilt inside).
                builder: (_, child) => Transform.translate(
                    offset: Offset(0, (1 - _c.value) * widget.rise),
                    child: child),
              ),
        ),
      );
}

/// Where a held photo and name are now (see [PanelFlight.fly]).
class _Held {
  _Held(this.face, this.name);
  Rect face;
  Rect? name;
}

/// A photo or name held on its row while the chat gets ready: placed anew
/// on every frame, following the row.
class _HoldSpot extends StatefulWidget {
  const _HoldSpot(
      {required this.at, required this.isFace, required this.child});
  final Rect Function() at;
  final bool isFace;
  final Widget child;

  @override
  State<_HoldSpot> createState() => _HoldSpotState();
}

class _HoldSpotState extends State<_HoldSpot>
    with SingleTickerProviderStateMixin {
  late final Ticker _t = createTicker((_) => setState(() {}))..start();

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        Positioned.fromRect(
          rect: widget.at(),
          child: widget.isFace
              ? FittedBox(child: widget.child)
              : Align(alignment: Alignment.centerLeft, child: widget.child),
        ),
      ]);
}
