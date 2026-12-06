import 'package:flutter/material.dart';

import '../utils/depth.dart';
import '../utils/radii.dart';
import '../utils/readable.dart' show readableOn;
import '../services/haptics.dart';
import 'liquid_morph.dart';

/// One option of a [LiquidChoice].
class LiquidChoiceItem {
  const LiquidChoiceItem(this.label, {this.icon, this.tooltip, this.badge});
  final String label;
  final IconData? icon;
  final String? tooltip;

  /// A small count on the label's corner (e.g. songs waiting); null = none.
  final String? badge;
}

enum LiquidChoiceLook {
  /// The lit option is filled with [LiquidChoice.color]; its label turns
  /// readable on it (white on most colours).
  solid,

  /// The lit option is a soft tint of the colour with a rim; its label
  /// takes the colour.
  tint,
}

/// A small "pick one of these" row whose lit option moves like a drop of
/// water ([LiquidMorph]) — the same motion as [SlideTrack] and the home
/// layer pills, for the rows that keep their own look: separate pills
/// (GIFs · Stickers), two-way switches inside a sheet, a footer of tabs.
///
/// Drawn in three layers, all the same layout: each option's resting
/// background (if any), then the water, then the labels — resting, and lit
/// only where the water is (they light up as it reaches them).
class LiquidChoice extends StatefulWidget {
  const LiquidChoice({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    required this.color,
    this.look = LiquidChoiceLook.solid,
    this.expand = false,
    this.gap = 6,
    this.height = 40,
    this.padding = const EdgeInsets.symmetric(horizontal: 14),
    this.idleFill,
    this.idleBorder,
    this.idleInk,
    this.iconSize = 16,
    this.fontSize = 12.5,
  });

  final List<LiquidChoiceItem> items;
  final int selected;
  final ValueChanged<int> onSelected;
  final Color color;
  final LiquidChoiceLook look;

  /// Equal widths across the row (else each sized to its label).
  final bool expand;
  final double gap;
  final double height;
  final EdgeInsets padding;

  /// Each option's own resting background / rim (separate pills); none for
  /// options that sit in a shared track.
  final Color? idleFill;
  final Color? idleBorder;

  /// Resting label colour (default: onSurfaceVariant).
  final Color? idleInk;
  final double iconSize;
  final double fontSize;

  @override
  State<LiquidChoice> createState() => _LiquidChoiceState();
}

class _LiquidChoiceState extends State<LiquidChoice> {
  late List<GlobalKey> _keys = _make(widget.items.length);
  Rect? _target;

  static List<GlobalKey> _make(int n) => [for (var i = 0; i < n; i++) GlobalKey()];

  @override
  void didUpdateWidget(covariant LiquidChoice old) {
    super.didUpdateWidget(old);
    if (old.items.length != widget.items.length) {
      _keys = _make(widget.items.length);
    }
  }

  void _measure() {
    if (!mounted) return;
    final i = widget.selected;
    Rect? r;
    if (i >= 0 && i < _keys.length) {
      final me = context.findRenderObject();
      final it = _keys[i].currentContext?.findRenderObject();
      if (me is RenderBox && it is RenderBox && me.hasSize && it.hasSize) {
        r = it.localToGlobal(Offset.zero, ancestor: me) & it.size;
      }
    }
    if (r != _target) setState(() => _target = r);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final scheme = Theme.of(context).colorScheme;
    final c = widget.color;
    final solid = widget.look == LiquidChoiceLook.solid;
    final litInk = solid ? readableOn(c) : c;
    final idleInk = widget.idleInk ?? scheme.onSurfaceVariant;

    Widget content(int i, bool lit) {
      final it = widget.items[i];
      final ink = lit ? litInk : idleInk;
      return Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (it.icon != null) ...[
            Icon(it.icon, size: widget.iconSize, color: ink),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Badge(
              isLabelVisible: it.badge != null,
              label: Text(it.badge ?? ''),
              backgroundColor: c,
              textColor: readableOn(c),
              offset: const Offset(14, -6),
              child: Text(it.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: widget.fontSize,
                      // Pills sized to their labels: one weight lit or
                      // not, so the lit labels sit exactly over the resting
                      // ones (a bolder one would be wider and drift).
                      fontWeight: lit && widget.expand
                          ? FontWeight.w700
                          : FontWeight.w600,
                      color: ink)),
            ),
          ),
        ],
      );
    }

    // 0: resting backgrounds (measured), 1: resting labels (taps), 2: lit.
    Widget row(int layer) {
      Widget cell(int i) {
        final inner = SizedBox(
          height: widget.height,
          child: Padding(
            padding: widget.padding,
            child: Center(
              widthFactor: 1,
              child: layer == 0
                  ? Opacity(opacity: 0, child: content(i, false))
                  : content(i, layer == 2),
            ),
          ),
        );
        if (layer == 0) {
          return DecoratedBox(
            key: _keys[i],
            decoration: BoxDecoration(
              color: widget.idleFill,
              borderRadius: BorderRadius.circular(Radii.xl),
              border: widget.idleBorder == null
                  ? null
                  : Border.all(color: widget.idleBorder!),
            ),
            child: inner,
          );
        }
        if (layer == 2) return inner;
        final it = widget.items[i];
        final tap = Semantics(
            button: true,
            selected: i == widget.selected,
            label: it.label,
            excludeSemantics: true,
            // InkWell (not a bare gesture) so the row works from the
            // keyboard (Tab / Enter) and shows a hand cursor on the web, like
            // the tab bars it replaced — but no ripple: the water is the
            // feedback.
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () {
                  if (i != widget.selected) widget.onSelected(i);
                },
                borderRadius: BorderRadius.circular(widget.height / 2),
                splashFactory: NoSplash.splashFactory,
                highlightColor: Colors.transparent,
                hoverColor: c.withValues(alpha: 0.06),
                focusColor: c.withValues(alpha: 0.16),
                child: inner,
              ),
            ),
          );
        return it.tooltip == null ? tap : Tooltip(message: it.tooltip!, child: tap);
      }

      return Row(
        mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          for (var i = 0; i < widget.items.length; i++) ...[
            if (i > 0) SizedBox(width: widget.gap),
            widget.expand ? Expanded(child: cell(i)) : cell(i),
          ],
        ],
      );
    }

    return Stack(
      children: [
        row(0),
        Positioned.fill(
          child: LiquidMorph(
            target: _target,
            selectedIndex: widget.selected,
            // One light tick as the water lands, not on the touch.
            onLanded: Haptics.tab,
            paintBehind: (canvas, drop, head) {
              if (solid) {
                canvas.drawPath(
                    drop.shift(const Offset(0, 3)),
                    Paint()
                      ..color = c.withValues(alpha: 0.35)
                      ..maskFilter = const MaskFilter.blur(
                          BlurStyle.normal, Depth.sm / 2));
                canvas.drawPath(drop, Paint()..color = c);
                // The same glassy sheen as the track's key.
                final b = drop.getBounds();
                final band = Rect.fromLTRB(
                    b.left, head.top, b.right, head.top + head.height * 0.5);
                canvas.save();
                canvas.clipPath(drop);
                canvas.drawRect(
                    band,
                    Paint()
                      ..shader = LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.white.withValues(alpha: 0.24),
                          Colors.white.withValues(alpha: 0.0),
                        ],
                      ).createShader(band));
                canvas.restore();
              } else {
                canvas.drawPath(
                    drop, Paint()..color = c.withValues(alpha: 0.12));
                canvas.drawPath(
                    drop,
                    Paint()
                      ..style = PaintingStyle.stroke
                      ..strokeWidth = 1.2
                      ..color = c.withValues(alpha: 0.6));
              }
            },
            wet: IgnorePointer(child: ExcludeSemantics(child: row(2))),
            child: row(1),
          ),
        ),
      ],
    );
  }
}

