import 'package:flutter/material.dart';

/// A number that rolls up to its new value when it goes UP (a new message:
/// 3 → 7), then gives one small pop. Shown at once the first time, and when
/// it goes down (read): nothing counts on a start or a refresh. Less motion:
/// the new value, at once.
class CountUp extends StatefulWidget {
  const CountUp(
      {super.key,
      required this.value,
      required this.text,
      this.who,
      this.pop = true,
      this.duration = const Duration(milliseconds: 400)});

  final int value;

  /// Whose number it is: a different one shows at once, never rolls.
  final Object? who;

  /// How a value reads ("99+" past 99, "200 MB"…).
  final Widget Function(int value) text;
  final bool pop;
  final Duration duration;

  @override
  State<CountUp> createState() => _CountUpState();
}

class _CountUpState extends State<CountUp> with SingleTickerProviderStateMixin {
  AnimationController? _made;
  AnimationController get _c => _made ??=
      AnimationController(vsync: this, duration: widget.duration);
  int _from = 0;

  @override
  void didUpdateWidget(CountUp old) {
    super.didUpdateWidget(old);
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (widget.who != old.who) {
      _made?.stop();
      _made?.value = 1;
    } else if (widget.value > old.value && !still) {
      // From where it stands now (a second message mid-count goes on).
      _from = _shown(old.value);
      _c.forward(from: 0);
    } else if (widget.value != old.value) {
      _made?.stop();
      _made?.value = 1;
    }
  }

  int _shown(int target) {
    final c = _made;
    if (c == null || !c.isAnimating) return target;
    return (_from + (target - _from) * Curves.easeOutCubic.transform(c.value))
        .round();
  }

  @override
  void dispose() {
    _made?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _made;
    if (c == null) return widget.text(widget.value);
    return AnimatedBuilder(
      animation: c,
      builder: (_, _) {
        final t = c.value;
        final v = t >= 1
            ? widget.value
            : (_from + (widget.value - _from) * Curves.easeOutCubic.transform(t))
                .round();
        // The pop: up a hair at the end, and settled.
        final p = !widget.pop || t < 0.6 ? 0.0 : (t - 0.6) / 0.4;
        final s = 1 + 0.18 * (p <= 0.5 ? p * 2 : (1 - p) * 2);
        // Screen readers hear the real number, never the roll.
        return Semantics(
          label: t >= 1 ? null : '${widget.value}',
          excludeSemantics: t < 1,
          child: Transform.scale(scale: s, child: widget.text(v)),
        );
      },
    );
  }
}

/// [text] with its first amount ("200 MB", "5 GB", "32%") counting up from
/// nought once, when it first shows. Text without one shows as it is.
class CountUpText extends StatefulWidget {
  const CountUpText(this.text,
      {super.key, this.style, this.textAlign, this.duration = const Duration(milliseconds: 700)});

  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final Duration duration;

  static final RegExp _amount =
      RegExp(r'(?<![\d.,])(\d{1,6})(?=\s?(MB|GB|KB|%|days?|songs?|siku)\b|%)');

  @override
  State<CountUpText> createState() => _CountUpTextState();
}

class _CountUpTextState extends State<CountUpText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: widget.duration);
  RegExpMatch? _m;

  @override
  void initState() {
    super.initState();
    _m = CountUpText._amount.firstMatch(widget.text);
    if (_m != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
        still ? _c.value = 1 : _c.forward();
      });
    }
  }

  @override
  void didUpdateWidget(CountUpText old) {
    super.didUpdateWidget(old);
    // New words (a language switch, a refreshed figure): its amount is
    // found again — the old one's place in the old words could be past the
    // new words' end — and shown at once, not counted a second time.
    if (widget.text != old.text) {
      _m = CountUpText._amount.firstMatch(widget.text);
      _c.stop();
      _c.value = 1;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = _m;
    if (m == null) {
      return Text(widget.text, style: widget.style, textAlign: widget.textAlign);
    }
    final to = int.parse(m.group(1)!);
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) {
        final v = (to * Curves.easeOutCubic.transform(_c.value)).round();
        // Same width all the way (figure spaces, even digits): the lines
        // never re-wrap as it counts.
        final digits = m.group(1)!.length;
        return Text(
          widget.text.replaceRange(
              m.start, m.end, '$v'.padLeft(digits, '\u2007')),
          style: (widget.style ?? const TextStyle()).copyWith(
              fontFeatures: const [FontFeature.tabularFigures()]),
          textAlign: widget.textAlign,
        );
      },
    );
  }
}
