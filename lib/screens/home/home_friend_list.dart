part of '../home_page.dart';

// The friend/chat list surface: the two-column (desktop) + single-stack
// (mobile) list, the Our Space hero + Your Spaces chips, the share banner,
// and the conversation tiles. Split out of home_page.dart as a private
// extension on HomePageState (a `part`, so it shares the library's imports
// and reaches every private field/method). Pure code-movement, no behaviour
// change. None of these methods call setState directly (mutations delegate to
// HomePageState methods), so the extension never touches @protected members.

extension _HomeFriendListView on HomePageState {
  Widget _buildFriendList(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textColor = scheme.onSurface;

    // Groups and DMs share one unified chat list (WhatsApp-style). Each item
    // carries is_group so the builder picks the right row.
    final combined = <Map<String, dynamic>>[
      ..._filteredGroups,
      ..._filteredFriends,
    ];
    // Order by MOST-RECENT activity, not group-first — a group must not pin
    // above a DM that has a newer message. Conversations with no messages yet
    // (no timestamp) fall to the bottom; ties break by name for a stable order
    // that doesn't reshuffle on every rebuild.
    int lastMillis(Map<String, dynamic> m) {
      final s = (m['last_timestamp'] ?? '').toString().trim();
      if (s.isEmpty) return 0;
      final dt = DateTime.tryParse(s);
      if (dt == null) return 0;
      // Timestamps arrive in TWO shapes: groups send tz-aware ISO
      // ("…T09:24:33+00:00"); DMs send a NAIVE "YYYY-MM-DD HH:MM" (UTC wall-
      // clock, no zone). Dart reads a no-zone string as LOCAL time, which shifts
      // DMs by the device's UTC offset and lets groups float above DMs that are
      // actually newer. If the string carried no zone, read it as UTC so both
      // sort on the same absolute scale.
      final hasZone = s.endsWith('Z') || _zoneTail.hasMatch(s);
      final norm = hasZone
          ? dt
          : DateTime.utc(dt.year, dt.month, dt.day, dt.hour, dt.minute,
              dt.second, dt.millisecond);
      return norm.millisecondsSinceEpoch;
    }
    String nameKey(Map<String, dynamic> m) => (m['is_group'] == true
            ? (m['title'] ?? '')
            : ContactNames.instance.displayName(
                of: m, registered: (m['username'] ?? '').toString()))
        .toString()
        .toLowerCase();
    // Each chat's keys worked out ONCE (this runs on every rebuild of the
    // list; the sort compares each chat many times — reading its time and
    // name afresh on every comparison was the list's biggest cost).
    final keyed = [
      for (final m in combined)
        (_pinnedChats.indexOf(_pinKeyOf(m)), lastMillis(m), m),
    ];
    final names = Map<Map<String, dynamic>, String>.identity();
    String nameOf(Map<String, dynamic> m) => names[m] ??= nameKey(m);
    keyed.sort((a, b) {
      // Pinned chats ride on top (in the order they were pinned), then
      // everything else by recency.
      final pa = a.$1, pb = b.$1;
      if (pa != -1 || pb != -1) {
        if (pa == -1) return 1;
        if (pb == -1) return -1;
        return pa.compareTo(pb);
      }
      final byTime = b.$2.compareTo(a.$2);
      return byTime != 0 ? byTime : nameOf(a.$3).compareTo(nameOf(b.$3));
    });
    combined
      ..clear()
      ..addAll([for (final k in keyed) k.$3]);

    // "Listening now" zone: friends currently playing music rise to the top,
    // everyone else drops to "Your circle" (presence over recency — the seed of
    // Concept 05). When nobody's listening, this collapses to the plain list.
    // Read steadily: a friend joins the zone once their song holds, and
    // stays through a quick pause / the next song — rows don't hop
    // between zones on every flicker.
    final steady = SteadyListening.instance;
    final listening = <Map<String, dynamic>>[];
    final rest = <Map<String, dynamic>>[];
    for (final m in combined) {
      final id = m['is_group'] != true ? (m['id'] as num?)?.toInt() : null;
      if (id != null && steady.trackFor(id) != null) {
        listening.add(m);
      } else {
        rest.add(m);
      }
    }
    // The friend page is split into two named layers (the "branches" of the
    // friend list — like we branched the monolith file):
    //   • HARMONY  — Our Space hero → Your Spaces chips → Live Room. The
    //     presence/togetherness side. Shows an empty-state prompt when the user
    //     has pinned no bonds yet, so the column is never an ambiguous blank.
    //   • CIRCLE   — Status & Stories → Listening now → Your circle. The people
    //     & conversation side, where time-sensitive unread lives.
    // Desktop shows both side by side; mobile shows one at a time via the
    // header pills. Spaces are filtered by the HARMONY contextual search box
    // (_spaceQuery) — always applied, since on desktop both columns' searches
    // are live at once.
    final spaceQ = _spaceQuery;
    final visibleSpaces = spaceQ.isEmpty
        ? _spaces
        : _spaces
            .where((s) => looseMatch(spaceSearchText(s, _myUserId), spaceQ))
            .toList();
    Map<String, dynamic>? hero;
    if (spaceQ.isEmpty) {
      hero = _primarySpace;
    } else {
      for (final s in visibleSpaces) {
        if (s['is_primary'] == true) {
          hero = s;
          break;
        }
      }
      hero ??= visibleSpaces.isNotEmpty ? visibleSpaces.first : null;
    }
    final harmonyEntries = <Map<String, dynamic>>[];
    if (hero != null) {
      final heroSpace = hero;
      harmonyEntries.add({'kind': 'ourspace', 'space': heroSpace});
      final others =
          visibleSpaces.where((s) => !identical(s, heroSpace)).toList();
      harmonyEntries.add({'kind': 'spacechips', 'others': others});
      // Filtering: carry the words into the full search (as typed).
      if (spaceQ.length >= 2) {
        harmonyEntries
            .add({'kind': 'searchbridge', 'q': _spaceSearchCtrl.text.trim()});
      }
    } else if (spaceQ.isNotEmpty) {
      // Nothing matched: no "pin a bond" invitation — offer the full
      // search instead (from 2 letters, where it starts searching).
      if (spaceQ.length >= 2) {
        harmonyEntries
            .add({'kind': 'searchbridge', 'q': _spaceSearchCtrl.text.trim()});
      }
    } else {
      harmonyEntries.add({'kind': 'nospaces'});
    }
    harmonyEntries.add({'kind': 'liveroom'});

    final circleEntries = <Map<String, dynamic>>[];
    // Story circles ("friend status" + Your story). A header keeps the row from
    // reading as orphaned.
    if (_myUserId != null) {
      circleEntries.add({'kind': 'header', 'label': 'Status & Stories'});
      circleEntries.add({'kind': 'stories'});
    }
    if (listening.isNotEmpty) {
      circleEntries.add({
        'kind': 'header',
        'label': 'Listening now',
        'count': listening.length,
      });
      for (final m in listening) {
        circleEntries.add({'kind': 'tile', 'item': m});
      }
    }
    // "Your circle" always heads the main conversation list (even when nobody is
    // listening), so the quiet list is never an unlabelled block.
    if (rest.isNotEmpty) {
      circleEntries.add({'kind': 'header', 'label': 'Your circle'});
    }
    for (final m in rest) {
      circleEntries.add({'kind': 'tile', 'item': m});
    }

    return GestureDetector(
      // Tap anywhere that isn't the search field (or a tile/button) → drop
      // focus, so a search box never lingers with its "active" accent border.
      // Translucent so it only catches taps on empty space; tiles/buttons still
      // win their own taps. Works on both mobile and desktop.
      behavior: HitTestBehavior.translucent,
      onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
      child: Column(
        key: const ValueKey('friendList'),
        children: [
          if (_isSharing) _buildShareBanner(scheme),
          if (_incomingBondRequests.isNotEmpty)
            _buildBondRequestsBanner(scheme),
          Expanded(
            child: SkeletonGate(
 loading: _isLoadingFriends,
 skeleton: const SkeletonList(trailing: true),
 child: LayoutBuilder(
                    builder: (context, constraints) {
                      // Two columns as soon as there's more than phone-ish
                      // width, so both layers show at once. Only true phone
                      // widths — or the panel narrowed by the music pane — use
                      // the single layer + header pills.
                      final wide = constraints.maxWidth >= 600;
                      // Harmony · Circle · Glow switch with the SAME
                      // transition as Circle's sections (Appearance →
                      // Section transitions), coming from the side each
                      // layer lives on — so every move inside the chat
                      // screen feels alike, none snapping, none "special".
                      final layerKey = _panelLayer || _harmonyFull
                          ? _friendLayer
                          : (wide ? 'columns' : _friendLayer);
                      final switched = SectionSwitch(
                        key: _layerBoxKey,
                        forward: _layerForward,
                        rippleFrom: _layerRippleFrom,
                        child: KeyedSubtree(
                          key: ValueKey('layer-$layerKey'),
                          child: _layerBody(harmonyEntries, circleEntries,
                              combined, scheme, textColor, wide),
                        ),
                      );
                      // A quiet painted room behind the lists (like the
                      // Listen Together room) — on a big screen a short
                      // list no longer sits on a glaring white sheet.
                      // Static, so pages slide over it.
                      final backdrop = Positioned.fill(
                        // Follows the open page: Harmony's hearts, Circle's
                        // section (status rings · record · bubbles), Glow's
                        // light; desktop paints each column its own.
                        child: AmbientBackdrop(
                          motif: _panelLayer
                              ? AmbientMotif.glow
                              : wide || _friendLayer == 'harmony'
                                  ? AmbientMotif.harmony
                                  : circleMotif(_circleView),
                          right: !_panelLayer && !_harmonyFull && wide
                              ? circleMotif(_circleView)
                              : null,
                        ),
                      );
                      if (wide) return Stack(children: [backdrop, switched]);
                      // Phones: the whole chat screen is one swipe path that
                      // follows the finger (see SectionSwipePath).
                      return Stack(children: [backdrop, SectionSwipePath(
                        current: switched,
                        hasNeighbor: (fwd) => _pathStep(fwd) != null,
                        neighbor: (fwd) {
                          final s = _pathStep(fwd);
                          return s == null
                              ? null
                              : _pathPage(s, harmonyEntries, circleEntries,
                                  scheme, textColor);
                        },
                        commit: (fwd) {
                          final s = _pathStep(fwd);
                          if (s != null) _goPathStep(s);
                        },
                      )]);
                    },
                  )),
          ),
        ],
      ),
    );
  }

  /// Where a swipe goes from here on the phone path — Harmony ← [All ·
  /// Status · Listening · Circle] → Glow; from Harmony / Glow it lands on
  /// Circle as I left it. Null past either end.
  String? _pathStep(bool forward) {
    if (_friendLayer == 'harmony') return forward ? 'circle' : null;
    if (_friendLayer == 'glow') return forward ? 'pochi' : 'circle';
    if (_friendLayer == 'pochi') return forward ? null : 'glow';
    final order = HomePageState.kCircleViews
        .where((k) => k != 'stories' || _myUserId != null)
        .toList();
    final i = order.indexOf(_circleView).clamp(0, order.length - 1);
    if (forward) return i >= order.length - 1 ? 'glow' : order[i + 1];
    return i <= 0 ? 'harmony' : order[i - 1];
  }

  /// That step's page, built as it will look (the one under the finger).
  Widget _pathPage(String step, List<Map<String, dynamic>> harmonyEntries,
      List<Map<String, dynamic>> circleEntries, ColorScheme scheme,
      Color textColor) {
    if (step == 'pochi') return _pochiLayer(preview: true);
    if (step == 'glow') {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: const GlowFeed(),
        ),
      );
    }
    if (step == 'harmony' || step == 'circle') {
      return _friendHubMobile(harmonyEntries, circleEntries, scheme, textColor,
          layer: step, neighbour: true);
    }
    return _friendHubMobile(harmonyEntries, circleEntries, scheme, textColor,
        layer: 'circle', view: step);
  }

  void _goPathStep(String step) {
    if (step == 'harmony' || step == 'glow' || step == 'circle' ||
        step == 'pochi') {
      _setFriendLayer(step);
      return;
    }
    _goCircleView(step);
  }

  /// Computers: Harmony's own page across the whole chat engine — your
  /// spaces (search, Our Space, Your Spaces) on the left, Listen Together
  /// on the right. (A Space opens over the page, so no chat column.)
  Widget _harmonyLanding(List<Map<String, dynamic>> entries,
      ColorScheme scheme, Color textColor) {
    final left = [for (final e in entries) if (e['kind'] != 'liveroom') e];
    final right = [for (final e in entries) if (e['kind'] == 'liveroom') e];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 6,
          child: _friendHubMobile(left, const [], scheme, textColor,
              layer: 'harmony'),
        ),
        VerticalDivider(
            width: 18,
            thickness: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.35)),
        Expanded(
          flex: 5,
          child: ListView.builder(
            // Level with the spaces' first card (below their search line).
            padding: const EdgeInsets.fromLTRB(6, 50, 6, 12),
            itemCount: right.length,
            itemBuilder: (_, i) =>
                _friendEntry(right, i, scheme, textColor),
          ),
        ),
      ],
    );
  }

  Widget _layerBody(
      List<Map<String, dynamic>> harmonyEntries,
      List<Map<String, dynamic>> circleEntries,
      List<Map<String, dynamic>> combined,
      ColorScheme scheme,
      Color textColor,
      bool wide) {
    // The layer is fixed NOW, when this page is made — not read again when
    // it rebuilds. While a transition runs the leaving page keeps rebuilding;
    // reading the live layer there turned the leaving Circle into Glow too,
    // so the wave wiped Glow over Glow (Circle's sections already worked
    // this way: their body takes its view up front).
    final layer = _friendLayer;
    return Builder(
                    builder: (context) {
                      // Wallet Diary (fourth layer) fills the panel too.
                      if (layer == 'pochi') return _pochiLayer();
                      // Glow (third layer) fills the panel on any width.
                      if (layer == 'glow') {
                        // Computers: the whole width (Glow lays out as its
                        // menu column beside the cards); phones: one
                        // comfortable column.
                        final feed = Center(
                          child: ConstrainedBox(
                            constraints:
                                BoxConstraints(maxWidth: wide ? 1240 : 720),
                            child: const GlowFeed(),
                          ),
                        );
                        // (On phones, swiping is the SectionSwipePath around it.)
                        return feed;
                      }
                      if (wide && layer == 'harmony' && _harmonyFull) {
                        return _harmonyLanding(
                            harmonyEntries, scheme, textColor);
                      }
                      if (wide) {
                        // Desktop: each column carries its OWN contextual search
                        // (inside _friendListWide) — spaces left, chats right —
                        // so search matches the column it sits under.
                        return _friendListWide(harmonyEntries, circleEntries,
                            combined, scheme, textColor);
                      }
                      // Narrow (mobile): only the active layer + its own
                      // contextual search; the Harmony/Circle switch pills live
                      // in the header. See home_hub.dart.
                      return _friendHubMobile(
                          harmonyEntries, circleEntries, scheme, textColor,
                          layer: layer);
                    },
    );
  }

  /// Wide (desktop / web) friend-list layout: the two named layers side by side
  /// — HARMONY (Our Space, Your Spaces, Live Room) on the left, CIRCLE (Stories,
  /// Listening now, Your circle) on the right — each under its own header, split
  /// by a hairline. Desktop has the room to show both at once, so there's no hub
  /// here; the wide screen surfaces conversations immediately AND keeps the
  /// spaces/rooms in view. Collapses to the single mobile stack below 600px.
  Widget _friendListWide(
      List<Map<String, dynamic>> harmonyEntries,
      List<Map<String, dynamic>> circleEntries,
      List<Map<String, dynamic>> combined,
      ColorScheme scheme,
      Color textColor) {
    // Desktop/web CIRCLE column uses the same space discipline as the mobile
    // hub: a collapsible Status & Stories tray, a HEIGHT-CAPPED "Listening now"
    // zone, and a pinned "Your circle" header above the scrolling chat list.
    // Split the circle entries into those two zones.
    final wideListening = <Map<String, dynamic>>[];
    final wideCircle = <Map<String, dynamic>>[];
    {
      var zone = '';
      for (final e in circleEntries) {
        if (e['kind'] == 'header') {
          final label = e['label'] as String? ?? '';
          zone = label == 'Listening now'
              ? 'listening'
              : label == 'Your circle'
                  ? 'circle'
                  : 'other';
          continue;
        }
        if (e['kind'] != 'tile') continue;
        (zone == 'listening' ? wideListening : wideCircle).add(e);
      }
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // LEFT — HARMONY: Our Space + Your Spaces + Live Room.
        Expanded(
          flex: 5,
          child: Column(
            children: [
              // The column's own small 🔍 turns this title line into the
              // spaces filter (no always-on box: the spaces move up).
              _layerColumnHeader(scheme, 'Harmony', Icons.favorite_rounded,
                  'your closest, in tune', _harmonyBadge(),
                  onRefresh: _onPullToRefresh,
                  onTitleTap: () => _scrollLayerToTop('harmony'),
                  onSearch: _openHarmonySearch,
                  searchTip: 'Search your spaces',
                  searching:
                      _harmonySearching || _spaceSearchCtrl.text.isNotEmpty,
                  searchBox: _columnFilterBox(
                    scheme,
                    controller: _spaceSearchCtrl,
                    focus: _harmonySearchFocus,
                    hint: 'Search your spaces…',
                    icon: Icons.favorite_rounded,
                    onChanged: _filterSpaces,
                    onClose: _closeHarmonySearch,
                  )),
              Expanded(
                child: ListView.builder(
                  // Back from a chat → right where I left the list.
                  key: const PageStorageKey<String>('wide-harmony-list'),
                  controller: _harmonyScroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  // Symmetric horizontal inset so the Our Space hero + Live Room
                  // cards float with EQUAL left/right margins on every platform
                  // (web included) — an asymmetric right-only pad left the web
                  // build's cards looking edge-shifted vs desktop/Android.
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  itemCount: harmonyEntries.length,
                  itemBuilder: (_, i) =>
                      _friendEntry(harmonyEntries, i, scheme, textColor),
                ),
              ),
            ],
          ),
        ),
        VerticalDivider(
          width: 17,
          thickness: 1,
          color: scheme.outlineVariant.withAlpha(60),
        ),
        // RIGHT — CIRCLE: Status & Stories + Listening now + Your circle.
        Expanded(
          flex: 6,
          child: Column(
            children: [
              // Circle's 🔍 sits in its title line too (beside ↻): the
              // title line becomes the search box for the open section,
              // and the switcher row keeps its room.
              _layerColumnHeader(scheme, 'Circle', Icons.forum_rounded,
                  'your people & chats', _circleBadge(),
                  onRefresh: _onPullToRefresh,
                  onTitleTap: () => _scrollLayerToTop('circle'),
                  // Only while I'm connected: offline, the count would be
                  // stale (the top row shows the offline badge instead).
                  online: _serverReachable
                      ? ref.watch(presenceProvider).onlineCount
                      : 0,
                  onSearch: _openCircleSearch,
                  // Says what it will search (the open section), like the
                  // box's hint, and the shortcut.
                  searchTip: '${switch (_circleView) {
                    'stories' => 'Search statuses',
                    'listening' => "Search who's listening",
                    _ => 'Search chats & people',
                  }}  (${defaultTargetPlatform == TargetPlatform.macOS ? '⌘F' : 'Ctrl+F'})',
                  searching: _circleSearching || _searchCtrl.text.isNotEmpty,
                  searchBox: _circleSearchBar(scheme, _circleView,
                      scheme.brightness == Brightness.dark)),
              // Status & Stories · Listening now · Your circle — sharing the
              // column, or one maximised to the full column height.
              ..._circleSections(wideListening, wideCircle, scheme, textColor,
                  wide: true),
            ],
          ),
        ),
        // Computers with the player hidden and room to spare: a glance
        // column instead of empty width.
        if (_isChatFullScreen && MediaQuery.sizeOf(context).width >= 1200) ...[
          const SizedBox(width: 12),
          SizedBox(width: 270, child: _glancePane(scheme)),
        ],
      ],
    );
  }

  /// The header atop each desktop layer column: an accent icon + the layer's
  /// flagship name + a soft one-line tagline + the same persistent badge the
  /// mobile hub uses.
  Widget _layerColumnHeader(ColorScheme scheme, String name, IconData icon,
      String tagline, int badge,
      {Future<void> Function()? onRefresh,
      VoidCallback? onTitleTap,
      VoidCallback? onSearch,
      String searchTip = 'Search',
      bool searching = false,
      Widget? searchBox,
      int online = 0}) {
    // One fixed height for both faces (title line / filter box), so opening
    // the filter never moves anything below it.
    final filterOpen = searching && searchBox != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 2, 6, 8),
      child: SizedBox(
        height: 38,
        // Both faces stay mounted and cross-fade (like the phone's Circle
        // row): the box keeps its text, and its one focus node / controller
        // is never attached twice, however fast it opens and closes.
        child: Stack(children: [
          _headerFace(
            visible: !filterOpen,
            from: const Offset(-0.04, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: _layerTitleRow(scheme, name, icon, tagline, badge,
                  online: online,
                  onRefresh: onRefresh,
                  onTitleTap: onTitleTap,
                  onSearch: onSearch,
                  searchTip: searchTip),
            ),
          ),
          if (searchBox != null)
            _headerFace(
              visible: filterOpen,
              from: const Offset(0.06, 0),
              child: searchBox,
            ),
        ]),
      ),
    );
  }

  /// One face of a column header: shown, or faded out of reach of taps,
  /// Tab focus and screen readers.
  Widget _headerFace(
      {required bool visible, required Offset from, required Widget child}) {
    const dur = Motion.standard;
    const curve = Curves.easeOutCubic;
    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !visible,
        child: ExcludeFocus(
          excluding: !visible,
          child: ExcludeSemantics(
            excluding: !visible,
            child: AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: dur,
              curve: curve,
              child: AnimatedSlide(
                offset: visible ? Offset.zero : from,
                duration: dur,
                curve: curve,
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The title line itself: icon + NAME + tagline, then the badge, the
  /// column's small 🔍 and ↻.
  Widget _layerTitleRow(ColorScheme scheme, String name, IconData icon,
      String tagline, int badge,
      {Future<void> Function()? onRefresh,
      VoidCallback? onTitleTap,
      VoidCallback? onSearch,
      String searchTip = 'Search',
      int online = 0}) {
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // Desktop twin of tapping the lit pill on a phone: the column's
              // name takes its list back to the top.
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onTitleTap,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  // Unread rides on the column's icon (like the badge on a
                  // phone's section pill), so the right side keeps one
                  // count only — the 👥 friends online — and never two
                  // look-alike chips side by side.
                  Stack(clipBehavior: Clip.none, children: [
                    Icon(icon, size: 17, color: accentInk(scheme)),
                    if (badge > 0)
                      Positioned(
                        top: -7,
                        right: -9,
                        child: Tooltip(
                          message: badge == 1
                              ? '1 unread message'
                              : '$badge unread messages',
                          child: Container(
                            constraints: const BoxConstraints(
                                minWidth: 15, minHeight: 15),
                            padding:
                                const EdgeInsets.symmetric(horizontal: 4),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: scheme.primary,
                              borderRadius: BorderRadius.circular(99),
                              border: Border.all(
                                  color: scheme.surface, width: 1.5),
                            ),
                            child: Text(
                              badge > 99 ? '99+' : '$badge',
                              style: TextStyle(
                                  color: scheme.onPrimary,
                                  fontSize: 9,
                                  height: 1.1,
                                  fontWeight: FontWeight.w800),
                            ),
                          ),
                        ),
                      ),
                  ]),
                  SizedBox(width: badge > 0 ? 12 : 8),
                  Text(
                    name.toUpperCase(),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.6,
                      color: scheme.onSurface,
                    ),
                  ),
                ]),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  tagline,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (online > 0) _onlineCountPill(online),
              if (onSearch != null) _columnLens(scheme, searchTip, onSearch),
              // Desktop has no pull-to-refresh gesture, so give each column a
              // manual reload. The icon spins while the reload runs so the tap
              // clearly registers (it looked dead before).
              if (onRefresh != null)
                _RefreshSpinButton(onRefresh: onRefresh, scheme: scheme),
            ],
          ),
          // (No hairline: the search pill / switcher right below already
          // separates the header from the list.)
        ],
    );
  }

  /// "● 3": how many of my people are online now, on the Circle column
  /// beside them (it used to be a wide chip in the top row).
  /// [floating]: the solid little badge on a phone's Circle pill corner
  /// (readable over the pill, no outer margin).
  Widget _onlineCountPill(int n, {bool floating = false, bool inline = false}) {
    const green = Color(0xFF2FA84F);
    return Tooltip(
      message: n == 1 ? '1 friend online now' : '$n friends online now',
      child: Container(
        margin: floating || inline ? null : const EdgeInsets.only(right: 4),
        padding: floating
            ? const EdgeInsets.symmetric(horizontal: 6, vertical: 1)
            : inline
                ? const EdgeInsets.symmetric(horizontal: 6, vertical: 1)
                : const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: floating ? green : green.withAlpha(30),
          borderRadius: BorderRadius.circular(Radii.lg),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          // People, not a dot: the header's lone green dot already means
          // "you're online" — this counts your friends who are.
          if (floating)
            Container(
              width: 5,
              height: 5,
              decoration: const BoxDecoration(
                  color: Colors.white, shape: BoxShape.circle),
            )
          else
            Icon(Icons.group_rounded, size: inline ? 12 : 13, color: green),
          const SizedBox(width: 4),
          Text('$n',
              style: TextStyle(
                  fontSize: floating || inline ? 10.5 : 11,
                  fontWeight: FontWeight.w800,
                  color: floating ? Colors.white : green)),
        ]),
      ),
    );
  }

  /// A column's small 🔍 (same in Harmony and Circle): a soft tinted round
  /// key beside ↻.
  Widget _columnLens(ColorScheme scheme, String tip, VoidCallback onTap) {
    return Tooltip(
      message: tip,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Material(
          color: scheme.primary.withValues(alpha: 0.12),
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              width: 30,
              height: 30,
              child: Icon(Icons.search_rounded,
                  size: 17, color: accentInk(scheme)),
            ),
          ),
        ),
      ),
    );
  }

  /// A column's filter box, in place of its title line: what it searches
  /// (icon), the field, × to close; Esc closes too.
  Widget _columnFilterBox(ColorScheme scheme,
      {required TextEditingController controller,
      required FocusNode focus,
      required String hint,
      required IconData icon,
      required ValueChanged<String> onChanged,
      required VoidCallback onClose,
      bool alwaysOn = false}) {
    final isDark = scheme.brightness == Brightness.dark;
    // A box that's always on screen rests quietly (no accent ring, no ✕)
    // until it's tapped or holds words; ✕ then clears the words.
    return ListenableBuilder(
      listenable: Listenable.merge([focus, controller]),
      builder: (context, _) {
    final typed = controller.text.isNotEmpty;
    final awake = focus.hasFocus || typed;
    final quiet = alwaysOn && !awake;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: focus.requestFocus,
      child: AnimatedContainer(
        duration: Motion.quick,
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.xl),
          color: quiet
              ? scheme.onSurface.withValues(alpha: isDark ? 0.06 : 0.04)
              : (isDark
                  ? scheme.surfaceContainerHigh
                  : scheme.surfaceContainerHighest),
          border: Border.all(
              color: quiet
                  ? scheme.onSurface.withValues(alpha: 0.08)
                  : scheme.primary.withValues(alpha: 0.55)),
        ),
        child: Row(children: [
          const SizedBox(width: 12),
          Icon(icon,
              size: 17,
              color: quiet ? scheme.onSurfaceVariant : accentInk(scheme)),
          const SizedBox(width: 8),
          Expanded(
            child: CallbackShortcuts(
              bindings: {
                // An always-on box can't close: Esc clears it and lets go.
                const SingleActivator(LogicalKeyboardKey.escape): alwaysOn
                    ? () {
                        controller.clear();
                        onChanged('');
                        focus.unfocus();
                      }
                    : onClose,
              },
              child: TextField(
                onTapOutside: unfocusOnTapOutside,
                controller: controller,
                focusNode: focus,
                onChanged: onChanged,
                textInputAction: TextInputAction.search,
                textAlignVertical: TextAlignVertical.center,
                style: TextStyle(fontSize: 14, color: scheme.onSurface),
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  errorBorder: InputBorder.none,
                  disabledBorder: InputBorder.none,
                  focusedErrorBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 9),
                  hintText: hint,
                  hintStyle:
                      TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
                ),
              ),
            ),
          ),
          if (!alwaysOn || typed)
            IconButton(
              tooltip: alwaysOn ? 'Clear' : 'Close search',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close_rounded,
                  size: 18, color: scheme.onSurfaceVariant),
              onPressed: alwaysOn
                  ? () {
                      controller.clear();
                      onChanged('');
                    }
                  : onClose,
            )
          else
            // Keeps the box's height steady without the ✕.
            const SizedBox(width: 12, height: 40),
        ]),
      ),
    );
      },
    );
  }

  /// Harmony empty-state — shown when the user has pinned no bonds yet, so the
  /// column reads as an invitation instead of a mysterious blank.
  Widget _noSpacesCard(ColorScheme scheme) {
    return Container(
      margin: const EdgeInsets.fromLTRB(0, 2, 0, 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.xl),
        color: scheme.surfaceContainerHighest,
        border: Border.all(color: scheme.primary.withAlpha(60)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.favorite_border_rounded,
                  size: 18, color: accentInk(scheme)),
              const SizedBox(width: 8),
              Text('No spaces yet',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface)),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Pin a bond to share a space — a song, moments, your streak — just '
            'the two of you.',
            style: TextStyle(
                fontSize: 12.5, height: 1.35, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => _newSpaceFlow(),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Pin a bond'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ),
          ),
        ],
      ),
    );
  }

  /// Renders one entry (hero / space chips / stories / header / tile) from a
  /// friend-list entry list — shared by the narrow single-column stack and both
  /// wide columns so a row looks identical either way.
  Widget _friendEntry(List<Map<String, dynamic>> entries, int i,
      ColorScheme scheme, Color textColor) {
    final e = entries[i];
    if (e['kind'] == 'ourspace') {
      return _buildOurSpaceHero(e['space'] as Map<String, dynamic>, scheme);
    }
    if (e['kind'] == 'spacechips') {
      return _buildSpaceChips(
          scheme, (e['others'] as List).cast<Map<String, dynamic>>());
    }
    if (e['kind'] == 'searchbridge') {
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: _deepSearchBridge(scheme,
            wide: false, query: e['q'] as String? ?? ''),
      );
    }
    if (e['kind'] == 'liveroom') {
      return _buildLiveRoomSlot(scheme);
    }
    if (e['kind'] == 'nospaces') {
      return _noSpacesCard(scheme);
    }
    if (e['kind'] == 'stories') {
      return Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 6),
        child: StoriesTray(
          apiBase: _apiBase,
          myUserId: _myUserId,
          myName: _username.isNotEmpty ? _username : 'You',
          myAvatarUrl: _myAvatar,
          groups: _storyGroups,
          onReload: _fetchStories,
        ),
      );
    }
    if (e['kind'] == 'header') {
      return _listHeader(scheme, e['label'] as String, e['count'] as int?);
    }
    final item = e['item'] as Map<String, dynamic>;
    // Each conversation row is now a raised 3D card that self-separates from the
    // next, so the old hairline divider between tiles is gone.
    final isGroup = item['is_group'] == true;
    final key = isGroup ? 'g${item['id']}' : 's${item['id']}';
    // When it's the row I came back from, or a chat that just got a new
    // message and glided into view, its accent line draws round the card
    // with a little bounce — warmed to rose for a bond, more for my
    // Harmony partner. Nothing washes over the card.
    final fid = (item['id'] as num?)?.toInt() ?? -1;
    final tier = isGroup
        ? FlashTier.circle
        : _isHarmonyPartner(fid)
            ? FlashTier.partner
            : _isBondedFriend(fid)
                ? FlashTier.bond
                : FlashTier.circle;
    return _RowFlash(
      active: _flashKeys.contains(key),
      pulse: _flashGen,
      tier: tier,
      color: scheme.primary,
      child: isGroup
          ? _buildGroupTile(item, textColor, scheme)
          : _buildFriendTile(item, textColor, scheme),
    );
  }

  /// The empty-conversation placeholder (pull-to-refresh friendly).
  Widget _emptyConversations(ColorScheme scheme) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 110),
          // Aluta is its people: an empty Circle is an invitation to find
          // them, never a dead end.
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            // Arrives in step: the heart, the words, then the way in.
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, w) in <Widget>[
                Icon(Icons.favorite_border_rounded,
                    size: 48, color: scheme.primary.withAlpha(170)),
                const SizedBox(height: 14),
                Text('Your people live here',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface)),
                const SizedBox(height: 4),
                Text('Watu wako wanaishi hapa',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 13,
                        fontStyle: FontStyle.italic,
                        color: scheme.onSurfaceVariant)),
                const SizedBox(height: 12),
                Text(
                    'On Ozily, you and a friend choose each other. Find the '
                    'people you already know who are here.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: scheme.onSurfaceVariant)),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () => _findFriendsFromContacts(),
                  icon: const Icon(Icons.people_alt_rounded, size: 18),
                  label: const Text('Find my people'),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _showAddFriend,
                  child: const Text('Add someone by name or number'),
                ),
                ].indexed)
                  w is SizedBox
                      ? w
                      : ArriveIn(
                          delay: Duration(milliseconds: 90 * i ~/ 2),
                          alignment: Alignment.center,
                          child: w),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// A zone header in the conversation list ("LISTENING NOW · 2", "YOUR
  /// CIRCLE") — a small caps label, an optional coral count, and a hairline.
  Widget _listHeader(ColorScheme scheme, String label, [int? count]) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 16, 6, 8),
      child: Row(
        children: [
          Text(
            label.toUpperCase(),
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (count != null) ...[
            const SizedBox(width: 6),
            Text(
              '· $count',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                color: accentInk(scheme),
              ),
            ),
          ],
          const SizedBox(width: 10),
          Expanded(
            child: Container(
                height: 1, color: scheme.outlineVariant.withAlpha(70)),
          ),
        ],
      ),
    );
  }

  /// The "Our Space" hero wedge at the top of the friend list — a compact,
  /// themed card for the pinned bond. Tapping opens the relationship profile.
  /// Renders from the light Space map already in memory (no extra fetch).
  Widget _buildOurSpaceHero(Map<String, dynamic> space, ColorScheme scheme) {
    final accent = spaceThemeColor(space['theme'] as String?);
    final title = deriveSpaceName(space, _myUserId);
    final others = ((space['members'] as List?) ?? const [])
        .whereType<Map>()
        .where((m) => (m['id'] as num?)?.toInt() != _myUserId)
        .toList();
    final otherName =
        others.isNotEmpty ? ContactNames.instance.displayName(of: others.first, registered: (others.first['username'] ?? '').toString()) : '';
    final otherAvatar =
        others.isNotEmpty ? _avatarFull(others.first['avatar_url']) : null;
    final together = _isTogether;
    final momentCount = (space['moment_count'] as num?)?.toInt() ?? 0;
    // Live: the song a member is playing — read STEADILY (a start shows
    // once it holds, a stop lingers as "paused" for a little while), so the
    // card never flickers on a song change or a quick pause.
    final steady = SteadyListening.instance;
    Map<String, dynamic>? liveTrack;
    int? liveId;
    for (final m in others) {
      final id = (m['id'] as num?)?.toInt() ?? -1;
      final t = steady.trackFor(id);
      if (t != null) {
        liveTrack = t;
        liveId = id;
        break;
      }
    }
    final livePaused = liveId != null && steady.isPaused(liveId);
    final someoneListening = liveTrack != null && !livePaused;
    // Already listening together with them (either of us hosting): the line
    // says so, with Open — never a "Tune in" to what we're already in.
    final ls = activeLiveSession;
    final lsWith = ls == null || !ref.read(liveSessionProvider).active
        ? null
        : ls.isHost
            ? ls.peerId
            : (ls.peerId ?? ls.controller.hostUserId);
    final togetherNow = lsWith != null &&
        others.any((m) => (m['id'] as num?)?.toInt() == lsWith);
    final togetherSong = togetherNow ? ls!.title.trim() : '';
    // When nobody's playing, the same line says something about the two
    // of you — so the card keeps ONE height and nothing below it moves.
    final stats = (space['stats'] as Map?) ?? const {};
    final ys = stats['your_song'];
    final yourSong = ys is Map
        ? (ys['title'] ?? '').toString().trim()
        : (ys ?? '').toString().trim();
    final streak = (stats['listen_streak'] as num?)?.toInt() ?? 0;
    // The bond's day (same rule as Our Space's anniversary card): it beats
    // the other calm lines.
    final bondLine = PersonalDays.bondLine(space['close_since']);
    final calmLine = bondLine ??
        (yourSong.isNotEmpty
            ? 'Your song · $yourSong'
            : streak > 0
                ? '$streak day${streak == 1 ? '' : 's'} in tune'
                : 'Your little world, always here');
    String? liveLine;
    if (liveTrack != null) {
      final t = (liveTrack['title'] ?? '').toString().trim();
      final a = (liveTrack['artist'] ?? '').toString().trim();
      if (t.isNotEmpty) liveLine = a.isNotEmpty ? '$t — $a' : t;
    }
    final dt = DateTime.tryParse((space['close_since'] ?? '').toString());
    final closeLabel = _closeSinceLabel(dt);
    final meta = <String>[
      if (closeLabel.isNotEmpty) closeLabel,
      if (momentCount > 0) '$momentCount moment${momentCount == 1 ? '' : 's'}',
    ].join('  ·  ');
    final spaceId = (space['id'] as num?)?.toInt();
    return _spaceTileMark(spaceId, Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 14),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Radii.xl),
          onTapDown: (d) {
            _spaceOpenOrigin = d.globalPosition;
            _spaceOpenOriginId = spaceId;
          },
          onTap: () => _openSpace(space),
          onLongPress: () {
            Haptics.holdInk();
            _showSpaceManageSheet(space);
          },
          child: Container(
            padding: const EdgeInsets.fromLTRB(18, 20, 16, 20),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Radii.xl),
              // Glossy 3D gradient: a light sheen top-left, the accent through
              // the middle, deep shade bottom-right — reads as a raised surface.
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.lerp(accent, Colors.white, 0.18)!
                      .withValues(alpha: 0.98),
                  accent.withValues(alpha: 0.96),
                  Color.lerp(accent, Colors.black, 0.52)!
                      .withValues(alpha: 0.98),
                ],
                stops: const [0.0, 0.48, 1.0],
              ),
              border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
              boxShadow: [
                // Coloured glow lifts the card off the page.
                BoxShadow(
                  color: accent.withValues(alpha: 0.42),
                  blurRadius: Depth.lg,
                  offset: const Offset(0, 12),
                ),
                // Tight dark contact shadow grounds it (the 3D feel).
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.22),
                  blurRadius: Depth.sm,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: LayoutBuilder(builder: (context, box) {
              // Narrow panel: drop the message shortcut first, then the Enter
              // pill (the whole card still opens the Space), so the name and
              // details keep their room instead of overflowing.
              final roomy = box.maxWidth >= 400;
              final showEnter = box.maxWidth >= 290;
              return Row(
              children: [
                _heroOverlapAvatars(
                    otherName, otherAvatar, box.maxWidth >= 340 ? 24 : 18,
                    someoneListening || togetherNow),
                SizedBox(width: box.maxWidth >= 340 ? 16 : 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Label + TOGETHER badge shrink instead of overflowing
                      // when the Harmony panel is narrow.
                      Row(
                        children: [
                          Icon(Icons.push_pin_rounded,
                              size: 11,
                              color: Colors.white.withValues(alpha: 0.8)),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              'OUR SPACE',
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.fade,
                              style: TextStyle(
                                fontSize: 10,
                                letterSpacing: 1.5,
                                fontWeight: FontWeight.w800,
                                color: Colors.white.withValues(alpha: 0.85),
                              ),
                            ),
                          ),
                          if (together) ...[
                            const SizedBox(width: 8),
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: _togetherBadge(),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 7),
                      // The couple's names in the ribbon look, in their
                      // own colour (white → a soft tint on a deep card).
                      ribbonText(
                        title,
                        accent,
                        const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.2,
                        ),
                        onCard: true,
                      ),
                      if (meta.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.92),
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                      // ONE line that's always there: the song they're
                      // playing (bars), "Paused · song" for a short grace,
                      // or something about the two of you. Only its words
                      // cross-fade — the card never changes height, so
                      // nothing below it jumps.
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: SizedBox(
                          height: 22,
                          child: AnimatedSwitcher(
                            duration: Motion.emphasized,
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeIn,
                            layoutBuilder: (cur, prev) => Stack(
                                alignment: Alignment.centerLeft,
                                children: [...prev, ?cur]),
                            transitionBuilder: (c, a) => FadeTransition(
                              opacity: a,
                              child: SlideTransition(
                                position: Tween(
                                        begin: const Offset(0, 0.35),
                                        end: Offset.zero)
                                    .animate(a),
                                child: c,
                              ),
                            ),
                            child: togetherNow
                                ? _heroLine(
                                    key: ValueKey('together-$togetherSong'),
                                    playing: true,
                                    paused: false,
                                    text: togetherSong.isEmpty
                                        ? 'Listening together now'
                                        : 'Together · $togetherSong',
                                    onTuneIn: _openMyRoom,
                                    tuneInLabel: 'Open',
                                  )
                                : _heroLine(
                              key: ValueKey(liveTrack == null
                                  ? 'calm'
                                  : '${livePaused ? 'p' : 'l'}-$liveLine'),
                              playing: someoneListening,
                              paused: livePaused,
                              text: liveTrack == null
                                  ? calmLine
                                  : livePaused
                                      ? 'Paused · ${liveLine ?? 'their song'}'
                                      : (liveLine ?? 'listening now'),
                              // A soft breath the moment they start, and a
                              // one-tap Tune in right on the card.
                              onTuneIn: someoneListening && liveId != null
                                  ? () => _tuneInto(liveId!, otherName)
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (roomy) ...[
                  const SizedBox(width: 8),
                  // BRIDGE — message the bond from Harmony (opens the chat).
                  _heroMessageButton(space),
                ],
                if (showEnter) ...[
                  SizedBox(width: roomy ? 6 : 8),
                  _heroEnterButton(accent),
                ],
              ],
            );
            }),
          ),
        ),
      ),
    ));
  }

  /// The hero's one always-there line (see the card): bars + the song while
  /// they play (breathing once as it starts, with Tune in), "Paused · …"
  /// during the grace, or the calm line about the two of you.
  Widget _heroLine({
    required Key key,
    required bool playing,
    required bool paused,
    required String text,
    VoidCallback? onTuneIn,
    String tuneInLabel = 'Tune in',
  }) {
    const style = TextStyle(
      color: Colors.white,
      fontSize: 11.5,
      fontWeight: FontWeight.w600,
    );
    final row = Row(children: [
      Icon(
          playing
              ? Icons.graphic_eq_rounded
              : paused
                  ? Icons.pause_rounded
                  : Icons.favorite_rounded,
          size: 13,
          color: Colors.white.withValues(alpha: playing ? 1 : 0.8)),
      const SizedBox(width: 5),
      Expanded(
        child: playing
            ? _scrollingText(text, style)
            : Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style.copyWith(
                    color: Colors.white.withValues(alpha: 0.85),
                    fontWeight: FontWeight.w500)),
      ),
      if (onTuneIn != null) ...[
        const SizedBox(width: 6),
        Material(
          color: Colors.white.withValues(alpha: 0.22),
          shape: const StadiumBorder(),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: onTuneIn,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              child: Text(tuneInLabel,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w800)),
            ),
          ),
        ),
      ],
    ]);
    return KeyedSubtree(
      key: key,
      // When they start: a white line round it with a little bounce, once —
      // noticed, nothing washes over it.
      child: BreathGlow(
        active: playing,
        color: Colors.white,
        radius: 11,
        line: true,
        child: row,
      ),
    );
  }

  /// A translucent white message button on the (coloured) hero — the one-tap
  /// bridge from Harmony into the chat with this bond.
  Widget _heroMessageButton(Map<String, dynamic> space) => Material(
        color: Colors.white.withValues(alpha: 0.18),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () => _messageSpacemate(space),
          child: const Padding(
            padding: EdgeInsets.all(9),
            child: Icon(Icons.chat_bubble_rounded,
                color: Colors.white, size: 18),
          ),
        ),
      );

  Widget _heroAvatarRing(Widget child) => Container(
        padding: const EdgeInsets.all(2),
        decoration: const BoxDecoration(
            shape: BoxShape.circle, color: Colors.white),
        child: child,
      );

  /// The two overlapped, white-ringed avatars (me + the other) used on the hero.
  /// When [listening] the front avatar gains a slowly-spinning "record" ring so
  /// motion always means someone's playing right now.
  Widget _heroOverlapAvatars(
      String otherName, String? otherAvatar, double r, bool listening) {
    // Fixed geometry whether or not anyone is listening: the space for the
    // spinning ring is always reserved, so the avatar never changes size or
    // shape and the card doesn't shift. The ring just fades in and out.
    const ring = 3.0;
    final d = r * 2 + 4; // avatar + its 2px white border
    final slot = d + ring * 2;
    final front = SizedBox(
      width: slot,
      height: slot,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: AnimatedOpacity(
              opacity: listening ? 1 : 0,
              duration: Motion.slow,
              curve: Curves.easeInOut,
              // Pause the spin while hidden (no wasted frames).
              child: TickerMode(
                enabled: listening,
                child: SpinningVinylRing(
                  color: Colors.white,
                  ring: ring,
                  child: SizedBox(width: d, height: d),
                ),
              ),
            ),
          ),
          _heroAvatarRing(
            InitialsAvatar(
              name: otherName.isEmpty ? '?' : otherName,
              radius: r,
              imageUrl: otherAvatar,
            ),
          ),
        ],
      ),
    );
    return SizedBox(
      width: r + 4 + slot,
      height: slot,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          Positioned(
            left: ring,
            child: _heroAvatarRing(
              InitialsAvatar(
                name: _username.isNotEmpty ? _username : 'You',
                radius: r,
                imageUrl: _avatarFull(_myAvatar),
              ),
            ),
          ),
          Positioned(left: r + 4, child: front),
        ],
      ),
    );
  }

  /// Human-friendly "close since" phrasing: recent bonds read as freshly pinned;
  /// older ones show the month (and year if not this year).
  String _closeSinceLabel(DateTime? dt) {
    if (dt == null) return '';
    final local = dt.toLocal();
    final days = DateTime.now().difference(local).inDays;
    if (days <= 1) return 'Pinned just now';
    if (days <= 14) return 'Pinned this week';
    final sameYear = local.year == DateTime.now().year;
    return 'Close since '
        '${DateFormat(sameYear ? 'MMMM' : 'MMM yyyy').format(local)}';
  }

  /// Golden "TOGETHER" plan badge on the hero.
  Widget _togetherBadge() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: const Color(0xFFF6D77A),
          borderRadius: BorderRadius.circular(Radii.xl),
        ),
        child: const Text(
          'TOGETHER',
          style: TextStyle(
            fontSize: 8.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.5,
            color: Color(0xFF3A2A00),
          ),
        ),
      );

  /// The white "Enter" pill on the hero (the whole card is tappable; this is the
  /// clear call-to-action).
  Widget _heroEnterButton(Color accent) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.white, Color(0xFFEFEBF3)],
          ),
          borderRadius: BorderRadius.circular(30),
          border: Border.all(color: Colors.white.withValues(alpha: 0.9)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.20),
              blurRadius: Depth.sm,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Text(
          'Enter',
          style: TextStyle(
            color: Color.lerp(accent, Colors.black, 0.18),
            fontWeight: FontWeight.w800,
            fontSize: 13,
          ),
        ),
      );

  /// "Your Spaces" — a horizontal row of the non-hero pinned bonds as small
  /// chips, plus a "＋ New" chip. Renders from the in-memory Space list (no
  /// fetch). Scarce by design, so it stays a short, deliberate row.
  Widget _buildSpaceChips(
      ColorScheme scheme, List<Map<String, dynamic>> others) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 2, 6, 8),
            child: Text(
              'YOUR SPACES',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.2,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          SizedBox(
            height: 72,
            child: EdgeScrollRow(builder: (_, edgeCtrl) => ListView(controller: edgeCtrl, 
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 2),
              children: [
                for (final s in others) _spaceChip(s, scheme),
                _newSpaceChip(scheme),
              ],
            )),
          ),
        ],
      ),
    );
  }

  /// A Space chip: TWO overlapping avatars (you + the other) — a deliberate
  /// "pair/bond" mark that reads as distinct from the single-avatar story
  /// circles — plus a live status dot (listening beats online). Not a circle.
  Widget _spaceChip(Map<String, dynamic> space, ColorScheme scheme) {
    final accent = spaceThemeColor(space['theme'] as String?);
    final title = deriveSpaceName(space, _myUserId);
    final others = ((space['members'] as List?) ?? const [])
        .whereType<Map>()
        .where((m) => (m['id'] as num?)?.toInt() != _myUserId)
        .toList();
    final otherName =
        others.isNotEmpty ? ContactNames.instance.displayName(of: others.first, registered: (others.first['username'] ?? '').toString()) : '';
    final otherAvatar =
        others.isNotEmpty ? _avatarFull(others.first['avatar_url']) : null;
    final otherId =
        others.isNotEmpty ? (others.first['id'] as num?)?.toInt() : null;
    final listening =
        otherId != null && SteadyListening.instance.isPlaying(otherId);
    final online =
        otherId != null && ref.watch(presenceProvider).isOnline(otherId);

    Widget frontAvatar = _spaceMiniAvatar(
      name: otherName.isEmpty ? '?' : otherName,
      imageUrl: otherAvatar,
      radius: 15,
      ringColor: accent,
    );
    if (listening) {
      // A spinning "record" ring signals they're playing right now.
      frontAvatar = SpinningVinylRing(ring: 2, color: accent, child: frontAvatar);
    }

    final chipSpaceId = (space['id'] as num?)?.toInt();
    return _spaceTileMark(chipSpaceId, GestureDetector(
      onTapDown: (d) {
        _spaceOpenOrigin = d.globalPosition;
        _spaceOpenOriginId = chipSpaceId;
      },
      onTap: () => _openSpace(space),
      onLongPress: () {
        Haptics.hold();
        _showSpaceManageSheet(space);
      },
      child: Container(
        width: 80,
        margin: const EdgeInsets.only(right: 8),
        child: Column(
          children: [
            SizedBox(
              width: 60,
              height: 40,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  // Two equal, side-by-side photos — me + the other — exactly
                  // like the hero (my profile pic on the left; name initials as
                  // the only fallback, never the literal word "You").
                  Positioned(
                    left: 3,
                    child: _spaceMiniAvatar(
                      name: _username.isNotEmpty ? _username : 'Me',
                      imageUrl: _avatarFull(_myAvatar),
                      radius: 15,
                      ringColor: scheme.surface,
                    ),
                  ),
                  Positioned(
                    left: 25,
                    child: frontAvatar,
                  ),
                  // Live status: listening (accent + eq) beats online (green).
                  if (listening || online)
                    Positioned(
                      right: 0,
                      top: -2,
                      child: Container(
                        width: 14,
                        height: 14,
                        decoration: BoxDecoration(
                          color: listening ? accent : Colors.green,
                          shape: BoxShape.circle,
                          border: Border.all(color: scheme.surface, width: 2),
                        ),
                        child: listening
                            ? const Icon(Icons.graphic_eq_rounded,
                                size: 7, color: Colors.white)
                            : null,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 5),
            Text(
              title.replaceFirst('You & ', ''),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 11,
                  color: scheme.onSurface,
                  fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
    ));
  }

  Widget _spaceMiniAvatar({
    required String name,
    String? imageUrl,
    required double radius,
    required Color ringColor,
  }) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(shape: BoxShape.circle, color: ringColor),
      child: InitialsAvatar(name: name, radius: radius, imageUrl: imageUrl),
    );
  }

  Widget _newSpaceChip(ColorScheme scheme) {
    return GestureDetector(
      onTap: _newSpaceFlow,
      child: SizedBox(
        width: 80,
        child: Column(
          children: [
            // Same avatar-area height (40) as the pair chips so every label sits
            // on one row; the "+" circle matches the friend-avatar size.
            SizedBox(
              height: 40,
              child: Center(
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.surfaceContainerHighest,
                    border: Border.all(
                        color: scheme.outlineVariant.withValues(alpha: 0.6)),
                  ),
                  child: Icon(Icons.add_rounded, color: accentInk(scheme)),
                ),
              ),
            ),
            const SizedBox(height: 5),
            Text('New',
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }

  /// Pick a friend to pin as a new Space. Only people already in your circle
  /// appear — Spaces are always within the circle.
  Future<void> _newSpaceFlow() async {
    // Friends not already pinned in any Space (a bond is pinned once).
    final pinnedIds = <int>{};
    for (final s in _spaces) {
      for (final m in ((s['members'] as List?) ?? const []).whereType<Map>()) {
        final id = (m['id'] as num?)?.toInt();
        if (id != null && id != _myUserId) pinnedIds.add(id);
      }
    }
    final candidates = _allFriends.where((f) {
      final id = (f['id'] as num?)?.toInt();
      // Bonds need both to have saved each other (mutual friends).
      return id != null &&
          !pinnedIds.contains(id) &&
          f['added_by_me'] != false &&
          f['added_me'] != false;
    }).toList();

    if (candidates.isEmpty) {
      showToast(context, 'Everyone in your circle is already pinned',
          type: ToastType.info);
      return;
    }

    final chosen = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 12),
              Text('Pin a new Space',
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                      color: scheme.onSurface)),
              const SizedBox(height: 8),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  itemBuilder: (_, i) {
                    final f = candidates[i];
                    final nm = _contactDisplayName(
                        f['phone']?.toString(), f['username'] as String? ?? '');
                    final id = (f['id'] as num?)?.toInt();
                    // Where we stand: a request of mine waiting, or theirs.
                    final sent = _outgoingBondRequests.any(
                        (r) => (r['to_user_id'] as num?)?.toInt() == id);
                    final asked = _incomingBondRequests.any(
                        (r) => (r['from_user_id'] as num?)?.toInt() == id);
                    return ListTile(
                      enabled: !sent,
                      leading: InitialsAvatar(
                        name: nm,
                        radius: 20,
                        imageUrl: _avatarFull(f['avatar_url']),
                      ),
                      title: Text(nm),
                      subtitle: sent
                          ? const Text('Request sent · waiting for them')
                          : asked
                              ? const Text('Asked you — tap to accept 💞')
                              : null,
                      onTap: () => Navigator.pop(ctx, f),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (chosen == null) return;
    final fid = int.tryParse(chosen['id'].toString()) ?? -1;
    final nm = _contactDisplayName(
        chosen['phone']?.toString(), chosen['username'] as String? ?? '');
    // They already asked → accepting is the answer, not a second request.
    final theirs = _incomingBondRequests.firstWhere(
        (r) => (r['from_user_id'] as num?)?.toInt() == fid,
        orElse: () => const <String, dynamic>{});
    if (theirs.isNotEmpty) {
      _acceptBondRequest(theirs);
      return;
    }
    if (fid > 0) _requestBond(fid, nm);
  }

  /// Banner shown across the top of the chat list while a photo shared into
  /// Aluta is waiting for the user to pick a recipient.
  Widget _buildShareBanner(ColorScheme scheme) {
    final n = ShareInbox.instance.pending.length;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: scheme.primary.withAlpha(120)),
      ),
      child: Row(
        children: [
          Icon(Icons.ios_share_rounded,
              size: 20, color: scheme.onPrimaryContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  n > 1 ? 'Sharing $n files' : 'Sharing a file',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
                Text(
                  'Tap a chat below to send it',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onPrimaryContainer.withAlpha(200),
                  ),
                ),
              ],
            ),
          ),
          // Not a chat after all: Harmony or the Wallet Diary.
          TextButton(
            onPressed: _askShareDestination,
            style: TextButton.styleFrom(
              foregroundColor: scheme.onPrimaryContainer,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
            ),
            child: const Text('Elsewhere'),
          ),
          TextButton(
            onPressed: _cancelShare,
            style: TextButton.styleFrom(
              foregroundColor: scheme.onPrimaryContainer,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
            ),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  bool _hasIncomingBondFrom(int friendId) {
    if (friendId <= 0) return false;
    for (final r in _incomingBondRequests) {
      if ((r['from_user_id'] as num?)?.toInt() == friendId) return true;
    }
    return false;
  }

  /// Incoming "pin a bond" requests awaiting my yes/no — a banner at the top of
  /// the list (shown in every layer). Accept creates Our Space for both.
  Widget _buildBondRequestsBanner(ColorScheme scheme) {
    return Column(
      children: [
        for (final req in _incomingBondRequests.take(3))
          _bondRequestCard(scheme, req),
      ],
    );
  }

  Widget _bondRequestCard(ColorScheme scheme, Map<String, dynamic> req) {
    final from = (req['from_user'] as Map?)?.cast<String, dynamic>();
    final name = ContactNames.instance.displayName(of: from, registered: (from?['username'] ?? 'Someone').toString());
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: scheme.primary.withAlpha(120)),
      ),
      child: Row(
        children: [
          PersonAvatar(
            name: name,
            avatar: from?['avatar_url'] as String?,
            radius: 16,
            background: scheme.primary.withAlpha(60),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$name wants to pin a bond 💞',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
                Text(
                  'Accept to open Our Space together',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onPrimaryContainer.withAlpha(200),
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => _declineBondRequest(req),
            style: TextButton.styleFrom(
              foregroundColor: scheme.onPrimaryContainer,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('Decline'),
          ),
          const SizedBox(width: 4),
          FilledButton(
            onPressed: () => _acceptBondRequest(req),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              minimumSize: const Size(0, 34),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('Accept'),
          ),
        ],
      ),
    );
  }

  /// Raised "3D" surface for a conversation row in the Circle list — a faint
  /// theme-tinted card that lifts off the page with a soft accent glow and a
  /// tight contact shadow. Light mode gets a gentle top-left sheen washing to a
  /// slightly deeper tint at the bottom-right; dark mode stays dark as usual,
  /// just nudged above the background so each row reads as its own tile.
  BoxDecoration _circleTileDecoration(ColorScheme scheme, bool isDark) {
    if (isDark) {
      return BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.lg),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.surfaceContainerHighest,
            scheme.surfaceContainerHigh,
          ],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.34),
            blurRadius: Depth.md,
            offset: const Offset(0, 5),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: Depth.xs,
            offset: const Offset(0, 1),
          ),
        ],
      );
    }
    // Neutral 3D in light mode — no theme tint, just a clean white card that
    // lifts off the page with a soft drop shadow and a tight contact shadow.
    return BoxDecoration(
      borderRadius: BorderRadius.circular(Radii.lg),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.white,
          scheme.surface,
          Color.alphaBlend(Colors.black.withValues(alpha: 0.03), scheme.surface),
        ],
        stops: const [0.0, 0.55, 1.0],
      ),
      border: Border.all(color: Colors.black.withValues(alpha: 0.06)),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.10),
          blurRadius: Depth.md,
          offset: const Offset(0, 6),
        ),
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.04),
          blurRadius: Depth.xs,
          offset: const Offset(0, 1),
        ),
      ],
    );
  }

  /// The round "plate" behind a photo in the Circle list — the same surface,
  /// edge and shadow as the card beside it, so photo + card read as one row
  /// in both themes (the status ring draws on its rim).
  Widget _circlePlate(ColorScheme scheme, bool isDark, Widget child) {
    final d = _circleTileDecoration(scheme, isDark);
    // The rim is only 4 px wide, so it needs a touch MORE presence than the
    // card's big surface to read as the same material: a slightly lifted
    // tone and a clearer edge (dark), a deeper edge + shadow (light).
    final gradient = isDark
        ? LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.alphaBlend(Colors.white.withValues(alpha: 0.10),
                  scheme.surfaceContainerHighest),
              Color.alphaBlend(Colors.white.withValues(alpha: 0.04),
                  scheme.surfaceContainerHigh),
            ],
          )
        : LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Colors.white,
              Color.alphaBlend(
                  Colors.black.withValues(alpha: 0.07), scheme.surface),
            ],
          );
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: gradient,
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.12),
          width: 1.2,
        ),
        boxShadow: d.boxShadow,
      ),
      child: child,
    );
  }

  /// "📞 Free to talk" — a tiny pill next to a friend's name.
  Widget _quickStatusChip(String st, ColorScheme scheme) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
        decoration: BoxDecoration(
          color: (st == 'free' ? Colors.green : scheme.onSurfaceVariant)
              .withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(Radii.sm),
        ),
        child: Text(
          '${QuickStatus.emoji(st)} ${QuickStatus.label(st)}',
          maxLines: 1,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: st == 'free' ? Colors.green.shade700 : scheme.onSurfaceVariant,
          ),
        ),
      );

  Widget _buildFriendTile(
      Map<String, dynamic> f, Color textColor, ColorScheme scheme) {
    // Show your saved phone-book name for this number when you have it saved,
    // otherwise their app username.
    final name = _contactDisplayName(
        f['phone']?.toString(), f['username'] as String? ?? '');
    // Online dot now comes from Riverpod (single source of truth for presence).
    final isOnline = ref.watch(presenceProvider).isOnline((f['id'] as num).toInt());
    // Repaint when a Listen Together session starts / ends, so the
    // "together" ring around this photo comes and goes with it.
    ref.watch(liveSessionProvider);
    final lastMsg = _previewText(f['last_message'] as String? ?? '');
    final lastTime = f['last_timestamp'] as String? ?? '';
    // Unread now comes from Riverpod (single source of truth for the badge).
    final unread = ref.watch(unreadProvider).countFor((f['id'] as num).toInt());
    final hasUnread = unread > 0;
    // Live "Listening now": if this friend is playing music right now, show the
    // track in place of the last-message preview (seed of Concept 05).
    final npTrack =
        NowPlayingPresence.instance.trackFor((f['id'] as num).toInt());
    String? npLine;
    if (npTrack != null) {
      final t = (npTrack['title'] ?? '').toString().trim();
      final a = (npTrack['artist'] ?? '').toString().trim();
      if (t.isNotEmpty) npLine = a.isNotEmpty ? '$t — $a' : t;
      // Same song as me right now → say so (the ring shows a matched pair).
      if (npLine != null && _onSameSong((f['id'] as num).toInt())) {
        npLine = 'You’re both on this song · $npLine';
      }
    }
    final isTyping = _typingTimers.containsKey((f['id'] as num).toInt());
    final songColor = NowPlayingPresence.instance
                .colorFor((f['id'] as num).toInt()) !=
            null
        ? Color(NowPlayingPresence.instance.colorFor((f['id'] as num).toInt())!)
        : scheme.primary;
    final pinned = _pinnedChats.contains(_pinKeyOf(f));
    // Paused (5-min grace): the card keeps a faint wash + a frozen line, like
    // the dimmed ring on the photo.
    final pausedTrack = npTrack == null
        ? NowPlayingPresence.instance
            .pausedTrackFor((f['id'] as num).toInt())
        : null;
    final songOn = npTrack != null || pausedTrack != null;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // The photo stands OUTSIDE the card so the circle around it can carry
    // the friend's live status (music ring, story, bond glow). Same row
    // height and photo size as before; only the card flexes when the list
    // is squeezed or stretched (the photo shrinks a touch on tiny screens).
    return Padding(
      // A little tighter between rows (was 5): one more chat fits on most
      // phones, the photo and its live ring stay as they are.
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
      child: LayoutBuilder(builder: (context, box) {
      final narrow = box.maxWidth < 330;
      final face = narrow ? 50.0 : 56.0; // slot = face + 8 = the card's 64 px height
      return Row(children: [
      _storyRingAvatar(f, name, isOnline, face: face),
      SizedBox(width: narrow ? 3 : 4),
      Expanded(
      child: _PressDip(
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        // Unread → a thin accent edge so it stands out at a glance.
        decoration: hasUnread
            ? _circleTileDecoration(scheme, isDark).copyWith(
                border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.40)))
            : _circleTileDecoration(scheme, isDark),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(Radii.lg),
          child: Stack(children: [
          // Card moods, under the content: unread tint · the song's colour
          // washing in from the left while they listen · a pinned strip.
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: songOn
                      ? LinearGradient(colors: [
                          // Softer on dark: the wash was flooding the whole
                          // card red and drowning the red song line.
                          songColor.withValues(
                              alpha: (isDark ? 0.11 : 0.12) *
                                  (npTrack != null ? 1 : 0.5)),
                          songColor.withValues(alpha: 0.0),
                        ], stops: [0.0, isDark ? 0.55 : 0.75])
                      : null,
                  color: !songOn && hasUnread
                      ? scheme.primary.withValues(alpha: isDark ? 0.07 : 0.045)
                      : null,
                ),
              ),
            ),
          ),
          if (pinned)
            Positioned(
              left: 0,
              top: 12,
              bottom: 12,
              child: IgnorePointer(
                child: Container(
                  width: 3,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.85),
                    borderRadius: const BorderRadius.horizontal(
                        right: Radius.circular(3)),
                  ),
                ),
              ),
            ),
          // While they listen: a hairline along the bottom fills with the
          // song's progress (frozen when paused).
          if (songOn)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                child: _CardProgressLine(
                  progress: () => NowPlayingPresence.instance
                      .progressFor((f['id'] as num).toInt()),
                  color: songColor,
                  track: textColor.withValues(alpha: 0.08),
                ),
              ),
            ),
          // Samsung-style: swipe RIGHT → call, swipe LEFT → open the chat.
          // The colour blooms across the tile and the action fires on its
          // own a beat later (no second tap on an exposed button).
          SwipeActionTile(
      key: ValueKey('friend-${f['id']}'),
      // Online → the Aluta call starts straight away (like a phone's swipe to
      // dial). Offline → the Aluta / carrier choice, since Aluta can't ring.
      onSwipeRight: _isSharing
          ? null
          : () {
              final id = int.tryParse(f['id'].toString()) ?? -1;
              final avatar = f['avatar_url'] as String?;
              final phone = f['phone'] as String?;
              if (ConnectionStatus.instance.isOnline) {
                _startAlutaCall(id, name, avatar, phone);
              } else {
                _showCallChoice(
                    friendId: id, name: name, avatar: avatar, phone: phone);
              }
            },
      onSwipeLeft: () => _isSharing ? _sendShareTo(friend: f) : openChat(f),
      child: Material(
      color: Colors.transparent,
      child: InkWell(
      splashColor: scheme.primary.withValues(alpha: 0.12),
      highlightColor: scheme.primary.withValues(alpha: 0.05),
      onTap: () => _isSharing ? _sendShareTo(friend: f) : openChat(f),
      onLongPress: _isSharing
          ? null
          : () {
              Haptics.holdInk();
              _showFriendQuickSheet(f, name);
            },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 64),
        child: Padding(
        // Right 14: the time and the unread badge breathe inside the card
        // (they sat on its edge and looked cut off).
        padding: const EdgeInsets.fromLTRB(10, 9, 14, 9),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Flexible(
                      // The letters a search matched, marked.
                      child: Builder(builder: (nameCtx) {
                      // Where the name is: it glides into the chat's header.
                      _tileNameCtx[(f['id'] as num).toInt()] = nameCtx;
                      return FlightHome(
                      rowKey: 's${f['id']}',
                      child: Text.rich(
                        TextSpan(
                            children: matchSpans(name, _searchQuery,
                                const TextStyle(
                                    backgroundColor: Color(0x66FFC107)))),
                        style: TextStyle(
                          fontWeight:
                              hasUnread ? FontWeight.bold : FontWeight.w500,
                          fontSize: 14,
                          color: textColor,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ));
                      }),
                    ),
                    // Their quick status ("📞 Free to talk"), while it lasts.
                    if (QuickStatus.instance
                            .statusOf((f['id'] as num).toInt()) case final st?)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: _quickStatusChip(st, scheme),
                      ),
                  ]),
                  const SizedBox(height: 2),
                  // Only this line follows the draft as I type (not all of
                  // Home — on a computer that also rebuilt the open chat).
                  ValueListenableBuilder<int>(
                    valueListenable: Drafts.revision,
                    builder: (_, _, _) => _tileSubtitle(
                      scheme, textColor, npLine, isTyping, lastMsg, hasUnread,
                      draft: Drafts.ofFriend(f['id']),
                      mine: (f['last_sender_id'] as num?)?.toInt() ==
                                  _myUserId &&
                              _myUserId != null
                          ? (
                              delivered: f['last_message_delivered'] == true,
                              read: f['last_message_read'] == true,
                            )
                          : null),
                  ),
                ],
              ),
            ),
            if (_hasIncomingBondFrom(int.tryParse(f['id'].toString()) ?? -1)) ...[
              const SizedBox(width: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(Radii.md),
                ),
                child: Text(
                  '💞 bond',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ),
            ],
            const SizedBox(width: 4),
            // Right column: the time, then the quiet marks (📌) and the
            // unread badge. No call button — calling is a swipe right.
            Builder(builder: (_) {
              final playing = npLine != null;
              final badge =
                  _unreadBadge(scheme, textColor, unread, who: 's${f['id']}');
              final pin = _pinMark(f, scheme);
              final pinned = _pinnedChats.contains(_pinKeyOf(f));
              return Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    _formatFriendTimestamp(lastTime),
                    style: TextStyle(
                      fontSize: 11,
                      color: hasUnread
                          ? scheme.primary
                          : textColor.withAlpha(110),
                      fontWeight: hasUnread
                          ? FontWeight.w600
                          : FontWeight.normal,
                    ),
                  ),
                  if (pinned || (hasUnread && !playing)) ...[
                    const SizedBox(height: 4),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      pin,
                      if (hasUnread && !playing) badge,
                    ]),
                  ],
                ],
              );
            }),
            // BRIDGE — while this friend is playing, a one-tap "tune in";
            // unread messages ride on its corner so both show at once.
            if (npLine != null) ...[
              const SizedBox(width: 8),
              Stack(clipBehavior: Clip.none, children: [
                IconButton(
                  tooltip: 'Tune in with $name',
                  icon: Icon(Icons.headphones_rounded,
                      color: accentInk(scheme), size: 20),
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints.tightFor(width: 38, height: 38),
                  padding: EdgeInsets.zero,
                  style: IconButton.styleFrom(
                      backgroundColor: scheme.primary.withValues(alpha: 0.10),
                      minimumSize: const Size(38, 38),
                      fixedSize: const Size(38, 38),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  onPressed: () =>
                      _tuneInto(int.tryParse(f['id'].toString()) ?? -1, name),
                ),
                if (hasUnread)
                  Positioned(
                    top: -5,
                    right: -6,
                    child: IgnorePointer(
                      child: _unreadBadge(scheme, textColor, unread,
                          who: 's${f['id']}',
                          ring: Theme.of(context).colorScheme.surface),
                    ),
                  ),
              ]),
            ],
          ],
        ),
      ),
      ),
      ),
      ),
      ), // SwipeActionTile
          ]), // card moods Stack
      ), // ClipRRect
      ), // Container
      ), // _PressDip
      ), // Expanded
      ]);
      }),
    );
  }

  /// The group row's status pill: "👥 4 · ● 2" (members · online) — or,
  /// while something is live in the group, "🎧 jam · 3" / "📞 call · 2".
  Widget _groupStatusPill(int gid, int memberN, int onlineN, Color textColor,
      ColorScheme scheme) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        GroupCallService.instance.ongoingCalls,
        LiveRoomsRegistry.instance,
      ]),
      builder: (context, _) {
        final gcs = GroupCallService.instance;
        final inCall = gcs.ongoingCalls.value.containsKey(gid) ||
            (gcs.room == gid && gcs.phase != GroupCallPhase.idle);
        final room = LiveRoomsRegistry.instance.roomForConversation(gid);
        final myJam = activeLiveSession?.controller.conversationId == gid;
        final jam = room != null || myJam;
        IconData icon = Icons.groups_rounded;
        String text = memberN > 0 ? '$memberN' : '';
        String tip = '$memberN members';
        var live = false;
        // Same priority as the ring on the group's photo: a call first,
        // then a jam room.
        if (inCall) {
          live = true;
          icon = Icons.call_rounded;
          final n = gcs.room == gid && gcs.phase != GroupCallPhase.idle
              ? gcs.participants.length + 1
              : null;
          text = n != null ? 'call · $n' : 'call';
          tip = 'Group call on';
        } else if (jam) {
          live = true;
          icon = Icons.headphones_rounded;
          // In the room: the real head-count from its roster; otherwise the
          // server's listener count when known.
          final rc = myJam ? activeLiveSession!.controller.rosterCount : 0;
          final ls = (room?['listeners'] as num?)?.toInt();
          // Everyone in the room — listeners + the host (= the roster).
          final n = rc > 0 ? rc : (ls == null ? null : ls + 1);
          text = n != null && n > 0 ? 'jam · $n' : 'jam';
          tip = 'Jam room live';
        }
        if (text.isEmpty) {
          return Padding(
            padding: const EdgeInsets.only(left: 5),
            child: Icon(Icons.groups_rounded,
                size: 13, color: textColor.withValues(alpha: 0.45)),
          );
        }
        final fg = live ? scheme.primary : textColor.withValues(alpha: 0.60);
        return Tooltip(
          message: !live && onlineN > 0
              ? '$tip · $onlineN of your friends here online'
              : tip,
          child: Container(
            margin: const EdgeInsets.only(left: 6),
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: live
                  ? scheme.primary.withValues(alpha: 0.14)
                  : textColor.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(Radii.sm),
              border: live
                  ? Border.all(color: scheme.primary.withValues(alpha: 0.35))
                  : null,
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 11, color: fg),
              const SizedBox(width: 3),
              Text(text,
                  style: TextStyle(
                      fontSize: 10.5,
                      height: 1.1,
                      fontWeight: FontWeight.w700,
                      color: fg)),
              if (!live && onlineN > 0) ...[
                const SizedBox(width: 4),
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                      color: Color(0xFF34C759), shape: BoxShape.circle),
                ),
                const SizedBox(width: 2),
                Text('$onlineN',
                    style: TextStyle(
                        fontSize: 10.5,
                        height: 1.1,
                        fontWeight: FontWeight.w700,
                        color: fg)),
              ],
            ]),
          ),
        );
      },
    );
  }

  /// Up to three member photos overlapping on a photo-less group's plate.
  Widget _groupFacePile(List<Map> people, double face, ColorScheme scheme) {
    final shown = people.take(3).toList();
    final r = face * (shown.length == 1 ? 0.5 : 0.32);
    final spots = shown.length == 1
        ? const [Alignment.center]
        : shown.length == 2
            ? const [Alignment(-0.45, -0.25), Alignment(0.45, 0.25)]
            : const [
                Alignment(-0.5, -0.4),
                Alignment(0.5, -0.4),
                Alignment(0, 0.5),
              ];
    return SizedBox(
      width: face,
      height: face,
      child: Stack(children: [
        for (var i = 0; i < shown.length; i++)
          Align(
            alignment: spots[i],
            child: Container(
              padding: const EdgeInsets.all(1.5),
              decoration:
                  BoxDecoration(color: scheme.surface, shape: BoxShape.circle),
              child: InitialsAvatar(
                name: ContactNames.instance.displayName(
                    of: shown[i].cast<String, dynamic>(),
                    registered: (shown[i]['username'] ?? '?').toString()),
                radius: r,
                imageUrl: _avatarFull(shown[i]['avatar_url']),
              ),
            ),
          ),
      ]),
    );
  }

  /// Long-press on a group row: its quick sheet (same look as a friend's) —
  /// open, group call, pin, mute (a live switch), group info.
  void _groupRowMenu(Map<String, dynamic> g, String name) {
    final scheme = Theme.of(context).colorScheme;
    final gid = (g['id'] as num?)?.toInt() ?? -1;
    final members =
        ((g['members'] as List?) ?? const []).whereType<Map>().toList();
    final others = members
        .where((m) => (m['user_id'] as num?)?.toInt() != _myUserId)
        .toList();
    // Online the same way the row counts it: friends only, live presence.
    final presence = ref.read(presenceProvider);
    final friendIds = {
      for (final f in _allFriends) (f['id'] as num?)?.toInt(),
    };
    final onlineN = others.where((m) {
      final id = (m['user_id'] as num?)?.toInt();
      return id != null && friendIds.contains(id) && presence.isOnline(id);
    }).length;
    final avatar = _avatarFull(g['avatar_url']);
    final face = avatar == null && others.isNotEmpty
        ? _groupFacePile(others, 44, scheme)
        : CircleAvatar(
            radius: 22,
            backgroundColor: scheme.primaryContainer,
            backgroundImage: avatar != null
                ? authNetworkImageProvider(avatar, mediaAuthHeaders(avatar), cacheSize: 132)
                : null,
            child: avatar == null
                ? Icon(Icons.groups_rounded,
                    color: scheme.onPrimaryContainer, size: 24)
                : null,
          );
    _showQuickSheet(
      header: _quickSheetHeader(
        scheme,
        face: face,
        title: name,
        subtitle: [
          '${members.length} members',
          if (onlineN > 0) '$onlineN online',
          if (GroupMeta.instance.isMuted(gid)) 'muted',
        ].join(' · '),
      ),
      actions: (ctx) => [
        ListTile(
          leading: _sheetIcon(scheme, Icons.chat_bubble_rounded),
          title: const Text('Open group'),
          onTap: () {
            Navigator.pop(ctx);
            openGroupInPanel(g);
          },
        ),
        ListTile(
          leading: _sheetIcon(scheme, Icons.groups_rounded),
          title: const Text('Group call'),
          onTap: () {
            Navigator.pop(ctx);
            _startGroupCall(g);
          },
        ),
        Builder(builder: (_) {
          final pinned = _pinnedChats.contains(_pinKeyOf(g));
          return ListTile(
            leading: _sheetIcon(scheme,
                pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded),
            title: Text(pinned ? 'Unpin group' : 'Pin group to the top'),
            onTap: () {
              Navigator.pop(ctx);
              _togglePinChat(g);
            },
          );
        }),
        // Mute: a live switch — the sheet stays open and shows the state.
        ListenableBuilder(
          listenable: GroupMeta.instance,
          builder: (_, _) {
            final muted = GroupMeta.instance.isMuted(gid);
            return SwitchListTile(
              secondary: _sheetIcon(
                  scheme,
                  muted
                      ? Icons.notifications_off_rounded
                      : Icons.notifications_active_rounded),
              title: const Text('Mute notifications'),
              subtitle: Text(muted
                  ? 'Muted — no alerts; it stays in your list'
                  : 'No alerts from this group; it stays in the list'),
              value: muted,
              // Home listens to GroupMeta and repaints the row itself.
              onChanged: (_) => GroupMeta.instance.toggleMute(gid),
            );
          },
        ),
        ListTile(
          leading: _sheetIcon(scheme, Icons.info_outline_rounded),
          title: const Text('Group info'),
          subtitle: const Text('Members, photo, name, leave'),
          onTap: () {
            Navigator.pop(ctx);
            openGroupInPanel(g);
            _openGroupInfo();
          },
        ),
      ],
    );
  }

  /// A group conversation row in the unified chat list. Tapping opens the group
  /// inside the chat panel (never a full-window route).
  /// True when [friendId] shares a Space (bond) with me.
  bool _isBondedFriend(int friendId) => _bondWith(friendId) != null;

  /// True when [friendId] is my Harmony partner — the other member of my
  /// primary (hero) Space. Only they get the bond ring around their photo,
  /// so it stays special however many Spaces I share.
  bool _isHarmonyPartner(int friendId) {
    final s = _primarySpace;
    if (s == null) return false;
    // Not until they accept the bond.
    final st = s['status'];
    if (st != null && st != 'active') return false;
    for (final m in ((s['members'] as List?) ?? const []).whereType<Map>()) {
      if ((m['id'] as num?)?.toInt() == friendId) return true;
    }
    return false;
  }

  /// Small mark before the tile's time for a pinned chat: a heart for a
  /// bonded partner (Aluta's signature), a pin for everyone else.
  /// The unread count pill: theme colour; soft grey when muted; [ring]
  /// outlines it when it sits on the 🎧 button's corner.
  Widget _unreadBadge(ColorScheme scheme, Color textColor, int unread,
      {bool muted = false, Color? ring, String? who}) {
    return Container(
      constraints: const BoxConstraints(minWidth: 18),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: muted ? textColor.withValues(alpha: 0.18) : scheme.primary,
        borderRadius: BorderRadius.circular(Radii.md),
        border: ring == null ? null : Border.all(color: ring, width: 2),
      ),
      // New messages roll the number up (3 → 7), with one small pop.
      child: CountUp(
        value: unread,
        // Rows are reused as the list moves: never roll from another
        // chat's number.
        who: who,
        text: (n) => Text(
          n > 99 ? '99+' : '$n',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: muted ? textColor.withValues(alpha: 0.75) : scheme.onPrimary,
            fontSize: 10,
            fontWeight: FontWeight.bold,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }

  Widget _pinMark(Map<String, dynamic> m, ColorScheme scheme) {
    if (!_pinnedChats.contains(_pinKeyOf(m))) return const SizedBox.shrink();
    final bonded = m['is_group'] != true &&
        _isBondedFriend((m['id'] as num?)?.toInt() ?? -1);
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Tooltip(
        message: bonded ? 'Pinned · your bond' : 'Pinned',
        child: Icon(
          bonded ? Icons.favorite_rounded : Icons.push_pin_rounded,
          size: 12,
          color: scheme.primary.withValues(alpha: bonded ? 1 : 0.75),
        ),
      ),
    );
  }

  Widget _buildGroupTile(
      Map<String, dynamic> g, Color textColor, ColorScheme scheme) {
    final title = (g['title'] as String?)?.trim();
    final name = (title == null || title.isEmpty) ? 'Group' : title;
    final lastMsg = _previewText(g['last_message'] as String? ?? '');
    final lastTime = (g['last_timestamp'] ?? '').toString();
    final unread = (g['unread_count'] as num?)?.toInt() ?? 0;
    final hasUnread = unread > 0;
    final avatar = _avatarFull(g['avatar_url']);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Live "typing…" on the GROUP tile when a member is typing in this group —
    // prefixed with that friend's first name so you know who it is.
    final gid = (g['id'] as num?)?.toInt() ?? -1;
    final isTyping = _groupTypingTimers.containsKey(gid);
    final typingName = _groupTypingNames[gid] ?? '';
    // ── What the row tells at a glance ──
    final members = ((g['members'] as List?) ?? const [])
        .whereType<Map>()
        .toList();
    final others = members
        .where((m) => (m['user_id'] as num?)?.toInt() != _myUserId)
        .toList();
    // Online = members who are MY FRIENDS and online right now. Aluta only
    // shares presence between friends (privacy), so a non-friend member is
    // never shown online from a stale snapshot — the count is live and true.
    final presence = ref.watch(presenceProvider);
    final friendIds = {
      for (final f in _allFriends) (f['id'] as num?)?.toInt(),
    };
    final onlineN = others.where((m) {
      final id = (m['user_id'] as num?)?.toInt();
      return id != null && friendIds.contains(id) && presence.isOnline(id);
    }).length;
    // Who wrote the last message ("Lorraine: …" / "You: …").
    final lastSenderId = (g['last_sender_id'] as num?)?.toInt();
    String lastWho = '';
    if (lastSenderId != null && lastMsg.isNotEmpty) {
      if (lastSenderId == _myUserId) {
        lastWho = 'You';
      } else {
        for (final m in members) {
          if ((m['user_id'] as num?)?.toInt() == lastSenderId) {
            lastWho = ContactNames.instance
                .displayName(
                    of: m.cast<String, dynamic>(),
                    registered: (m['username'] ?? '').toString())
                .split(' ')
                .first;
            break;
          }
        }
      }
    }
    final muted = GroupMeta.instance.isMuted(gid);
    final dj = GroupMeta.instance.djOf(gid);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
      // Photo outside the card, like a friend's row (same geometry).
      child: LayoutBuilder(builder: (context, box) {
      final narrow = box.maxWidth < 330;
      final face = narrow ? 50.0 : 56.0; // slot = face + 8 = the card's 64 px height
      return Row(children: [
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () =>
            _isSharing ? _sendShareTo(group: g) : openGroupInPanel(g),
        // A group call or a group Listen Together live in this group →
        // the live ring takes the photo's rim (same slot, no size change);
        // otherwise the quiet grey plate.
        child: ListenableBuilder(
          listenable: Listenable.merge([
            GroupCallService.instance.ongoingCalls,
            LiveRoomsRegistry.instance,
          ]),
          builder: (context, _) {
            final calls = GroupCallService.instance.ongoingCalls.value;
            final gcs = GroupCallService.instance;
            final inCall = calls.containsKey(gid) ||
                (gcs.room == gid && gcs.phase != GroupCallPhase.idle);
            // A Listen Together room live in this group — mine, or a
            // member's I could drop into.
            final listening =
                activeLiveSession?.controller.conversationId == gid ||
                    LiveRoomsRegistry.instance.roomForConversation(gid) !=
                        null;
            final mode = inCall
                ? RingMode.call
                : (listening ? RingMode.together : RingMode.none);
            final photo = PresenceRingAvatar(
              key: ValueKey('gring-$gid'),
              face: face,
              mode: mode,
              color: scheme.primary,
              color2: const Color(0xFFF2A541),
              gapColor: scheme.surface,
              // No group photo → a face pile of up to three members, so a
              // photo-less group is still recognisable.
              child: avatar == null && others.isNotEmpty
                  ? _groupFacePile(others, face, scheme)
                  : CircleAvatar(
                      radius: face / 2,
                      backgroundColor: scheme.primaryContainer,
                      backgroundImage: avatar != null
                          ? authNetworkImageProvider(
                              avatar, mediaAuthHeaders(avatar), cacheSize: 150)
                          : null,
                      child: avatar == null
                          ? Icon(Icons.groups_rounded,
                              color: scheme.onPrimaryContainer,
                              size: face * 0.55)
                          : null,
                    ),
            );
            // Remember where this photo is: opening the group flies it
            // into the chat header, like a friend's photo.
            return Builder(builder: (photoCtx) {
              _groupAvatarCtx[gid] = photoCtx;
              return FlightHome(
                rowKey: 'g$gid',
                child: mode == RingMode.none
                    ? _circlePlate(scheme, isDark, photo)
                    : photo,
              );
            });
          },
        ),
      ),
      SizedBox(width: narrow ? 3 : 4),
      Expanded(
      // Same swipes as a friend's tile: RIGHT starts the group call, LEFT
      // opens the group — the colour blooms across and it fires on its own.
      child: _PressDip(
      child: ClipRRect(
      borderRadius: BorderRadius.circular(Radii.lg),
      child: SwipeActionTile(
      key: ValueKey('group-${g['id']}'),
      rightIcon: Icons.groups_rounded,
      rightLabel: 'Group call',
      onSwipeRight: _isSharing ? null : () => _startGroupCall(g),
      onSwipeLeft: () =>
          _isSharing ? _sendShareTo(group: g) : openGroupInPanel(g),
      child: Material(
      color: Colors.transparent,
      child: InkWell(
      onTap: () => _isSharing ? _sendShareTo(group: g) : openGroupInPanel(g),
      onLongPress: _isSharing
          ? null
          : () {
              Haptics.holdInk();
              _groupRowMenu(g, name);
            },
      borderRadius: BorderRadius.circular(Radii.lg),
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        // Unread (and not muted) → the same accent edge + tint as a friend.
        foregroundDecoration: hasUnread && !muted
            ? BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.lg),
                border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.40)),
              )
            : null,
        decoration: hasUnread && !muted
            ? BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.lg),
                color: Color.alphaBlend(
                    scheme.primary.withValues(alpha: isDark ? 0.07 : 0.045),
                    isDark ? scheme.surfaceContainerHigh : scheme.surface),
                boxShadow: _circleTileDecoration(scheme, isDark).boxShadow,
              )
            : _circleTileDecoration(scheme, isDark),
        child: Stack(children: [
        // Pinned → the same short accent strip as a friend's card.
        if (_pinnedChats.contains(_pinKeyOf(g)))
          Positioned(
            left: 0,
            top: 12,
            bottom: 12,
            child: IgnorePointer(
              child: Container(
                width: 3,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.85),
                  borderRadius:
                      const BorderRadius.horizontal(right: Radius.circular(3)),
                ),
              ),
            ),
          ),
        Padding(
        // Right 14: the time and the unread badge breathe inside the card
        // (they sat on its edge and looked cut off).
        padding: const EdgeInsets.fromLTRB(10, 9, 14, 9),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      // The group's NAME first (its identity), then a quiet
                      // members count after it — smaller, muted, so it reads
                      // as a detail of the name, not part of it: Family · 👥 4
                      Flexible(
                        child: Builder(builder: (nameCtx) {
                        _groupNameCtx[gid] = nameCtx;
                        return FlightHome(
                        rowKey: 'g$gid',
                        child: Text.rich(
                          TextSpan(
                              children: matchSpans(name, _searchQuery,
                                  const TextStyle(
                                      backgroundColor: Color(0x66FFC107)))),
                          style: TextStyle(
                            fontWeight:
                                hasUnread ? FontWeight.bold : FontWeight.w500,
                            fontSize: 14,
                            color: textColor,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ));
                        }),
                      ),
                      if (muted)
                        Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Tooltip(
                            message: 'Muted',
                            child: Icon(Icons.notifications_off_rounded,
                                size: 13,
                                color: textColor.withValues(alpha: 0.45)),
                          ),
                        ),
                      // Members · online — or, while something is live in
                      // the group, what's on (🎧 jam / 📞 call).
                      _groupStatusPill(gid, members.length, onlineN,
                          textColor, scheme),
                      if (dj != null)
                        Flexible(
                          child: Padding(
                            padding: const EdgeInsets.only(left: 5),
                            child: Tooltip(
                              message: 'Jam DJ of the week',
                              child: Text('👑 ${dj.split(' ').first}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color:
                                          textColor.withValues(alpha: 0.6))),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  ValueListenableBuilder<int>(
                      valueListenable: Drafts.revision,
                      builder: (context, _, _) {
                    // Several of the group on the same song → say so (the
                    // group's header offers "Start a jam").
                    final shared =
                        isTyping ? null : _groupSharedSong(members);
                    if (shared != null) {
                      return Text(
                        '🎶 ${shared.count} of you are on “${shared.title}”',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: accentInk(scheme),
                          fontWeight: FontWeight.w600,
                        ),
                      );
                    }
                    final draft = Drafts.ofGroup(g['id']);
                    if (draft != null && !isTyping) {
                      return _draftLine(scheme, textColor, draft);
                    }
                    if (isTyping) {
                      return Text(
                        typingName.isEmpty
                            ? 'typing…'
                            : '$typingName typing…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: accentInk(scheme),
                          fontStyle: FontStyle.italic,
                          fontWeight: FontWeight.w600,
                        ),
                      );
                    }
                    final base = TextStyle(
                      fontSize: 12.5,
                      color: hasUnread
                          ? textColor.withAlpha(200)
                          : textColor.withAlpha(110),
                      fontWeight:
                          hasUnread ? FontWeight.w500 : FontWeight.normal,
                    );
                    return Text.rich(
                      lastMsg.isEmpty
                          ? TextSpan(
                              text: 'Tap to open the group', style: base)
                          : TextSpan(style: base, children: [
                              // Who said it, like every group chat list.
                              if (lastWho.isNotEmpty)
                                TextSpan(
                                    text: '$lastWho: ',
                                    style: base.copyWith(
                                        fontWeight: FontWeight.w700,
                                        color: textColor.withAlpha(
                                            hasUnread ? 220 : 150))),
                              ...previewSpans(lastMsg, base,
                                  codeBg: textColor.withValues(alpha: 0.12),
                                  highlightBg: const Color(0x66FFC107),
                                  mention: accentInk(scheme)),
                            ]),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    );
                  }),
                ],
              ),
            ),
            const SizedBox(width: 4),
            // Right column: the time, then 📌 / 🔕, "@" and the unread badge.
            // No call button — a group call is a swipe right.
            Builder(builder: (_) {
              final tagged = _groupMentions.containsKey(gid);
              final pinned = _pinnedChats.contains(_pinKeyOf(g));
              return Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    _formatFriendTimestamp(lastTime),
                    style: TextStyle(
                      fontSize: 11,
                      color: hasUnread
                          ? scheme.primary
                          : textColor.withAlpha(110),
                      fontWeight:
                          hasUnread ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                  if (pinned || muted || hasUnread || tagged) ...[
                    const SizedBox(height: 4),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      _pinMark(g, scheme),
                      if (muted)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Icon(Icons.notifications_off_rounded,
                              size: 12, color: textColor.withAlpha(110)),
                        ),
                      // "@" = someone tagged me here.
                      if (tagged)
                        Container(
                          margin: EdgeInsets.only(right: hasUnread ? 4 : 0),
                          padding: const EdgeInsets.all(2.5),
                          decoration: BoxDecoration(
                            color: muted
                                ? textColor.withValues(alpha: 0.35)
                                : scheme.primary,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.alternate_email_rounded,
                              size: 11, color: scheme.onPrimary),
                        ),
                      if (hasUnread)
                        _unreadBadge(scheme, textColor, unread,
                            muted: muted, who: 'g$gid'),
                    ]),
                  ],
                ],
              );
            }),
          ],
        ),
      ),
        ]), // pinned strip Stack
      ),
      ),
      ))),
      ), // _PressDip
      ),
      ]);
      }),
    );
  }

  // ── Live Room slot ─────────────────────────────────────────────────────────
  // The "Live Room · Your Circle" slot, now real (C1). Three states: I'm hosting
  // a room, a friend is hosting one I can drop into, or nobody's live (start one).
  Widget _buildLiveRoomSlot(ColorScheme scheme) {
    // Rebuild when the live-session state flips (dropped in / left / hosting),
    // not just when the room registry changes — otherwise the card stays on
    // "Drop in" after you've already joined the room it's advertising.
    ref.watch(liveSessionProvider);
    return ListenableBuilder(
      listenable: LiveRoomsRegistry.instance,
      builder: (context, _) {
        final dark = Theme.of(context).brightness == Brightness.dark;
        final active = activeLiveSession;
        final hostingRoom = active != null && active.isHost && active.isRoom;
        final reg = LiveRoomsRegistry.instance;
        if (hostingRoom) {
          return _liveRoomShell(scheme, dark,
              child: _liveRoomHostingBody(scheme, active));
        }
        // Already in a live session (dropped into a room, or a 1:1 listen) —
        // never invite a "drop in" on top of it; that produced the intermixed
        // state where the card kept offering the very room you're in. Show an
        // "open" affordance instead.
        if (active != null) {
          return _liveRoomShell(scheme, dark,
              child: _liveRoomInSessionBody(scheme, active));
        }
        if (reg.hasRooms) {
          return _liveRoomShell(scheme, dark,
              child: _liveRoomDropInBody(scheme, reg.mostRecent!, reg.count));
        }
        return _liveRoomShell(scheme, dark, child: _liveRoomStartBody(scheme));
      },
    );
  }

  Widget _liveRoomShell(ColorScheme scheme, bool dark, {required Widget child}) {
    return Container(
      // No horizontal margin: the Our Space hero and this card both inherit the
      // list's symmetric horizontal:6 padding, so they float with equal left/
      // right margins and line up on desktop, Android AND web.
      margin: const EdgeInsets.fromLTRB(0, 2, 0, 12),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.xl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.surfaceContainerHighest,
            scheme.primary.withAlpha(dark ? 46 : 24),
          ],
        ),
        border: Border.all(color: scheme.primary.withAlpha(90)),
        boxShadow: [
          BoxShadow(
            color: scheme.primary.withValues(alpha: dark ? 0.20 : 0.14),
            blurRadius: Depth.lg,
            offset: const Offset(0, 8),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.30 : 0.06),
            blurRadius: Depth.sm,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                    color: scheme.primary, shape: BoxShape.circle),
              ),
              const SizedBox(width: 7),
              Text(
                'LIVE ROOM · YOUR CIRCLE',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.1,
                  color: accentInk(scheme),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }

  Widget _liveRoomStartBody(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Listen together, in real time',
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: scheme.onSurface)),
        const SizedBox(height: 4),
        Text(
          'Start a room and your circle can drop in — no ads, and the app goes '
          'quiet the moment someone joins.',
          style: TextStyle(
              fontSize: 12, height: 1.35, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _startRoomFlow,
          icon: const Icon(Icons.play_arrow_rounded, size: 18),
          label: const Text('Start a room'),
          style: FilledButton.styleFrom(
              elevation: Depth.low,
              shadowColor: scheme.primary.withValues(alpha: 0.5),
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 10)),
        ),
      ],
    );
  }

  Widget _liveRoomDropInBody(
      ColorScheme scheme, Map<String, dynamic> room, int count) {
    final host = ContactNames.instance.displayName(
        userId: room['host_id'],
        registered: (room['host_username'] ?? 'A friend').toString());
    final track = room['track'] as Map?;
    final title = (track?['title'] ?? '').toString();
    // A GROUP jam room says which group it's playing for.
    final cid = room['conversation_id'];
    String? group;
    if (cid != null) {
      for (final g in _groups) {
        if (g['id'] == cid) {
          final t = (g['title'] ?? '').toString().trim();
          group = t.isEmpty ? 'your group' : t;
          break;
        }
      }
      group ??= 'a group';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(group == null
                ? '$host is hosting a room'
                : '$host is playing for $group',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: scheme.onSurface)),
        if (title.isNotEmpty) ...[
          const SizedBox(height: 3),
          Row(
            children: [
              Icon(Icons.graphic_eq_rounded, size: 14, color: accentInk(scheme)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.5, color: scheme.onSurfaceVariant)),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            FilledButton.icon(
              onPressed: () => _dropIntoRoom(room),
              icon: const Icon(Icons.headphones_rounded, size: 18),
              label: const Text('Drop in'),
              style: FilledButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10)),
            ),
            if (count > 1) ...[
              const SizedBox(width: 8),
              TextButton(
                onPressed: _roomsSheet,
                child: Text('+${count - 1} more'),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _liveRoomHostingBody(ColorScheme scheme, ActiveLiveSession active) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Your room is live',
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: scheme.onSurface)),
        const SizedBox(height: 3),
        Text('Your circle can drop in and listen with you.',
            style:
                TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _openMyRoom,
          icon: const Icon(Icons.open_in_full_rounded, size: 18),
          label: const Text('Open room'),
          style: FilledButton.styleFrom(
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 10)),
        ),
      ],
    );
  }

  // Shown on the Live Room card when you're already IN a live session (a room
  // drop-in or a 1:1 listen) — a quiet "you're listening" with a way back in,
  // instead of inviting you to drop into the session you're already in.
  Widget _liveRoomInSessionBody(ColorScheme scheme, ActiveLiveSession active) {
    final sub = active.isRoom
        ? "In ${active.peerName}'s room"
        : "Listening with ${active.peerName}";
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text("You're listening",
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: scheme.onSurface)),
        const SizedBox(height: 3),
        Text(sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _openMyRoom,
          icon: const Icon(Icons.open_in_full_rounded, size: 18),
          label: const Text('Open'),
          style: FilledButton.styleFrom(
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 10)),
        ),
      ],
    );
  }

  // As the playlist names it (tidied, your edits first).
  String _roomTitleFromPath(String path) => displayLabelForPath(path);

  /// Start a room: from the song already playing (one tap), else pick one.
  Future<void> _startRoomFlow() async {
    // Hosting streams the song UP — make sure the connection can carry it.
    if (!await ensureListenTogetherNet(context,
        host: true,
        retry: _startRoomFlow,
        sendInstead: playbackBus.onShareToChat)) {
      return;
    }
    if (!mounted) return;
    // Web has no file paths — host from the lite player's loaded song bytes.
    if (kIsWeb) {
      await _startRoomFlowWeb();
      return;
    }
    final playing = playbackBus.isPlaying?.call() ?? false;
    final curPath = playbackBus.currentPath?.call();
    String? path;
    int startPos = 0;
    if (playing && curPath != null && curPath.isNotEmpty) {
      path = curPath;
      startPos = playbackBus.currentPositionMs?.call() ?? 0;
    } else {
      path = await _pickRoomTrack();
    }
    if (path == null || !mounted) return;

    Uint8List bytes;
    try {
      bytes = Uint8List.fromList(await readFileBytes(path));
    } catch (_) {
      if (mounted) {
        showToast(context, 'Could not read that track.',
            type: ToastType.error);
      }
      return;
    }
    if (bytes.isEmpty) {
      if (mounted) {
        showToast(context, 'That track appears to be empty.',
            type: ToastType.error);
      }
      return;
    }

    final token = await getToken();
    final myUserId = _myUserId;
    if (token == null || myUserId == null || !mounted) return;
    // Stop the local player so the song isn't also heard outside the room.
    playbackBus.onPause?.call();

    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => LiveSessionScreen.roomHost(
        token: token,
        myUserId: myUserId,
        audioBytes: bytes,
        title: _roomTitleFromPath(path!),
        startPositionMs: startPos,
      ),
    ));
  }

  /// Web: host a room from the lite player's currently-loaded song. Its bytes
  /// + title are published on playbackBus by WebMusicPanel, so no file path (or
  /// "load songs first" dead-end) is needed — as long as a song is loaded.
  Future<void> _startRoomFlowWeb() async {
    final bytes = playbackBus.currentBytes?.call();
    final title = playbackBus.currentTitle?.call();
    if (bytes == null || bytes.isEmpty || title == null || title.isEmpty) {
      showToast(
          context, 'Load a song in the music player first, then start a room.',
          type: ToastType.info);
      return;
    }
    final startPos = playbackBus.currentPositionMs?.call() ?? 0;
    final token = await getToken();
    final myUserId = _myUserId;
    if (token == null || myUserId == null || !mounted) return;
    playbackBus.onPause?.call(); // stop local playback; the room takes over
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => LiveSessionScreen.roomHost(
        token: token,
        myUserId: myUserId,
        audioBytes: bytes,
        title: title,
        startPositionMs: startPos,
      ),
    ));
  }

  Future<String?> _pickRoomTrack() async {
    final paths = List<String>.from(playlistNotifier.value);
    if (paths.isEmpty) {
      showToast(context, 'Open the music player and load some songs first.',
          type: ToastType.info);
      return null;
    }
    final scheme = Theme.of(context).colorScheme;
    return showAdaptiveSheet<String>(
      context: context,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: scheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2))),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
              child: Row(children: [
                Text('Pick the opening song',
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: scheme.onSurface)),
              ]),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: paths.length,
                itemBuilder: (c, i) => ListTile(
                  leading: SongArt(
                      path: paths[i],
                      title: displayTitleForPath(paths[i]),
                      artist: displayArtistForPath(paths[i]),
                      size: 40,
                      radius: Radii.md,
                      fallback: Icon(Icons.music_note_rounded,
                          color: accentInk(scheme))),
                  title: Text(_roomTitleFromPath(paths[i]),
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => Navigator.pop(ctx, paths[i]),
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _dropIntoRoom(Map<String, dynamic> room) async {
    final token = await getToken();
    final myUserId = _myUserId;
    if (token == null || myUserId == null || !mounted) return;
    final sid = (room['session_id'] ?? '').toString();
    if (sid.isEmpty) return;
    // Make sure it's still live before joining (a missed "ended" notice
    // would otherwise open a dead room).
    await LiveRoomsRegistry.instance.loadSnapshot();
    if (!mounted) return;
    if (!LiveRoomsRegistry.instance.hasSession(sid) &&
        activeLiveSession?.controller.sessionId != sid) {
      showToast(context, 'That session has ended', type: ToastType.info);
      return;
    }
    final host = ContactNames.instance.displayName(
        userId: room['host_id'],
        registered: (room['host_username'] ?? 'Your friend').toString());
    final track =
        (room['track'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    if (!await ensureListenTogetherNet(context,
        host: false, peerName: host, retry: () => _dropIntoRoom(room))) {
      return;
    }
    if (!mounted) return;
    // Don't stack a second listener controller on top of an active session —
    // two sockets for the same user duel and never settle (empty queue, no
    // audio). Same room → just resume the screen we already have; a different
    // one → leave the stale session cleanly first.
    if (activeLiveSession != null) {
      final already = activeLiveSession!.controller.sessionId;
      if (already != null && already == sid) {
        Navigator.of(context).push(MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => LiveSessionScreen.resume(),
        ));
        return;
      }
      await endActiveLiveSession();
      ref.read(liveSessionProvider.notifier).stop();
      if (!mounted) return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => LiveSessionScreen.listener(
        token: token,
        myUserId: myUserId,
        sessionId: sid,
        track: track,
        peerName: host,
        myName: _username.isNotEmpty ? _username : null,
      ),
    ));
  }

  void _openMyRoom() {
    if (activeLiveSession == null) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => LiveSessionScreen.resume(),
    ));
  }

  void _roomsSheet() {
    final scheme = Theme.of(context).colorScheme;
    final rooms = LiveRoomsRegistry.instance.rooms;
    showAdaptiveSheet<void>(
      context: context,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: scheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2))),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
              child: Row(children: [
                Text('Live rooms',
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: scheme.onSurface)),
              ]),
            ),
            ...rooms.map((r) {
              final host = ContactNames.instance.displayName(
                  userId: r['host_id'],
                  registered: (r['host_username'] ?? 'Friend').toString());
              final tt = ((r['track'] as Map?)?['title'] ?? '').toString();
              return ListTile(
                leading: Icon(Icons.headphones_rounded, color: accentInk(scheme)),
                title:
                    Text(host, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: tt.isEmpty
                    ? null
                    : Text(tt, maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: TextButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _dropIntoRoom(r);
                  },
                  child: const Text('Drop in'),
                ),
              );
            }),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

/// A refresh icon that spins while its async reload runs, so a desktop/web tap
/// visibly registers instead of feeling dead. Keeps spinning a short minimum so
/// even an instant reload reads as "picked up".
class _RefreshSpinButton extends StatefulWidget {
  final Future<void> Function() onRefresh;
  final ColorScheme scheme;
  const _RefreshSpinButton({required this.onRefresh, required this.scheme});

  @override
  State<_RefreshSpinButton> createState() => _RefreshSpinButtonState();
}

class _RefreshSpinButtonState extends State<_RefreshSpinButton>
    with SingleTickerProviderStateMixin {
  AnimationController? _ctrlMade;
  AnimationController get _ctrl =>
      _ctrlMade ??= (AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  ));
  bool _busy = false;

  @override
  void dispose() {
    _ctrlMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  Future<void> _run() async {
    if (_busy) return;
    setState(() => _busy = true);
    _ctrl.repeat();
    final start = DateTime.now();
    try {
      await widget.onRefresh();
    } catch (_) {
      // Reload failures surface elsewhere; the spinner just needs to stop.
    }
    // Spin for at least ~650ms so a fast reload still feels acknowledged.
    final elapsed = DateTime.now().difference(start).inMilliseconds;
    if (elapsed < 650) {
      await Future<void>.delayed(Duration(milliseconds: 650 - elapsed));
    }
    if (!mounted) return;
    _ctrl.stop();
    _ctrl.value = 0;
    setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Tactile(enabled: !_busy, child: IconButton(
      onPressed: _busy ? null : _run,
      tooltip: 'Refresh',
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      iconSize: 17,
      color: widget.scheme.onSurfaceVariant,
      icon: RotationTransition(
        turns: _ctrl,
        child: const Icon(Icons.refresh_rounded),
      ),
    ));
  }
}

/// A Circle card dips a touch under the finger (Aluta's tactile press, like
/// the music keys) — purely visual; taps/swipes pass straight through.
class _PressDip extends StatefulWidget {
  const _PressDip({required this.child});
  final Widget child;
  @override
  State<_PressDip> createState() => _PressDipState();
}

class _PressDipState extends State<_PressDip> {
  bool _down = false;
  void _set(bool v) {
    if (_down != v && mounted) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (_) => _set(true),
        onPointerUp: (_) => _set(false),
        onPointerCancel: (_) => _set(false),
        child: AnimatedScale(
          scale: _down ? 0.98 : 1,
          duration: Motion.instant,
          curve: Curves.easeOut,
          child: widget.child,
        ),
      );
}

/// The hairline along the bottom of a listening friend's card: their song's
/// progress, creeping once a second (nothing when it can't be known). One
/// shared second clock for every card (widgets/spin_clock.dart), and only
/// the hairline repaints — the card isn't rebuilt each second.
class _CardProgressLine extends StatelessWidget {
  const _CardProgressLine(
      {required this.progress, required this.color, required this.track});
  final double? Function() progress;
  final Color color;
  final Color track;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 2.5,
        width: double.infinity,
        child: SecondPaint(
          painter: (repaint) => _ProgressLinePainter(
              repaint: repaint,
              progress: progress,
              color: color,
              track: track),
        ),
      );
}

class _ProgressLinePainter extends CustomPainter {
  _ProgressLinePainter({
    required Listenable repaint,
    required this.progress,
    required this.color,
    required this.track,
  }) : super(repaint: repaint);

  final double? Function() progress;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final v = progress();
    if (v == null) return;
    canvas.drawRect(Offset.zero & size, Paint()..color = track);
    canvas.drawRect(
        Rect.fromLTWH(0, 0, size.width * v.clamp(0.0, 1.0), size.height),
        Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ProgressLinePainter o) =>
      o.color != color || o.track != track || o.progress != progress;
}

/// A timestamp's zone at its end ("+03:00", "-0500").
final RegExp _zoneTail = RegExp(r'[+-]\d\d:?\d\d$');
