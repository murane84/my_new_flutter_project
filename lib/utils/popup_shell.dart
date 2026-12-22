import 'package:flutter/material.dart';
import 'readable.dart' show accentInk;
import 'motion.dart';
import 'radii.dart';
import 'depth.dart';
import 'ribbon_text.dart';

/// The global-space position of the most recent pointer-down anywhere in the
/// app, recorded by [GlobalTapOrigin] near the app root. Every [showAppPopup]
/// defaults its genie origin to this, so opening/closing ANY popup animates
/// from the exact button/tile the user just tapped — its real "home" spot —
/// without each call site having to pass a position.
Offset? gLastTapDownGlobal;

/// App-wide finger tracking for gestures that must keep following the SAME
/// finger after a new page / menu opens on top (press-and-slide reactions):
/// a route pushed mid-gesture can cut the original widget off from the
/// pointer, but this root listener always sees it.
void Function(Offset global)? gPointerMoveHook;
VoidCallback? gPointerUpHook;

/// Height of the phone's now-playing bar while it's showing above the footer
/// (0 when hidden / not a phone). Set by the home page.
final ValueNotifier<double> gNowPlayingBarHeight = ValueNotifier<double>(0);

/// Phone: the screen Y where the chat / music panels END (the top of the
/// now-playing bar's strip when it's up, else the top of the footer) —
/// measured from the real layout by the home page. Edge-to-edge pages
/// (Profile…) end on exactly the same line. Null = not measured (desktop).
final ValueNotifier<double?> gPanelBottomY = ValueNotifier<double?>(null);

/// The app footer's own height (the 44 px status strip above the system
/// navigation inset).
const double kAppFooterHeight = 44;

/// Wrap the app (via MaterialApp.builder) with this so every tap records its
/// point for the popup genie. Translucent + non-consuming: it never affects
/// hit-testing, scrolling or taps.
class GlobalTapOrigin extends StatelessWidget {
  final Widget child;
  const GlobalTapOrigin({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) => gLastTapDownGlobal = e.position,
      onPointerMove: (e) => gPointerMoveHook?.call(e.position),
      onPointerUp: (_) => gPointerUpHook?.call(),
      onPointerCancel: (_) => gPointerUpHook?.call(),
      child: child,
    );
  }
}

/// The current global-space CENTRE of the widget behind [key], or null if it's
/// no longer laid out. Used as a live genie origin: read it each frame so the
/// animation targets the button/tile's CURRENT position even if the list under
/// it scrolled it up or down while the page was open.
Offset? globalCenterOfKey(GlobalKey key) {
  final ctx = key.currentContext;
  final box = ctx?.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return null;
  return box.localToGlobal(box.size.center(Offset.zero));
}

/// Map a global-space [point] to a [-1, 1] alignment within the screen, for
/// anchoring a scale (genie). Null [point] → null (caller falls back).
Alignment? genieAlignmentFor(BuildContext context, Offset? point) {
  if (point == null) return null;
  final size = MediaQuery.of(context).size;
  if (size.width <= 0 || size.height <= 0) return null;
  return Alignment(
    ((point.dx / size.width) * 2 - 1).clamp(-1.0, 1.0),
    ((point.dy / size.height) * 2 - 1).clamp(-1.0, 1.0),
  );
}

/// Presents [child] as a popup that emerges FROM THE FOOTER, floating upward —
/// consistent with the music panel and the app's bottom sheets (rather than
/// dropping down from the header, which clashed with those surfaces and their
/// controls). Fades + rises on entry.
Future<T?> showAppPopup<T>(
  BuildContext context,
  Widget child, {
  // When true, the card scales + fades toward the bottom (its footer "home")
  // on entry and — crucially — on exit, so dismissing it reads as MINIMIZING
  // the card back down rather than a hard cut. Used by Our Space so tapping the
  // minimize button feels like tucking the page away for a moment.
  bool minimizeStyle = false,
  // The global-space point the popup was launched FROM (e.g. the tapped bond
  // hero). When given, the page GENIES out of / back into that exact point —
  // emerging from the bond and being absorbed back into it — instead of the
  // generic bottom slide. Takes precedence over [minimizeStyle].
  Offset? origin,
  // A LIVE origin: returns the launch widget's CURRENT global centre. Read every
  // frame, so if the content scrolled the button up/down while the page was
  // open, the close genie still collapses into its new position. Falls back to
  // [origin], then the last global tap, then the bottom slide.
  Offset? Function()? originResolver,
  // How long the open/minimise animation runs. A larger value makes a big
  // surface (e.g. the full-screen Our Space page) ease in/out gracefully
  // instead of snapping.
  Duration duration = Motion.emphasized,
  // The genie's starting scale. The default 0.12 pops out of a tiny point
  // (great for small popups); a big page passes a gentler value like 0.85 so it
  // grows/settles softly from the tapped spot rather than zooming from nothing.
  double genieMinScale = 0.12,
  // Profile pages: a plain fade + rise instead of the genie, so the page's
  // [AvatarFlight] photo can fly from the tapped spot to a steady target.
  bool avatarFlight = false,
}) async {
  // Drop any active text focus so opening the popup never carries a keyboard
  // in with it.
  FocusManager.instance.primaryFocus?.unfocus();
  // GLOBAL RULE: default the genie origin to wherever the user just tapped, so
  // every page opens from / minimises back into the tapped button/tile. A live
  // [originResolver] or an explicit [origin] still wins.
  final snapshot = avatarFlight ? null : (origin ?? gLastTapDownGlobal);
  if (avatarFlight) {
    originResolver = null;
    minimizeStyle = false;
  }
  final result = await showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss',
    barrierColor: Colors.black.withAlpha(90),
    transitionDuration: duration,
    pageBuilder: (_, _, _) => child,
    transitionBuilder: (dctx, anim, _, c) {
      final curved = CurvedAnimation(
        parent: anim,
        curve: Motion.enter,
        reverseCurve: Motion.exit,
      );
      // Resolve the point LIVE each frame (resolver → snapshot), so the genie
      // tracks the launch widget's real, current location.
      final point = originResolver?.call() ?? snapshot;
      final genieAlign = genieAlignmentFor(dctx, point);
      if (genieAlign != null) {
        // Genie: shrink deep into the launch point (and grow out of it on open)
        // while fading, so the page looks sucked into / poured out of the exact
        // spot the user tapped. RepaintBoundary keeps the scale/fade transforming
        // a cached layer for a smooth run.
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: genieMinScale, end: 1.0)
                .animate(curved),
            alignment: genieAlign,
            child: RepaintBoundary(child: c),
          ),
        );
      }
      if (minimizeStyle) {
        // Shrink toward the bottom-centre and slide down: on reverse (dismiss)
        // this plays backwards, so the card looks absorbed back down to where
        // it lives instead of vanishing in place. The RepaintBoundary lets the
        // fade/scale/slide transform a CACHED layer instead of repainting the
        // whole page (with its shadows, gradient and glows) every frame — which
        // is what made the open feel choppy.
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
                    begin: const Offset(0, 0.12), end: Offset.zero)
                .animate(curved),
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.86, end: 1.0).animate(curved),
              alignment: Alignment.bottomCenter,
              child: RepaintBoundary(child: c),
            ),
          ),
        );
      }
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          // Begin slightly BELOW its resting spot and rise up (emerge from the
          // footer), instead of dropping down from the header.
          position: Tween<Offset>(
                  begin: const Offset(0, 0.06), end: Offset.zero)
              .animate(curved),
          child: c,
        ),
      );
    },
  );
  // However it was dismissed (X, barrier tap or back), make sure focus
  // restoration doesn't pop a keyboard up on the page underneath.
  FocusManager.instance.primaryFocus?.unfocus();
  return result;
}

/// Presents [builder]'s widget as a full-screen overlay with the app's GENIE
/// transition — it grows out of / collapses back into the exact spot the user
/// just tapped (recorded by [GlobalTapOrigin]), like Our Space and the popups.
///
/// Unlike [showAppPopup], this does NOT wrap the child in the popup card: the
/// [builder] owns its own layout (a bottom-anchored sheet, a centred dialog,
/// etc.), so existing sheets/dialogs can adopt the genie without being restyled.
/// Use it to make a button's open animation consistent with the rest of the app.
Future<T?> showGeniePopup<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  Color? barrierColor,
  bool barrierDismissible = true,
  String barrierLabel = 'Dismiss',
}) async {
  FocusManager.instance.primaryFocus?.unfocus();
  // Snapshot the tapped point now (the launching button unmounts once tapped).
  final origin = gLastTapDownGlobal;
  final result = await showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: barrierLabel,
    barrierColor: barrierColor ?? Colors.black.withAlpha(120),
    transitionDuration: Motion.emphasized,
    pageBuilder: (dctx, _, _) => builder(dctx),
    transitionBuilder: (dctx, anim, _, child) {
      final curved = CurvedAnimation(
        parent: anim,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      final genie = genieAlignmentFor(dctx, origin);
      if (genie != null) {
        // Grow from the tapped point on open, collapse into it on close.
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.12, end: 1.0).animate(curved),
            alignment: genie,
            child: RepaintBoundary(child: child),
          ),
        );
      }
      // Fallback (origin unknown): a plain fade.
      return FadeTransition(opacity: curved, child: child);
    },
  );
  FocusManager.instance.primaryFocus?.unfocus();
  return result;
}

/// The shared popup card: anchored ABOVE THE FOOTER (bottom-centre) and rising
/// upward, wide-but-capped on desktop and near-full-width on phones, with a thin
/// red-accent border, a header row (icon + title + optional action + close) and
/// a flexible body.
///
/// [isWide] is exposed to callers via the [builder] so a page can lay its
/// fields out in columns on desktop (no scrolling) and stack them on phones.
class AppPopupShell extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget? headerAction;
  final double desktopMaxWidth;
  final Widget Function(BuildContext context, bool isWide) builder;
  // The trailing dismiss control. Defaults to a plain close; a page that opened
  // with `minimizeStyle` can pass a minimize glyph + tooltip so the button reads
  // as "tuck this away" rather than "close".
  final IconData closeIcon;
  final String closeTooltip;
  // When true the page takes the WHOLE screen (edge-to-edge, covering the app
  // chrome) instead of floating as a card — for an immersive, focused surface.
  // The minimize control + the minimize-down animation still bring it back.
  final bool fullScreen;
  // When true the page is a full-WIDTH panel with SQUARE corners that sits
  // BELOW the Aluta app header and ABOVE the bottom footer / now-playing bar —
  // so both stay in view (the footer is never covered, unlike [fullScreen]).
  final bool edgeToEdge;
  // An optional decorative layer painted BEHIND the full-screen content (edge to
  // edge, even when the content itself is centre-constrained on wide screens),
  // to give the page atmosphere/depth instead of a flat fill.
  final Widget? backdrop;
  // The header's dismiss control renders as a raised 3D chip (see
  // [HeaderActionButton]) so it matches the app's depth-styled surfaces. On by
  // default for every popup; callers style their own [headerAction] buttons to
  // match with [HeaderActionButton]. Set false for a deliberately flat header.
  final bool raisedActions;

  /// When false, the shell renders NO default close/minimize chip — the caller
  /// supplies its own (e.g. folded into a grouped [headerAction] cluster).
  final bool showClose;

  /// A page's own colour (Our Space: the couple's): the title takes it in
  /// the ribbon look (light at the top left → the colour → deep), the icon
  /// tile and the bar a faint wash of it.
  final Color? titleTint;

  /// In place of the icon tile: who this page is about (a 34 px photo).
  final Widget? lead;

  /// A line under the title (their name).
  final Widget? subtitle;

  const AppPopupShell({
    super.key,
    required this.title,
    required this.icon,
    required this.builder,
    this.headerAction,
    this.desktopMaxWidth = 760,
    this.closeIcon = Icons.close_rounded,
    this.closeTooltip = 'Close',
    this.fullScreen = false,
    this.edgeToEdge = false,
    this.backdrop,
    this.raisedActions = true,
    this.showClose = true,
    this.titleTint,
    this.lead,
    this.subtitle,
  });

  /// The shared header bar (icon + title + optional action + close/minimize).
  Widget _header(BuildContext context, ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
      decoration: BoxDecoration(
        // The same tint, made solid: a photo backdrop (Our Space) never
        // shows through behind the title.
        color: Color.alphaBlend(
            titleTint == null
                ? scheme.surfaceContainerHighest.withAlpha(120)
                : Color.alphaBlend(titleTint!.withAlpha(22),
                    scheme.surfaceContainerHighest.withAlpha(120)),
            scheme.surface),
        border: Border(
          bottom: BorderSide(color: scheme.outlineVariant.withAlpha(70)),
        ),
      ),
      child: Row(
        children: [
          lead ??
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: (titleTint ?? scheme.primary).withAlpha(28),
                  borderRadius: BorderRadius.circular(Radii.md),
                ),
                child: Icon(icon,
                    size: 19, color: titleTint ?? accentInk(scheme)),
              ),
          const SizedBox(width: 12),
          Expanded(
            child: subtitle != null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: const TextStyle(
                              fontSize: 16.5, fontWeight: FontWeight.w700)),
                      subtitle!,
                    ],
                  )
                : titleTint == null
                ? Text(
                    title,
                    style: const TextStyle(
                        fontSize: 16.5, fontWeight: FontWeight.w700),
                  )
                : ribbonText(
                    title,
                    titleTint!,
                    const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                    dark: scheme.brightness == Brightness.dark,
                  ),
          ),
          ?headerAction,
          if (showClose)
            if (raisedActions)
              HeaderActionButton(
                icon: closeIcon,
                tooltip: closeTooltip,
                onPressed: () {
                  FocusScope.of(context).unfocus();
                  Navigator.of(context).pop();
                },
              )
            else
              IconButton(
                tooltip: closeTooltip,
                icon: Icon(closeIcon),
                onPressed: () {
                  FocusScope.of(context).unfocus();
                  Navigator.of(context).pop();
                },
              ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    final isWide = media.size.width >= 720;

    if (edgeToEdge) {
      // Sit BETWEEN the app header and the footer: full width, square corners,
      // no side gutters — a clean page that never hides the now-playing bar.
      // (Phones: the boxed Ozily bar is 62 tall; computers keep the
      // standard toolbar.)
      final topInset = media.padding.top +
          (media.size.width < 640 ? 62 : kToolbarHeight);
      final body = builder(context, isWide);
      // End EXACTLY on the footer (its 44 px strip + the system nav inset) —
      // and on top of the now-playing bar when it's up — so nothing behind
      // peeks through a gap and the bar is never covered.
      // Phone: end on the SAME line as the chat / music panels (measured by
      // the home page: above the now-playing bar's strip when it's up, else
      // on the footer). Elsewhere: the footer strip + system inset.
      return ValueListenableBuilder<double?>(
        valueListenable: gPanelBottomY,
        builder: (context, panelBottom, child) => AnimatedPadding(
          duration: Motion.standard,
          curve: Curves.easeOutCubic,
          padding: EdgeInsets.only(
              top: topInset,
              bottom: (media.size.width < 640 && panelBottom != null)
                  ? (media.size.height - panelBottom).clamp(0.0, 400.0)
                  : media.padding.bottom + kAppFooterHeight),
          child: child,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Container(
            width: double.infinity,
            height: double.infinity,
            // Same shape as the chat / music panels: a card rounded on all
            // four corners, emerging from the header and sitting on the
            // footer (or the now-playing bar).
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(Radii.xl),
              boxShadow: [
                BoxShadow(
                  color: Theme.of(context).shadowColor.withAlpha(35),
                  blurRadius: Depth.md,
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                _header(context, scheme),
                Expanded(
                  child: isWide
                      ? Center(
                          child: ConstrainedBox(
                            constraints:
                                BoxConstraints(maxWidth: desktopMaxWidth),
                            child: body,
                          ),
                        )
                      : body,
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (fullScreen) {
      // Fill the whole screen. The header sits below the status bar; the body
      // gets the rest. On wide screens the CONTENT is centred to a comfortable
      // width so it never sprawls, while the surface itself stays edge-to-edge.
      final body = builder(context, isWide);
      return SizedBox.expand(
        child: Material(
          color: scheme.surface,
          child: Stack(
            children: [
              // Full-bleed atmosphere behind everything (glow/gradient).
              if (backdrop != null)
                Positioned.fill(child: IgnorePointer(child: backdrop!)),
              Padding(
                padding: EdgeInsets.only(top: media.padding.top),
                child: Column(
                  children: [
                    _header(context, scheme),
                    Expanded(
                      child: isWide
                          ? Center(
                              child: ConstrainedBox(
                                constraints:
                                    BoxConstraints(maxWidth: desktopMaxWidth),
                                child: body,
                              ),
                            )
                          : body,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    // Clear the Aluta app header (toolbar + status bar) with a small gap when the
    // card is tall — but the card is bottom-anchored, so short pages hug the
    // footer and rise from there.
    final topInset = media.padding.top + 64;
    final maxW = isWide ? desktopMaxWidth : media.size.width - 24;
    // Reserve the system navigation-bar inset (padding.bottom) plus the app
    // footer (~52) so the popup floats just ABOVE the footer, never under it or
    // the Android 3-button nav bar.
    final bottomInset = media.padding.bottom + 56;
    final maxH = media.size.height - topInset - 12 - bottomInset;

    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.only(
            top: topInset, left: 12, right: 12, bottom: bottomInset),
        child: Material(
          type: MaterialType.transparency,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxW, maxHeight: maxH),
            child: Container(
              decoration: BoxDecoration(
                color: scheme.surface,
                borderRadius: BorderRadius.circular(Radii.xl),
                border: Border.all(color: scheme.primary.withAlpha(130)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withAlpha(70),
                    blurRadius: Depth.xl,
                    offset: const Offset(0, 12),
                  ),
                  BoxShadow(
                    color: scheme.primary.withAlpha(26),
                    blurRadius: Depth.lg,
                    spreadRadius: -6,
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _header(context, scheme),
                  Flexible(child: builder(context, isWide)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A small raised "3D" icon button for header actions (edit / pin / minimize):
/// a lightly top-lit chip with a hairline rim, a soft drop shadow and a faint
/// top highlight, so the controls sit UP off the header instead of reading as
/// flat glyphs. Pressing it sinks slightly for tactile feedback.
class HeaderActionButton extends StatefulWidget {
  final IconData icon;
  final String? tooltip;
  final VoidCallback? onPressed;
  const HeaderActionButton({
    super.key,
    required this.icon,
    this.tooltip,
    this.onPressed,
  });

  @override
  State<HeaderActionButton> createState() => _HeaderActionButtonState();
}

class _HeaderActionButtonState extends State<HeaderActionButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final btn = AnimatedScale(
      scale: _down ? 0.92 : 1.0,
      duration: Motion.instant,
      curve: Curves.easeOut,
      child: Container(
        width: 38,
        height: 38,
        margin: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.md),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              isDark ? scheme.surfaceContainerHigh : Colors.white,
              isDark
                  ? scheme.surfaceContainer
                  : scheme.surfaceContainerHighest,
            ],
          ),
          // Thin red-accent hairline — subtle, but enough to lift the chip off
          // the surface and read as an Aluta control on every page that uses it.
          border: Border.all(
            color: scheme.primary.withValues(alpha: isDark ? 0.55 : 0.45),
            width: 1,
          ),
          boxShadow: _down
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.06),
                    blurRadius: Depth.xs,
                    offset: const Offset(0, 1),
                  ),
                ]
              : [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.14),
                    blurRadius: Depth.sm,
                    offset: const Offset(0, 3),
                  ),
                  BoxShadow(
                    color: Colors.white.withValues(alpha: isDark ? 0.05 : 0.9),
                    blurRadius: Depth.xs,
                    spreadRadius: -1,
                    offset: const Offset(0, -1),
                  ),
                ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(Radii.md),
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.md),
            onTap: widget.onPressed,
            onHighlightChanged: (v) {
              if (mounted) setState(() => _down = v);
            },
            splashColor: scheme.primary.withValues(alpha: 0.12),
            highlightColor: Colors.transparent,
            child: Center(
              child: Icon(widget.icon, size: 18, color: scheme.onSurface),
            ),
          ),
        ),
      ),
    );
    return widget.tooltip != null
        ? Tooltip(message: widget.tooltip!, child: btn)
        : btn;
  }
}
