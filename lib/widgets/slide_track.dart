import 'package:flutter/material.dart';

import '../utils/readable.dart' show readableOn;
import '../utils/motion.dart';
import '../utils/depth.dart';
import 'liquid_morph.dart';
import 'section_switch.dart';
import '../services/haptics.dart';

/// Aluta's ONE "pick one of these" control: a sunken track with a raised,
/// lit key that moves to the chosen segment like a drop of water
/// (it stretches, drains into it and settles — LiquidMorph).
/// Used by Circle's All · Status · Listening · Circle, Glow's categories and
/// search's kinds — so every such row looks and moves exactly alike.
///
/// The top-level Harmony · Circle · Glow pills stay separate floating pills
/// (they move between whole areas, their lit state flowing the same way —
/// LiquidPillRow); this track is always the level below.
class SlideTrack extends StatelessWidget {
  const SlideTrack({
    super.key,
    required this.count,
    required this.selected,
    required this.segment,
    this.fold = false,
    this.height = 38,
    this.landingTick = false,
  });

  /// Tick as the water lands (rows that only switch content in place). Rows
  /// whose tap also turns the page (Circle, Glow) keep their tick on the
  /// tap, in time with the page's own beat.
  final bool landingTick;

  final int count;
  final int selected;

  /// Builds segment [i]. [labelled]: there's room for its label (with
  /// [fold], only the chosen one gets it on a narrow track). [onKey]: the
  /// readable colour on the lit key.
  final Widget Function(BuildContext context, int i, bool selected,
      bool labelled, Color onKey) segment;

  /// Narrow track → the chosen segment opens to icon + label, the others
  /// fold to icons; all still fit, no sideways scroll.
  final bool fold;
  final double height;

  /// Below this a segment can't hold icon + label.
  static const double labelWidth = 74;

  /// The text / icon colour on the lit key.
  static Color onKey(ColorScheme scheme) => readableOn(scheme.primary);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final thumbTop = Color.lerp(scheme.primary, Colors.white, 0.22)!;
    final thumbBot = Color.lerp(scheme.primary, Colors.black, 0.22)!;
    final on = onKey(scheme);
    final sel = selected.clamp(0, count - 1);
    return LayoutBuilder(builder: (context, cons) {
      final w = cons.maxWidth;
      final even = w / count;
      final folded = fold && even < labelWidth;
      // Segment widths: even, or (folded) the chosen one wider.
      final weights = [
        for (var i = 0; i < count; i++) folded ? (i == sel ? 7.0 : 3.0) : 1.0
      ];
      final total = weights.fold<double>(0, (a, b) => a + b);
      final widths = [for (final f in weights) w * f / total];
      var left = 0.0;
      for (var i = 0; i < sel; i++) {
        left += widths[i];
      }
      // A swipe already brought the page with its key lit (SectionSwipePath):
      // the key is simply there — replaying the water from the old choice
      // went forward, back and forward again.
      final skip = SectionSwitch.skipUntil;
      final instant = skip != null && DateTime.now().isBefore(skip);
      final dur = instant ? Duration.zero : Motion.emphasized;
      // The segments: [wet] = the look on the lit key (for every segment —
      // it only shows through the water), else the resting look, the chosen
      // one included (the water covers it).
      // While the widths glide to a new panel size their sum can briefly
      // exceed it (the panel shrank first): clip, never overflow.
      Widget row(bool wet) => SlideTrackLook(
          kind: wet ? SlideTrackLookKind.wet : SlideTrackLookKind.dry,
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              minWidth: 0,
              maxWidth: double.infinity,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 0; i < count; i++)
                  AnimatedContainer(
                    duration: dur,
                    curve: Curves.easeOutCubic,
                    width: widths[i],
                    height: height,
                    // (a Builder: the segment reads its look from SlideTrackLook)
                    child: Builder(
                        builder: (ctx) => segment(ctx, i, i == sel,
                            folded ? i == sel : even >= labelWidth, on)),
                  ),
              ]),
            ),
          ));
      return SizedBox(
        height: height,
        child: DecoratedBox(
          // The sunken track: darker at the top (an inset shadow).
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(height / 2),
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: isDark
                  ? [
                      Color.lerp(scheme.surface, Colors.black, 0.45)!,
                      scheme.surfaceContainerHigh,
                    ]
                  : [
                      Color.lerp(
                          scheme.surfaceContainerHighest, Colors.black, 0.10)!,
                      scheme.surfaceContainerHighest,
                    ],
            ),
            border:
                Border.all(color: scheme.outlineVariant.withValues(alpha: 0.45)),
          ),
          // The raised, lit key — moves like a drop of water to the new
          // choice (stretches, drains into it, settles: LiquidMorph).
          child: LiquidMorph(
            selectedIndex: sel,
            instant: instant,
            onLanded: landingTick ? Haptics.tab : null,
            target: Rect.fromLTWH(left + 3, 3, widths[sel] - 6, height - 6),
            paintBehind: (canvas, drop, head) {
              final b = drop.getBounds();
              canvas.drawPath(
                  drop.shift(const Offset(0, 3)),
                  Paint()
                    ..color = scheme.primary.withValues(alpha: 0.45)
                    ..maskFilter =
                        const MaskFilter.blur(BlurStyle.normal, Depth.sm / 2));
              canvas.drawPath(
                  drop.shift(const Offset(0, 1)),
                  Paint()
                    ..color = Colors.black.withValues(alpha: 0.30)
                    ..maskFilter =
                        const MaskFilter.blur(BlurStyle.normal, Depth.xs / 2));
              canvas.drawPath(
                  drop,
                  Paint()
                    ..shader = LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [thumbTop, scheme.primary, thumbBot],
                      stops: const [0.0, 0.55, 1.0],
                    ).createShader(
                        Rect.fromLTRB(b.left, head.top, b.right, head.bottom)));
              // A soft sheen on the water's upper half — it travels with
              // the strand too, so the whole drop reads as one glassy body.
              canvas.save();
              canvas.clipPath(drop);
              canvas.drawRect(
                  Rect.fromLTRB(b.left, head.top, b.right,
                      head.top + head.height * 0.5),
                  Paint()
                    ..shader = LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.white.withValues(alpha: 0.30),
                        Colors.white.withValues(alpha: 0.0),
                      ],
                    ).createShader(Rect.fromLTRB(b.left, head.top, b.right,
                        head.top + head.height * 0.5)));
              canvas.restore();
            },
            // The labels' "on the key" look, shown only where the water is:
            // text lights up as the water reaches it, dims as it drains.
            wet: IgnorePointer(
                child: ExcludeFocus(child: ExcludeSemantics(child: row(true)))),
            // Dry: every label in its resting look (the lit one is drawn
            // by [wet] on the water).
            child: row(false),
          ),
        ),
      );
    });
  }
}

enum SlideTrackLookKind { dry, wet }

/// Which look a [SlideTrack] segment wears where it's drawn: the track draws
/// its row twice — DRY (every label resting, taps live) and WET (every label
/// in the lit look, shown only through the water) — so a label lights up
/// exactly as the water reaches it. A segment's own logic still uses its
/// real `selected`; only its colours ask [lit].
class SlideTrackLook extends InheritedWidget {
  const SlideTrackLook({super.key, required this.kind, required super.child});
  final SlideTrackLookKind kind;

  /// Whether a segment shows the lit (on-the-key) look here. Outside a
  /// track's rows (no look given): just [selected].
  static bool lit(BuildContext context, bool selected) =>
      switch (context
          .dependOnInheritedWidgetOfExactType<SlideTrackLook>()
          ?.kind) {
        SlideTrackLookKind.wet => true,
        SlideTrackLookKind.dry => false,
        null => selected,
      };

  @override
  bool updateShouldNotify(SlideTrackLook old) => old.kind != kind;
}

/// The standard inside of a [SlideTrack] segment: icon (+ label), tap.
class SlideTrackSegment extends StatelessWidget {
  const SlideTrackSegment({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.labelled,
    required this.onKey,
    required this.onTap,
    this.tooltip,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool labelled;
  final Color onKey;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lit = SlideTrackLook.lit(context, selected);
    final fg = lit ? onKey : scheme.onSurfaceVariant;
    return Tooltip(
      message: tooltip ?? (labelled ? '' : label),
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        excludeSemantics: true,
        // InkWell (no ripple — the water is the feedback) so the track
        // works from the keyboard and shows a hand cursor on the web.
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          hoverColor: scheme.primary.withValues(alpha: 0.06),
          focusColor: scheme.primary.withValues(alpha: 0.16),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedScale(
                  duration: Motion.standard,
                  curve: Curves.easeOutBack,
                  // By the choice, not the layer: the lit copy (on the
                  // water) and the plain one under it stay the same size.
                  scale: selected ? 1.12 : 1,
                  child: Icon(icon, size: 15, color: fg),
                ),
                if (labelled) ...[
                  const SizedBox(width: 5),
                  Flexible(
                    child: AnimatedDefaultTextStyle(
                      duration: Motion.quick,
                      style: TextStyle(
                          fontSize: 12,
                          // One weight lit or not: the lit label is drawn
                          // over the plain one and must line up with it.
                          fontWeight: FontWeight.w700,
                          color: fg),
                      child: Text(label,
                          maxLines: 1,
                          overflow: TextOverflow.fade,
                          softWrap: false),
                    ),
                  ),
                ],
              ],
            ),
          ),
          ),
        ),
      ),
    );
  }
}
