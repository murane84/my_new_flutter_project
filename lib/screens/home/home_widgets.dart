part of '../home_page.dart';

// Self-contained visual leaf widgets pulled out of home_page.dart.
// Each reads its colours from the theme and takes only plain values +
// callbacks — no access to HomePageState. Behaviour is unchanged.

// ─── Small toggle button ───────────────────────────────────────────────────

class _PanelToggleBtn extends StatelessWidget {
  final bool isFullScreen;
  final VoidCallback onTap;
  final IconData? customIcon;
  final String? tooltip;

  const _PanelToggleBtn({
    required this.isFullScreen,
    required this.onTap,
    this.customIcon,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = tooltip ??
        (customIcon == Icons.keyboard_arrow_down_rounded
            ? 'Minimize'
            : (isFullScreen ? 'Exit full screen' : 'Full screen'));
    return Tactile(child: Tooltip(
      message: label,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: Motion.quick,
          padding: const EdgeInsets.all(7),
          decoration: BoxDecoration(
            color: isFullScreen
                ? scheme.primary
                : scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(Radii.md),
          ),
          child: Icon(
            customIcon ??
                (isFullScreen
                    ? Icons.close_fullscreen_rounded
                    : Icons.open_in_full_rounded),
            size: 17,
            color:
                isFullScreen ? scheme.onPrimary : scheme.onSurfaceVariant,
          ),
        ),
      ),
    ));
  }
}

/// A single-line label that gently auto-scrolls (marquee) ONLY when the text is
/// too wide to fit; short titles render as a plain static label. Used by the
/// now-playing bar so long song filenames stay fully readable without stealing
/// vertical space.
class _ScrollingText extends StatelessWidget {
  const _ScrollingText(
      {super.key, required this.text, required this.style, this.bold});

  final String text;
  final TextStyle style;

  /// Optional (start, end) character range drawn bold — e.g. the song title
  /// inside "🎧 Listening to Lets Get It On", so it doesn't read as one
  /// run-on sentence.
  final (int, int)? bold;

  TextSpan _span() {
    final b = bold;
    if (b == null || b.$1 < 0 || b.$2 > text.length || b.$1 >= b.$2) {
      return TextSpan(text: text, style: style);
    }
    return TextSpan(style: style, children: [
      TextSpan(text: text.substring(0, b.$1)),
      TextSpan(
          text: text.substring(b.$1, b.$2),
          style: const TextStyle(fontWeight: FontWeight.w800)),
      TextSpan(text: text.substring(b.$2)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final span = _span();
        final tp = TextPainter(
          text: span,
          maxLines: 1,
          textDirection: TextDirection.ltr,
        )..layout();
        final overflows = tp.width > constraints.maxWidth;
        if (!overflows) {
          return Text.rich(span, maxLines: 1, overflow: TextOverflow.clip);
        }
        // Two glides, then it rests on the start of the text. A marquee
        // that never stops makes the phone redraw the whole screen ~60
        // times a second, forever — the main cost behind the chat's jank.
        if (bold != null) {
          return RepaintBoundary(
              child: _RichMarquee(
                  key: ValueKey(text), span: span, width: tp.width));
        }
        return RepaintBoundary(child: Marquee(
          key: ValueKey(text),
          numberOfRounds: 2,
          text: text,
          style: style,
          blankSpace: 46,
          velocity: 26,
          pauseAfterRound: const Duration(seconds: 2),
          fadingEdgeStartFraction: 0.06,
          fadingEdgeEndFraction: 0.12,
          showFadingOnlyWhenScrolling: true,
        ));
      },
    );
  }
}

/// The same glide as [Marquee] (26 px/s, 2 s rest each round, soft fading
/// edges) but for styled text — the marquee package only takes a plain String.
class _RichMarquee extends StatefulWidget {
  const _RichMarquee({super.key, required this.span, required this.width});
  final TextSpan span;
  final double width;

  @override
  State<_RichMarquee> createState() => _RichMarqueeState();
}

class _RichMarqueeState extends State<_RichMarquee>
    with SingleTickerProviderStateMixin {
  static const _gap = 46.0;
  AnimationController? _cMade;
  AnimationController get _c =>
      _cMade ??= (AnimationController(
    vsync: this,
    duration: Duration(
        milliseconds: ((widget.width + _gap) / 26 * 1000).round()),
  ));
  bool _alive = true;

  @override
  void initState() {
    super.initState();
    _loop();
  }

  Future<void> _loop() async {
    // Two glides, then rest on the start (see _ScrollingText).
    for (var round = 0; round < 2 && _alive && mounted; round++) {
      await Future.delayed(const Duration(seconds: 2));
      if (!_alive || !mounted) return;
      try {
        await _c.forward(from: 0).orCancel;
      } catch (_) {
        return; // disposed mid-glide
      }
    }
    if (_alive && mounted) _c.value = 0; // back to the start, at rest
  }

  @override
  void dispose() {
    _alive = false;
    _cMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final line = Text.rich(widget.span, maxLines: 1, softWrap: false);
    return ShaderMask(
      shaderCallback: (r) => const LinearGradient(
        colors: [Colors.transparent, Colors.black, Colors.black, Colors.transparent],
        stops: [0, 0.06, 0.88, 1],
      ).createShader(r),
      blendMode: BlendMode.dstIn,
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _c,
          builder: (_, _) => OverflowBox(
            alignment: Alignment.centerLeft,
            maxWidth: double.infinity,
            child: Transform.translate(
              offset: Offset(-_c.value * (widget.width + _gap), 0),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                line,
                const SizedBox(width: _gap),
                line,
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// A refined, thin-stroke logout mark — a rounded door frame with an arrow
/// gliding out through the opening. Lighter and more elegant than the stock
/// filled Material "exit" glyph. Kept for reuse (the header now uses a plain
/// menu item, so it's not referenced right now).
// ignore: unused_element
class _LogoutGlyph extends StatelessWidget {
  const _LogoutGlyph({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(
        size: const Size.square(22),
        painter: _LogoutPainter(color),
      );
}

class _LogoutPainter extends CustomPainter {
  _LogoutPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24.0;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.15 * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // Door frame: a rounded "[" open on the right.
    final frame = Path()
      ..moveTo(14 * s, 4 * s)
      ..lineTo(8 * s, 4 * s)
      ..cubicTo(6.9 * s, 4 * s, 6 * s, 4.9 * s, 6 * s, 6 * s)
      ..lineTo(6 * s, 18 * s)
      ..cubicTo(6 * s, 19.1 * s, 6.9 * s, 20 * s, 8 * s, 20 * s)
      ..lineTo(14 * s, 20 * s);
    canvas.drawPath(frame, stroke);

    // Arrow gliding out through the opening.
    canvas.drawLine(Offset(11 * s, 12 * s), Offset(20 * s, 12 * s), stroke);
    final head = Path()
      ..moveTo(16.5 * s, 8.5 * s)
      ..lineTo(20 * s, 12 * s)
      ..lineTo(16.5 * s, 15.5 * s);
    canvas.drawPath(head, stroke);
  }

  @override
  bool shouldRepaint(covariant _LogoutPainter old) => old.color != color;
}

/// Polished "Listen together?" invitation — a centered brand card with a
/// headphones badge, the host's avatar + name, the track on a pill, and clear
/// Decline / Join actions. Pops `true` on Join, `false`/null otherwise.
/// Closes the "Can I tune in?" prompt by itself when the asker gives up.
class _TuneInPromptGate extends StatefulWidget {
  const _TuneInPromptGate({required this.from, required this.child});
  final int from;
  final Widget child;

  @override
  State<_TuneInPromptGate> createState() => _TuneInPromptGateState();
}

class _TuneInPromptGateState extends State<_TuneInPromptGate> {
  final _svc = TuneInService.instance;

  @override
  void initState() {
    super.initState();
    _svc.cancelledBy.addListener(_onCancel);
  }

  @override
  void dispose() {
    _svc.cancelledBy.removeListener(_onCancel);
    super.dispose();
  }

  void _onCancel() {
    if (mounted && _svc.cancelledBy.value == widget.from) {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _LiveInviteDialog extends StatelessWidget {
  const _LiveInviteDialog({
    required this.hostName,
    required this.trackTitle,
    this.hostAvatar,
    this.heading = 'Listen together?',
    this.verb = ' wants to listen with you, live.',
    this.note,
    this.declineLabel = 'Decline',
    this.acceptLabel = 'Join',
  });

  final String hostName;
  final String trackTitle;
  final String? hostAvatar;
  // Reused for "may I tune in?" (the host is asked about their OWN song).
  final String heading;
  final String verb;
  final String? note;
  final String declineLabel;
  final String acceptLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Tidy a messy filename-title a little for display.
    var title = trackTitle.trim();
    if (title.startsWith('- ')) title = title.substring(2).trim();
    if (title.isEmpty) title = 'a song';

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Material(
          type: MaterialType.transparency,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Container(
              padding: const EdgeInsets.fromLTRB(22, 22, 22, 16),
              decoration: BoxDecoration(
                color: scheme.surface,
                borderRadius: BorderRadius.circular(Radii.xxl),
                border: Border.all(color: scheme.primary.withAlpha(130)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withAlpha(80),
                    blurRadius: Depth.xl,
                    offset: const Offset(0, 14),
                  ),
                  BoxShadow(
                    color: scheme.primary.withAlpha(40),
                    blurRadius: Depth.lg,
                    spreadRadius: -6,
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Headphones badge with a soft brand halo.
                  Center(
                    child: Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(colors: [
                          scheme.primary.withAlpha(60),
                          scheme.primary.withAlpha(18),
                        ]),
                        border:
                            Border.all(color: scheme.primary.withAlpha(90)),
                      ),
                      child: Icon(Icons.headphones_rounded,
                          size: 30, color: accentInk(scheme)),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Center(
                    child: Text(
                      heading,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  // Host row.
                  Row(
                    children: [
                      PersonAvatar(
                        name: hostName,
                        avatar: hostAvatar,
                        radius: 16,
                        fontSize: 13,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: RichText(
                          text: TextSpan(
                            style: TextStyle(
                                fontSize: 13.5,
                                color: scheme.onSurface.withAlpha(220),
                                height: 1.3),
                            children: [
                              TextSpan(
                                text: hostName,
                                style:
                                    const TextStyle(fontWeight: FontWeight.w700),
                              ),
                              TextSpan(text: verb),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  // Track pill.
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withAlpha(140),
                      borderRadius: BorderRadius.circular(Radii.lg),
                      border:
                          Border.all(color: scheme.outlineVariant.withAlpha(70)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.music_note_rounded,
                            size: 18, color: accentInk(scheme)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (note != null) ...[
                    const SizedBox(height: 10),
                    Text(note!,
                        style: TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: scheme.onSurfaceVariant)),
                  ],
                  const SizedBox(height: 18),
                  // Actions.
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(false),
                        style: TextButton.styleFrom(
                          foregroundColor: scheme.onSurfaceVariant,
                        ),
                        child: Text(declineLabel),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: () => Navigator.of(context).pop(true),
                        icon: const Icon(Icons.headphones_rounded, size: 18),
                        label: Text(acceptLabel),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(Radii.lg),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How close the person behind a blinking row is.
enum FlashTier { circle, bond, partner }

/// A list row that says "here it is" when [active] turns on (the chat I
/// came back from, or one a new message just moved to the top): its accent
/// line draws round the card once with a little bounce ([BreathGlow.line]).
/// Only the colour changes with closeness ([tier]): the theme colour,
/// warmed toward rose for a bond, more for the Harmony partner.
/// The parts of a Circle row (see the friend / group tiles: 2 px side and
/// 3 px top padding; the photo's slot is as tall as the 64 px card, 58 on a
/// narrow list; then a 4 px gap, 3 when narrow; the card's corners are
/// [Radii.lg]). The photo is traced first, then its card.
List<RRect> _rowParts(Size s) {
  final narrow = s.width - 4 < 330;
  final slot = narrow ? 58.0 : 64.0;
  final gap = narrow ? 3.0 : 4.0;
  final cy = s.height / 2;
  // Just outside the photo's own ring (music, typing, a story sit on its
  // rim), in the row's spare 2–3 px: the two never draw over each other.
  final r = slot / 2 + 1.4;
  return [
    RRect.fromRectAndRadius(
        Rect.fromCircle(center: Offset(2 + slot / 2, cy), radius: r),
        Radius.circular(r)),
    RRect.fromRectAndRadius(
        Rect.fromLTRB(2 + slot + gap, 3, s.width - 2, s.height - 3)
            .deflate(0.8),
        const Radius.circular(Radii.lg)),
  ];
}

class _RowFlash extends StatelessWidget {
  const _RowFlash(
      {required this.active,
      required this.color,
      required this.child,
      this.pulse = 0,
      this.tier = FlashTier.circle});

  final bool active;
  final int pulse; // bumps on every "here it is", so a repeat breathes again
  final Color color;
  final FlashTier tier;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return BreathGlow(
      active: active,
      pulse: pulse,
      radius: 18,
      // The accent line with a little bounce — no wash over the names, no
      // hearts circling (they read as glitches); the tier still tints it.
      line: true,
      // A ring round the photo, a line round the card: each part gets its
      // own, never one box over both (the photo sits outside the card).
      shapes: _rowParts,
      color: switch (tier) {
        FlashTier.circle => color,
        FlashTier.bond => Color.lerp(color, BreathGlow.rose, 0.45)!,
        FlashTier.partner => Color.lerp(color, BreathGlow.rose, 0.7)!,
      },
      child: child,
    );
  }
}
