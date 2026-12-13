part of '../home_page.dart';

// The phone's Ozily bar: "Ozily" · the section's title · ⋮.
//  • The title is a quiet chip naming the section. Tap it: the hub drops
//    down (the four sections as live cards, "Search everything" on top).
//    Hold it: back to the section before. Drag the bar sideways: the next
//    section, its title peeking in under the finger.
//  • The title's space is lent for a moment: the network's state
//    (Offline, Connecting…, Slow network, ✓ Back online) and short notes
//    that need nothing from me ("Copied", "Sent 💞" — see TitleLend) show
//    there, then the title comes back.
// A private extension on HomePageState (a library part): it never calls
// setState itself; the state changes go through HomePageState's methods.

/// The section title pill's one width (fits "Wallet Diary" with its icon
/// and ▾), so it never resizes between sections.
const double _kTitleChipWidth = 136;

const Map<String, String> _kSecLabel = {
  'harmony': 'Harmony',
  'circle': 'Circle',
  'glow': 'Glow',
  'pochi': 'Wallet Diary',
};
const Map<String, IconData> _kSecIcon = {
  'harmony': Icons.favorite_rounded,
  'circle': Icons.forum_rounded,
  'glow': Icons.auto_awesome_rounded,
  'pochi': Icons.account_balance_wallet_rounded,
};
const Map<String, List<Color>> _kSecFill = {
  'harmony': [Color(0xFFFF6A88), Color(0xFFC2185B)],
  'circle': [Color(0xFFE53950), Color(0xFF8E0F22)],
  'glow': [Color(0xFF8A4DFF), Color(0xFF3B1D8F)],
  'pochi': [Color(0xFFFF9A3C), Color(0xFFC2410C)],
};
const Map<String, String> _kSecArt = {
  'harmony': '💞',
  'circle': '💬',
  'glow': '✨',
  'pochi': '💳',
};

extension _HomeBar on HomePageState {
  // ── The title's space ────────────────────────────────────────────────────

  Widget _sectionTitleZone(ColorScheme scheme) {
    return KeyedSubtree(
      key: _phoneTitleKey,
      child: _sectionTitleZoneInner(scheme),
    );
  }

  Widget _sectionTitleZoneInner(ColorScheme scheme) {
    return ValueListenableBuilder<bool>(
      valueListenable: slowNetwork,
      builder: (context, slow, _) => ValueListenableBuilder<String?>(
        valueListenable: appBusy.majorLabel,
        builder: (context, busy, _) => ValueListenableBuilder<String?>(
        valueListenable: TitleLend.text,
        builder: (context, hint, _) {
          // What borrows the space, strongest first: the network, then a
          // short note, then a background task's line. Nothing → the
          // section's title.
          late final Object id;
          late final _TitleKind kind;
          late final Widget words;
          String label = '';
          bool lead = false;
          VoidCallback? noteTap;
          if (!_serverReachable) {
            id = 'net-off-$_isGoingOnline';
            kind = _TitleKind.net;
            label = _isGoingOnline ? 'Connecting…' : 'Offline · tap to retry';
            lead = true;
            words = _noteWords(scheme, label,
                icon: _isGoingOnline ? null : Icons.wifi_off_rounded,
                spin: _isGoingOnline);
            noteTap = _goOnline;
          } else if (slow) {
            id = 'net-slow';
            kind = _TitleKind.net;
            label = 'Slow network';
            lead = true;
            words = _noteWords(scheme, label, spin: true);
          } else if (_backOnline) {
            id = 'net-back';
            kind = _TitleKind.net;
            label = 'Back online';
            lead = true;
            words = _noteWords(scheme, label,
                icon: Icons.check_rounded, color: const Color(0xFF2FA84F));
          } else if (hint != null) {
            id = 'hint-$hint';
            kind = TitleLend.ending ? _TitleKind.ending : _TitleKind.note;
            label = hint;
            lead = TitleLend.success;
            words = _noteWords(scheme, hint,
                icon: TitleLend.success ? Icons.check_rounded : null);
            noteTap = TitleLend.clear; // a tap sends it away
          } else if (busy != null && appBusy.major.value > 0) {
            id = 'busy-$busy';
            kind = _TitleKind.busy;
            label = busy;
            lead = true;
            words = _noteWords(scheme, busy, spin: true);
          } else {
            id = 'sec-$_friendLayer';
            kind = _TitleKind.section;
            words = _secWords(scheme, _friendLayer);
          }
          final section = kind == _TitleKind.section;
          final capsule = _TitleCapsule(
            id: id,
            kind: kind,
            width: section
                ? _kTitleChipWidth
                : _noteWidth(context, label, lead: lead),
            forward: _layerForward,
            chevronOpen: _hubShown,
            child: words,
          );
          return Row(children: [
            // Live moments (Listen Together, a minimised call), then the
            // title (or its note) at the right, beside ⋮.
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: _liveCapsules(context),
              ),
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 210),
              child: Align(
                alignment: Alignment.centerRight,
                widthFactor: 1,
                child: _titleTap(scheme,
                    section: section,
                    noteTap: noteTap,
                    child: section && _barDrag != 0
                        ? _titlePeek(scheme)
                        : capsule),
              ),
            ),
          ]);
        },
      ),
      ),
    );
  }

  /// The words of a section's title: its icon and name, in quiet grey ink
  /// (never the section's colour, so it doesn't compete with the name).
  Widget _secWords(ColorScheme scheme, String layer) {
    final ink = scheme.onSurfaceVariant;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(_kSecIcon[layer], size: 14, color: ink),
      const SizedBox(width: 6),
      Text(_kSecLabel[layer] ?? '',
          maxLines: 1,
          style:
              TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: ink)),
    ]);
  }

  /// A note's words (the network, a short "Copied", a task's line): no
  /// frame of its own — it stands free where the title was.
  Widget _noteWords(ColorScheme scheme, String label,
      {IconData? icon, Color? color, bool spin = false}) {
    final ink = color ?? scheme.onSurfaceVariant;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (spin)
        SizedBox(
          width: 12,
          height: 12,
          child: CircularProgressIndicator(strokeWidth: 1.6, color: ink),
        )
      else if (icon != null)
        Icon(icon, size: 14, color: ink),
      if (spin || icon != null) const SizedBox(width: 6),
      Text(label,
          maxLines: 1,
          style: TextStyle(
              fontSize: 12.5, fontWeight: FontWeight.w600, color: ink)),
    ]);
  }

  /// A note's own width (so the capsule can ease to it): its words, its
  /// icon, a little air.
  double _noteWidth(BuildContext context, String label, {bool lead = false}) {
    final tp = TextPainter(
      text: TextSpan(
          text: label,
          style: DefaultTextStyle.of(context)
              .style
              .merge(const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
      maxLines: 1,
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final w = tp.width + (lead ? 20 : 0) + 12;
    tp.dispose();
    return w.clamp(40.0, 200.0);
  }

  /// The title's spot as one button: a section's pill opens the four cards
  /// (hold: back to the last section); a note is tapped away (Offline:
  /// tap to retry).
  Widget _titleTap(ColorScheme scheme,
      {required bool section, VoidCallback? noteTap, required Widget child}) {
    final layers = HomePageState._kLayers;
    final i = layers.indexOf(_friendLayer);
    final prev = _kSecLabel[_prevLayer] ?? '';
    return Tooltip(
      // A note only says what a tap does when a tap does something.
      message: !section
          ? (noteTap == null
              ? ''
              : noteTap == _goOnline
                  ? 'Tap to retry'
                  : 'Tap to dismiss')
          : _prevLayer != _friendLayer
              ? 'Tap: all sections · Hold: back to $prev'
              : 'Tap: all sections · Swipe the bar: the next one',
      waitDuration: const Duration(milliseconds: 900),
      child: Semantics(
        button: true,
        label: section
            ? '${_kSecLabel[_friendLayer]}, section ${i + 1} of '
                '${layers.length}. Double-tap for all sections'
            : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: section ? _toggleHub : noteTap,
          onLongPress: section
              ? () {
                  Haptics.tab();
                  _jumpBack();
                }
              : null,
          child: child,
        ),
      ),
    );
  }

  /// While the bar is dragged: the section's pill, and the next one
  /// peeking in from the side.
  Widget _titlePeek(ColorScheme scheme) {
    final dx = _barDrag;
    final layers = HomePageState._kLayers;
    final i = layers.indexOf(_friendLayer);
    final to = dx < 0 ? i + 1 : i - 1;
    final has = to >= 0 && to < layers.length;
    return ClipRect(
      child: Stack(alignment: Alignment.center, children: [
        Transform.translate(
          offset: Offset(dx * 0.8, 0),
          child: Opacity(
            opacity: (1 - dx.abs() / 200).clamp(0.2, 1.0),
            child: _titleChip(scheme, _friendLayer),
          ),
        ),
        if (has && dx.abs() > 8)
          Transform.translate(
            // A full pill's width away, so the two never overlap.
            offset: Offset(
                (dx < 0 ? 1 : -1) * (_kTitleChipWidth + 8) + dx * 0.8, 0),
            child: Opacity(
              opacity: (dx.abs() / 120).clamp(0.0, 1.0) * 0.9,
              child: _titleChip(scheme, layers[to]),
            ),
          ),
      ]),
    );
  }

  /// A still pill (the drag peek): the same look as the title capsule.
  Widget _titleChip(ColorScheme scheme, String layer) {
    return Container(
      width: _kTitleChipWidth,
      height: 28,
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.onSurface.withValues(alpha: 0.08)),
      ),
      child: Stack(children: [
        Padding(
          padding: const EdgeInsets.only(left: 6, right: 21),
          child: Center(
            child: FittedBox(
                fit: BoxFit.scaleDown, child: _secWords(scheme, layer)),
          ),
        ),
        Positioned(
          right: 5,
          top: 0,
          bottom: 0,
          child: Icon(Icons.expand_more_rounded,
              size: 16,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
        ),
      ]),
    );
  }

  // ── One + per section ───────────────────────────────────────────────────

  /// The section's "make something new": a new space in Harmony, a friend
  /// in Circle, a status from Glow. (The Wallet Diary has its own entry box,
  /// so no + there.) Null when the section has none.
  (IconData, String, VoidCallback)? get _plusAction => switch (_friendLayer) {
        'harmony' => (Icons.favorite_rounded, 'New space', _newSpaceFlow),
        'circle' => (Icons.person_add_alt_1_rounded, 'Add a friend',
            _showAddFriend),
        'glow' => (Icons.edit_note_rounded, 'Post a status',
            _showQuickStatusSheet),
        _ => null,
      };

  /// Phones: the + in the same corner on every section's list, in quiet
  /// ink (never a colour that competes with the name). Reading down a list
  /// it shrinks to just +.
  Widget _sectionPlus(ColorScheme scheme, {required bool small}) {
    final a = _plusAction;
    if (a == null) return const SizedBox.shrink();
    final bg = scheme.onSurface;
    final fg = scheme.surface;
    return Tooltip(
      message: a.$2,
      child: Material(
        color: bg,
        elevation: 6,
        shadowColor: Colors.black45,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () {
            Haptics.tab();
            a.$3();
          },
          child: AnimatedPadding(
            duration: Motion.standard,
            curve: Curves.easeOutCubic,
            padding: EdgeInsets.fromLTRB(small ? 12 : 14, 11, small ? 12 : 16, 11),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.add_rounded, size: 22, color: fg),
              AnimatedSize(
                duration: Motion.standard,
                curve: Curves.easeOutCubic,
                child: small
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: AnimatedSwitcher(
                          duration: Motion.quick,
                          child: Text(a.$2,
                              key: ValueKey(a.$2),
                              style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: fg)),
                        ),
                      ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  // ── Computers: the glance column ────────────────────────────────────────

  /// With the player hidden (the chat engine full screen) and room to
  /// spare, Harmony · Circle get a third, narrow column of things worth a
  /// glance, instead of empty width: what's playing (its controls, since
  /// the player is hidden), who's online, and today's Glow. Never the
  /// Wallet Diary's amounts.
  Widget _glancePane(ColorScheme scheme) {
    final np = ref.watch(nowPlayingProvider);
    final online = _serverReachable
        ? ref.watch(presenceProvider).onlineCount
        : 0;
    final glow = glowToday();
    Widget card({required String head, required Widget child, VoidCallback? onTap}) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Material(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(head,
                        style: TextStyle(
                            fontSize: 10.5,
                            letterSpacing: 1,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurfaceVariant)),
                    const SizedBox(height: 8),
                    child,
                  ],
                ),
              ),
            ),
          ),
        );
    return ListView(
      padding: const EdgeInsets.fromLTRB(0, 4, 4, 16),
      children: [
        if (np.track.isNotEmpty)
          card(
            head: 'NOW PLAYING',
            onTap: _toggleChatFullScreen, // back to the player
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(np.track,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface)),
                const SizedBox(height: 6),
                Row(children: [
                  IconButton(
                    tooltip: 'Previous',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.skip_previous_rounded),
                    onPressed: () => playbackBus.onPrev?.call(),
                  ),
                  IconButton(
                    tooltip: np.playing ? 'Pause' : 'Play',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(np.playing
                        ? Icons.pause_circle_filled_rounded
                        : Icons.play_circle_fill_rounded),
                    onPressed: () => playbackBus.onToggle?.call(),
                  ),
                  IconButton(
                    tooltip: 'Next',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.skip_next_rounded),
                    onPressed: () => playbackBus.onNext?.call(),
                  ),
                  const Spacer(),
                  Tooltip(
                    message: 'Show the player',
                    child: Icon(Icons.open_in_full_rounded,
                        size: 16, color: scheme.onSurfaceVariant),
                  ),
                ]),
              ],
            ),
          ),
        card(
          head: 'ONLINE NOW',
          child: Text(
              online > 0
                  ? '● $online ${online == 1 ? 'friend' : 'friends'} online'
                  : (_serverReachable ? 'No one right now' : 'Offline'),
              style: TextStyle(
                  fontSize: 13,
                  color: online > 0
                      ? const Color(0xFF2FA84F)
                      : scheme.onSurfaceVariant)),
        ),
        card(
          head: "TODAY'S GLOW",
          onTap: () => _hubGo('glow'),
          child: Text(glow.title.isNotEmpty ? glow.title : glow.text,
              maxLines: 6,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 13, height: 1.4, color: scheme.onSurface)),
        ),
      ],
    );
  }

  // ── The hub ──────────────────────────────────────────────────────────────

  /// Phones: the hub over the page, dropped down from the title. Tap
  /// outside (or Back) closes it; Back again leaves Ozily.
  Widget _hubLayer(ColorScheme scheme) {
    final open = _hubShown;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !open,
        child: Stack(children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: _closeHub,
              child: AnimatedOpacity(
                opacity: open ? 1 : 0,
                duration: Motion.standard,
                child: ColoredBox(
                    color: Colors.black.withValues(alpha: dark ? 0.55 : 0.22)),
              ),
            ),
          ),
          Positioned(
            top: 4,
            left: 10,
            right: 10,
            child: Align(
              // Computers: under the title, at most a comfortable width.
              alignment:
                  _phoneHeader ? Alignment.topCenter : Alignment.topLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxWidth: _phoneHeader ? double.infinity : 880),
                child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              // (Never an overshooting curve here: its values pass 1, and
              // feeding those into another curve hangs the app — Flutter's
              // cubic curves search for x in 0…1 forever.)
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: ScaleTransition(
                  scale: Tween(begin: 0.86, end: 1.0).animate(anim),
                  alignment: Alignment.topCenter,
                  child: child,
                ),
              ),
              child: open
                  ? KeyedSubtree(
                      key: const ValueKey('hub'), child: _hubPanel(scheme))
                  : const SizedBox.shrink(key: ValueKey('no-hub')),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _hubPanel(ColorScheme scheme) {
    final np = ref.watch(nowPlayingProvider);
    final unread = _circleBadge();
    final waiting = _harmonyBadge();
    final online = _serverReachable ? ref.watch(presenceProvider).onlineCount : 0;
    final newStories =
        _storyGroups.where((g) => !g.isMe && g.hasUnseen).length;
    final spaces = _spaces.length;
    final white = Colors.white.withValues(alpha: 0.92);
    TextStyle line([double size = 11.5]) =>
        TextStyle(fontSize: size, color: white, height: 1.35);
    TextStyle big() => const TextStyle(
        fontSize: 18, fontWeight: FontWeight.w800, color: Colors.white);
    return Material(
      color: scheme.surface,
      elevation: 12,
      shadowColor: Colors.black54,
      borderRadius: BorderRadius.circular(22),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          // Search everything: chats, people and spaces in one place.
          // (Computers already have it in the header, always in view.)
          if (_phoneHeader) InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () {
              _closeHub();
              _openDeepSearch();
            },
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: scheme.onSurface.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(14),
                border:
                    Border.all(color: scheme.onSurface.withValues(alpha: 0.1)),
              ),
              child: Row(children: [
                Icon(Icons.search_rounded,
                    size: 19, color: scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Text('Search everything',
                    style: TextStyle(
                        fontSize: 13.5, color: scheme.onSurfaceVariant)),
                const Spacer(),
                Flexible(
                  child: Text('chats · people · spaces',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 10.5,
                          color: scheme.onSurfaceVariant
                              .withValues(alpha: 0.75))),
                ),
              ]),
            ),
          ),
          if (_phoneHeader) const SizedBox(height: 10),
          LayoutBuilder(builder: (context, box) {
          final cards = <Widget>[
            _hubCard(scheme, 'harmony', 0,
                badge: waiting,
                live: [
                  Text(
                      spaces == 0
                          ? 'Your closest, in tune'
                          : '$spaces ${spaces == 1 ? 'space' : 'spaces'}',
                      style: line()),
                  if (np.playing && np.track.isNotEmpty)
                    Text('♪ ${np.track}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: line(10.5)),
                ]),
            _hubCard(scheme, 'circle', 1, live: [
              Text(unread > 0 ? '$unread unread' : 'All caught up',
                  style: big()),
              if (online > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('● $online online', style: line()),
                ),
            ]),
            _hubCard(scheme, 'glow', 2, live: [
              Text(
                  newStories > 0
                      ? '$newStories new ${newStories == 1 ? 'story' : 'stories'}'
                      : 'Moments & stories',
                  style: line()),
            ]),
            // Never the amounts here: the Wallet Diary is private (and
            // opens behind its lock when one is set).
            _hubCard(scheme, 'pochi', 3, live: [
              Text('Your money diary', style: line()),
            ]),
          ];
          const gap = SizedBox(width: 10);
          // Wide (a computer): one row of four. Narrow: two by two.
          if (box.maxWidth >= 600) {
            return Row(children: [
              cards[0], gap, cards[1], gap, cards[2], gap, cards[3],
            ]);
          }
          return Column(children: [
            Row(children: [cards[0], gap, cards[1]]),
            const SizedBox(height: 10),
            Row(children: [cards[2], gap, cards[3]]),
          ]);
          }),
          if (!_phoneHeader)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                  'Ctrl+1–4 a section · Ctrl+Tab the next · Alt+← back · '
                  'right-click a card for its quick actions · Esc to close',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 10.5, color: scheme.onSurfaceVariant)),
            ),
        ]),
      ),
    );
  }

  // ── Computers: the chat engine's header ─────────────────────────────────

  /// The section's title in the chat engine's header (click: the hub), lent
  /// for a moment to short notes like on phones. (The network's state has
  /// its own chip at the header's right on computers.)
  Widget _deskTitleZone(ColorScheme scheme) {
    return KeyedSubtree(
      key: _deskTitleKey,
      child: _deskTitleZoneInner(scheme),
    );
  }

  Widget _deskTitleZoneInner(ColorScheme scheme) {
    return ValueListenableBuilder<String?>(
      valueListenable: appBusy.majorLabel,
      builder: (context, busyLabel, _) => ValueListenableBuilder<String?>(
      valueListenable: TitleLend.text,
      builder: (context, hintText, _) {
      // A short note first (a moment), then a background task's line.
      final busy = hintText == null &&
          busyLabel != null &&
          appBusy.major.value > 0;
      // Harmony and Circle share the engine as two columns, each already
      // named — their title is just their two icons. (In the two-column
      // page, the list is ONE section: its own name.)
      final pair = !_deskSplit &&
          (_friendLayer == 'harmony' || _friendLayer == 'circle');
      late final Object id;
      late final _TitleKind kind;
      late final Widget words;
      String label = '';
      bool lead = false;
      if (hintText != null) {
        id = 'hint-$hintText';
        kind = TitleLend.ending ? _TitleKind.ending : _TitleKind.note;
        label = hintText;
        lead = TitleLend.success;
        words = _noteWords(scheme, hintText,
            icon: TitleLend.success ? Icons.check_rounded : null);
      } else if (busy) {
        id = 'busy-$busyLabel';
        kind = _TitleKind.busy;
        label = busyLabel;
        lead = true;
        words = _noteWords(scheme, label, spin: true);
      } else {
        id = pair ? 'desk-pair' : 'desk-$_friendLayer';
        kind = _TitleKind.section;
        final ink = scheme.onSurfaceVariant;
        words = pair
            ? Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(_kSecIcon['harmony'], size: 15, color: ink),
                Text('  ·  ', style: TextStyle(fontSize: 13, color: ink)),
                Icon(_kSecIcon['circle'], size: 15, color: ink),
              ])
            : _secWords(scheme, _friendLayer);
      }
      final section = kind == _TitleKind.section;
      return Tooltip(
        message: !section
            ? (hintText != null ? 'Click to dismiss' : '')
            : pair
                ? 'Harmony and Circle · all sections (Ctrl+1–4)'
                : 'All sections (Ctrl+1–4) · Alt+← back',
        waitDuration: const Duration(milliseconds: 700),
        child: MouseRegion(
          cursor: section || hintText != null
              ? SystemMouseCursors.click
              : MouseCursor.defer,
          child: GestureDetector(
            onTap: section ? _toggleHub : (hintText != null ? TitleLend.clear : null),
            child: _TitleCapsule(
              id: id,
              kind: kind,
              width: section
                  ? _kTitleChipWidth
                  : _noteWidth(context, label, lead: lead),
              forward: _layerForward,
              chevronOpen: _hubShown,
              child: words,
            ),
          ),
        ),
      );
      },
      ),
    );
  }

  /// Search everything, always in view in the chat engine's header
  /// (Ctrl+K from anywhere).
  Widget _deskSearchField(ColorScheme scheme) {
    final ink = scheme.onSurfaceVariant;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380, minWidth: 120),
      child: Material(
        color: scheme.onSurface.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            _closeHub();
            _openDeepSearch();
          },
          child: Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border:
                  Border.all(color: scheme.onSurface.withValues(alpha: 0.09)),
            ),
            child: Row(children: [
              Icon(Icons.search_rounded, size: 18, color: ink),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Search everything',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: ink)),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(5),
                  border:
                      Border.all(color: ink.withValues(alpha: 0.35)),
                ),
                child: Text(
                    defaultTargetPlatform == TargetPlatform.macOS
                        ? '⌘ K'
                        : 'Ctrl K',
                    style: TextStyle(fontSize: 10.5, color: ink)),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _hubCard(ColorScheme scheme, String layer, int order,
      {required List<Widget> live, int badge = 0}) {
    final current = layer == _friendLayer;
    final fill = _kSecFill[layer]!;
    return Expanded(
      child: TweenAnimationBuilder<double>(
        // The cards rise in one after another.
        tween: Tween(begin: 0, end: 1),
        duration: Duration(milliseconds: 260 + order * 60),
        curve: Curves.easeOutBack,
        builder: (context, t, child) => Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
              offset: Offset(0, 14 * (1 - t)), child: child),
        ),
        child: Semantics(
          button: true,
          label: '${_kSecLabel[layer]}. Hold for quick actions',
          child: GestureDetector(
            onTap: () => _hubGo(layer),
            onLongPress: () {
              Haptics.tab();
              _hubQuick(layer);
            },
            onSecondaryTapUp: (d) => _hubQuick(layer, at: d.globalPosition),
            child: Container(
              height: 132,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: fill,
                ),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                    color: current ? Colors.white : Colors.transparent,
                    width: 2),
              ),
              child: Stack(children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_kSecLabel[layer] ?? '',
                        style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: Colors.white)),
                    const SizedBox(height: 6),
                    ...live,
                  ],
                ),
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: _HubArt(art: _kSecArt[layer]!, kind: order),
                ),
                if (badge > 0)
                  Positioned(
                    right: 0,
                    top: 0,
                    child: Container(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Text(badge > 99 ? '99+' : '$badge',
                          style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF1D1A1B))),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  /// Hold a hub card: that section's quick actions.
  void _hubQuick(String layer, {Offset? at}) {
    final primary = _primarySpace;
    final actions = <(IconData, String, VoidCallback)>[
      if (layer == 'harmony' && primary != null)
        (Icons.favorite_rounded, 'Open Our Space', () => _openSpace(primary)),
      if (layer == 'harmony' || layer == 'glow')
        (Icons.edit_note_rounded, 'Set a status', _showQuickStatusSheet),
      if (layer == 'circle') ...[
        (Icons.person_add_alt_1_rounded, 'Add a friend', _showAddFriend),
        (Icons.contacts_rounded, 'Find friends in my contacts',
            () => _findFriendsFromContacts()),
        (Icons.groups_rounded, 'Groups', () async {
          final conv = await showAppPopup<Map<String, dynamic>>(
              context, const GroupsScreen(),
              avatarFlight: true);
          if (conv != null && mounted) openGroupInPanel(conv);
        }),
      ],
      (_kSecIcon[layer]!, 'Open ${_kSecLabel[layer]}', () => _hubGo(layer)),
    ];
    _closeHub();
    if (at != null) {
      // Computers (right-click): a small menu right at the pointer.
      showMenu<int>(
        context: context,
        position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
        items: [
          for (var k = 0; k < actions.length; k++)
            PopupMenuItem<int>(
              value: k,
              child: Row(children: [
                Icon(actions[k].$1, size: 18),
                const SizedBox(width: 10),
                Text(actions[k].$2),
              ]),
            ),
        ],
      ).then((k) {
        if (k != null && mounted) actions[k].$3();
      });
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text((_kSecLabel[layer] ?? '').toUpperCase(),
                  style: TextStyle(
                      fontSize: 11,
                      letterSpacing: 1,
                      fontWeight: FontWeight.w700,
                      color: Theme.of(sheet).colorScheme.onSurfaceVariant)),
            ),
          ),
          for (final a in actions)
            ListTile(
              leading: Icon(a.$1),
              title: Text(a.$2),
              onTap: () {
                Navigator.pop(sheet);
                a.$3();
              },
            ),
          const SizedBox(height: 6),
        ]),
      ),
    );
  }
}

/// A hub card's picture, moving for its section: Harmony's heart beats,
/// Circle's bubble bobs, Glow's sparkle twinkles, the wallet card turns.
/// Still when the phone asks for less motion.
class _HubArt extends StatefulWidget {
  const _HubArt({required this.art, required this.kind});

  final String art;
  final int kind;

  @override
  State<_HubArt> createState() => _HubArtState();
}

class _HubArtState extends State<_HubArt> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this,
      duration: Duration(
          milliseconds: const [1300, 1400, 1800, 2200][widget.kind % 4]));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final art = Text(widget.art, style: const TextStyle(fontSize: 30));
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        final t = _c.value;
        switch (widget.kind % 4) {
          case 0: // a heartbeat: two beats, then rest
            final s = t < 0.2
                ? 1 + 0.18 * sin(t / 0.2 * pi)
                : t < 0.45
                    ? 1 + 0.1 * sin((t - 0.2) / 0.25 * pi)
                    : 1.0;
            return Transform.scale(scale: s, child: child);
          case 1: // bobbing
            return Transform.translate(
                offset: Offset(0, -6 * sin(t * pi)), child: child);
          case 2: // twinkling
            return Transform.rotate(
                angle: 0.3 * sin(t * 2 * pi),
                child: Transform.scale(
                    scale: 1 + 0.12 * sin(t * pi), child: child));
          default: // the card rocking gently, like a coin set down
            // (No 3D turn: a perspective flip passes through edge-on,
            // which some desktop renderers handle badly.)
            return Transform.rotate(
                angle: 0.18 * sin(t * 2 * pi), child: child);
        }
      },
      child: art,
    );
  }
}

// ── The title capsule ──────────────────────────────────────────────────────

/// What sits in the title's spot, and how it got there.
enum _TitleKind { section, note, net, busy, ending }

/// One shape for the section title and every short note. It never leaves:
/// for a section its pill frame shows and its words roll inside it (up to
/// the next section, down to the one before); for a note the frame melts
/// away while it eases to the note's own width, and the words slide
/// sideways (out left, in from the right; the reverse coming back). The old
/// words are always gone before the new ones come, so they never meet.
/// One plain curve per move — never an overshooting one fed into another.
class _TitleCapsule extends StatefulWidget {
  const _TitleCapsule({
    required this.id,
    required this.kind,
    required this.child,
    required this.width,
    this.forward = true,
    this.chevronOpen = false,
  });

  /// Who is shown (a section, or a note's words): a change of id plays the
  /// move.
  final Object id;
  final _TitleKind kind;
  final Widget child;
  final double width;

  /// For sections: going on to a later section (roll up) or back (down).
  final bool forward;

  /// The four cards are open: the ▾ turns over.
  final bool chevronOpen;

  @override
  State<_TitleCapsule> createState() => _TitleCapsuleState();
}

enum _Move { up, down, toNote, toPill, inPlace }

class _TitleCapsuleState extends State<_TitleCapsule>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 320), value: 1);
  Widget? _old;
  _Move _move = _Move.up;
  bool _pressed = false;

  bool get _framed => widget.kind == _TitleKind.section;

  @override
  void didUpdateWidget(_TitleCapsule old) {
    super.didUpdateWidget(old);
    if (old.id == widget.id) return;
    final wasSec = old.kind == _TitleKind.section;
    final isSec = widget.kind == _TitleKind.section;
    _move = wasSec && isSec
        ? (widget.forward ? _Move.up : _Move.down)
        : isSec
            ? _Move.toPill
            : wasSec
                ? _Move.toNote
                // Note to note: the same story going on (offline → back
                // online, a task → how it ended) changes in place; a new
                // note follows the last one in from the side.
                : (widget.kind == _TitleKind.ending ||
                        (old.kind == _TitleKind.net &&
                            widget.kind == _TitleKind.net))
                    ? _Move.inPlace
                    : _Move.toNote;
    _old = old.child;
    final calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _c.duration = Duration(milliseconds: calm ? 150 : 320);
    _c.forward(from: 0).whenCompleteOrCancel(() {
      if (mounted && _c.isCompleted) setState(() => _old = null);
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Widget _place(Widget child, {required bool leaving, required double t}) {
    final calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    // Leaving: the first ~42% of the time; arriving: from 40% to the end.
    final p = leaving
        ? Curves.easeIn.transform((t / 0.42).clamp(0.0, 1.0))
        : Curves.easeOut.transform(((t - 0.4) / 0.6).clamp(0.0, 1.0));
    final opacity = calm
        ? (leaving ? 1 - t : t)
        : (leaving ? 1 - p : p);
    if (opacity <= 0.001) return const SizedBox.shrink();
    Offset off = Offset.zero;
    double scale = 1;
    if (!calm) {
      final k = leaving ? p : 1 - p; // how far from rest
      switch (_move) {
        case _Move.up:
          off = Offset(0, (leaving ? -14 : 14) * k);
        case _Move.down:
          off = Offset(0, (leaving ? 14 : -14) * k);
        case _Move.toNote:
          off = Offset((leaving ? -28 : 28) * k, 0);
        case _Move.toPill:
          off = Offset((leaving ? 28 : -28) * k, 0);
        case _Move.inPlace:
          scale = leaving ? 1 + 0.04 * k : 1 - 0.08 * k;
      }
    }
    return Opacity(
      opacity: opacity.clamp(0.0, 1.0),
      child: Transform.translate(
        offset: off,
        child: scale == 1 ? child : Transform.scale(scale: scale, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ink = scheme.onSurfaceVariant;
    final framed = _framed;
    final calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final morph = Duration(milliseconds: calm ? 150 : 320);
    Widget slot(Widget child) => Padding(
          // Room on the right for the pinned ▾ when it's a pill.
          padding: EdgeInsets.only(left: 6, right: framed ? 21 : 4),
          child: Center(
            child: FittedBox(fit: BoxFit.scaleDown, child: child),
          ),
        );
    return RepaintBoundary(
      child: Listener(
        onPointerDown: (_) {
          if (framed) setState(() => _pressed = true);
        },
        onPointerUp: (_) => setState(() => _pressed = false),
        onPointerCancel: (_) => setState(() => _pressed = false),
        child: AnimatedScale(
          scale: _pressed ? 0.95 : 1,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: morph,
            curve: Curves.easeInOutCubic,
            width: widget.width,
            height: 28,
            decoration: BoxDecoration(
              color: framed
                  ? scheme.onSurface.withValues(alpha: 0.05)
                  : scheme.onSurface.withValues(alpha: 0),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: framed
                      ? scheme.onSurface.withValues(alpha: 0.08)
                      : scheme.onSurface.withValues(alpha: 0)),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedBuilder(
                    animation: _c,
                    builder: (context, _) {
                      final t = _c.value;
                      return Stack(fit: StackFit.expand, children: [
                        if (_old != null && t < 1)
                          _place(slot(_old!), leaving: true, t: t),
                        _place(slot(widget.child), leaving: false, t: t),
                      ]);
                    },
                  ),
                  // The ▾ stays pinned at the right; it never rolls. It
                  // fades away with the frame for a note, and turns over
                  // while the four cards are open.
                  Positioned(
                    right: 5,
                    top: 0,
                    bottom: 0,
                    child: AnimatedOpacity(
                      opacity: framed ? 0.7 : 0,
                      duration: morph,
                      child: AnimatedRotation(
                        turns: widget.chevronOpen ? 0.5 : 0,
                        duration: const Duration(milliseconds: 280),
                        curve: Curves.easeOutCubic,
                        child: Icon(Icons.expand_more_rounded,
                            size: 16, color: ink),
                      ),
                    ),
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
