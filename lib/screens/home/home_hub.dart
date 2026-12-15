part of '../home_page.dart';

// The MOBILE two-layer switcher for the friend page. Instead of stacked headers,
// the two flagship layers live as compact toggle-PILLS in the header row (see
// _buildChatHeader): HARMONY and CIRCLE, each badged, the active one lit. Tapping
// a pill switches which layer fills the screen — so the lit pill IS the header
// and the whole area below is that layer's content, starting with its own
// contextual search bar. Both badges stay visible at all times, so any pending
// item (unread chats, a bond you can tune into) reaches the user at first glance.
// Desktop keeps both columns open (see home_friend_list.dart); this is narrow-only.
//
// A private extension on HomePageState (a library part). It never calls setState
// directly — the pill toggle delegates to HomePageState._setFriendLayer — so it
// stays clear of @protected.
extension _HomeHub on HomePageState {
  /// Mobile friend body: just the ACTIVE layer, its own contextual search at the
  /// top, content scrolling below. The Harmony/Circle pills that switch layers
  /// live in the header (_buildChatHeader).
  /// [layer] / [view] build a specific page (the swipe path's neighbour)
  /// instead of the current one.
  Widget _friendHubMobile(
      List<Map<String, dynamic>> harmonyEntries,
      List<Map<String, dynamic>> circleEntries,
      ColorScheme scheme,
      Color textColor,
      {String? layer,
      String? view,
      bool neighbour = false}) {
    final lay = layer ?? _friendLayer;
    final harmony = lay == 'harmony';
    if (lay == 'glow') return const GlowFeed();
    if (lay == 'pochi') return _pochiLayer();

    // HARMONY layer: a slim title line whose small 🔍 turns it into the
    // spaces filter (the same as the computer's column), then one list.
    // (Swiping between pages is the SectionSwipePath around all of this.)
    if (harmony) {
      return Column(
        children: [
          _layerColumnHeader(scheme, 'Harmony', Icons.favorite_rounded,
              'your closest, in tune', 0,
              onTitleTap: () => _scrollLayerToTop('harmony'),
              onSearch: _openHarmonySearch,
              searchTip: 'Search your spaces',
              // Phones: the Ozily bar already names the section, so the
              // line under it is the spaces' search box, not the name again.
              searching: _phoneHeader ||
                  _deskSplit ||
                  _harmonySearching ||
                  _spaceSearchCtrl.text.isNotEmpty,
              // A page sliding in under a swipe shows the title only: the
              // filter box (one focus node) lives on the real page alone.
              searchBox: neighbour ? null : _columnFilterBox(
                scheme,
                controller: _spaceSearchCtrl,
                focus: _harmonySearchFocus,
                hint: 'Search your spaces…',
                icon: Icons.favorite_rounded,
                onChanged: _filterSpaces,
                onClose: _closeHarmonySearch,
                alwaysOn: _phoneHeader || _deskSplit,
              )),
          const SizedBox(height: 2),
          Expanded(
            child: Stack(children: [
              OzilyRefresh(
                onRefresh: _onPullToRefresh,
                child: ListView.builder(
                  // Remembers where I'd scrolled: opening a chat replaces
                  // this list, and coming back rebuilds it — the key
                  // restores the position instead of jumping to the top.
                  key: const PageStorageKey<String>('harmony-list'),
                  controller: _harmonyScroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  // Room at the end for the corner record (a hidden
                  // player), so it never sits on the last row.
                  padding: const EdgeInsets.only(bottom: 72),
                  itemCount: harmonyEntries.length,
                  itemBuilder: (_, i) =>
                      _friendEntry(harmonyEntries, i, scheme, textColor),
                ),
              ),
              Positioned(
                right: 8,
                bottom: 14,
                child: _listTopChip(_harmonyScroll, scheme),
              ),
            ]),
          ),
        ],
      );
    }

    // CIRCLE layer — a space-savvy, consistent layout:
    //  • search (fixed)
    //  • Status & Stories: pinned but COLLAPSIBLE, so a user who just wants
    //    chats can reclaim the whole tray's height with one tap.
    //  • Listening now: still pops above the list when friends are live, but it
    //    sits in a HEIGHT-CAPPED box that scrolls internally once it passes a
    //    couple of rows — so many listeners can never shove the circle down.
    //  • "YOUR CIRCLE": a FIXED header above the scrolling chat list, so it is
    //    always pinned in view no matter what sits above it.
    //  • Any of the three can open at full height; All on the switcher
    //    brings the shared view back (see _circleSections).
    final listening = <Map<String, dynamic>>[];
    final circle = <Map<String, dynamic>>[];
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
      (zone == 'listening' ? listening : circle).add(e);
    }

    return Builder(
      builder: (context) => Column(
        children: [
          // (Search lives in the switcher row now: 🔍 → the row becomes
          // the search box for the open section.)
          ..._circleSections(listening, circle, scheme, textColor,
              wide: false, viewOverride: view),
        ],
      ),
    );
  }

  /// The CIRCLE sections below the search, shared by the phone layer and the
  /// desktop column. By default ('all') Status & Stories, Listening now and
  /// Your circle share the height. The switcher above opens any one of them
  /// at full height (Status as a grid, Listening / chats as full lists); All
  /// brings the shared view back.
  List<Widget> _circleSections(
      List<Map<String, dynamic>> listening,
      List<Map<String, dynamic>> circle,
      ColorScheme scheme,
      Color textColor,
      {required bool wide, String? viewOverride}) {
    // Status needs to know who "me" is (cold start may not yet): until then
    // the shared view stands in.
    final v0 = viewOverride ?? _circleView;
    final view = (v0 == 'stories' && _myUserId == null) ? 'all' : v0;
    final storiesUnseen = _storyGroups
        .where((g) =>
            !g.isMe && g.hasUnseen && !StoryMute.instance.isMuted(g.authorId))
        .length;
    // Once per launch: land on the section where something is waiting.
    // (Not for a neighbour page built under a swipe.)
    if (viewOverride == null) {
      _maybeSmartLanding(
          unread: _circleBadge(),
          newStatuses: storiesUnseen,
          live: listening.length);
    }
    final k = wide ? 'wide-' : '';
    return [
      // The 3D switcher, on every Circle view (All included): one row, one
      // place, to move between them. The sections below have no buttons of
      // their own.
      _circleSwitcher(
          scheme, storiesUnseen, listening, circle, textColor, view,
          neighbour: viewOverride != null, wide: wide),
      // Every change of section turns like a cube face (← forward, → back).
      Expanded(
        child: _CircleFlip(
          child: KeyedSubtree(
            key: ValueKey('${k}sec-$view'),
            child: _sectionBody(
                view, listening, circle, scheme, textColor, wide: wide),
          ),
        ),
      ),
      // Under a filter: carry the words into the deep search.
      if (viewOverride == null && _searchQuery.trim().length >= 2)
        _deepSearchBridge(scheme, wide: wide, query: _searchQuery),
    ];
  }

  /// "Search all messages for '…' ›" — opens the deep search with the
  /// words already typed, so nobody types twice.
  Widget _deepSearchBridge(ColorScheme scheme,
      {required bool wide, required String query}) {
    final q = query.trim();
    return Padding(
      padding: wide
          ? const EdgeInsets.fromLTRB(6, 0, 6, 10)
          : const EdgeInsets.only(bottom: 10),
      child: Material(
        color: scheme.primary.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(Radii.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openDeepSearch(q),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(children: [
              Icon(Icons.manage_search_rounded,
                  size: 18, color: accentInk(scheme)),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Search all messages for “$q”',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: accentInk(scheme))),
              ),
              Icon(Icons.chevron_right_rounded,
                  size: 20, color: accentInk(scheme)),
            ]),
          ),
        ),
      ),
    );
  }

  /// The body of one Circle view, filling the height below the switcher.
  Widget _sectionBody(
      String view,
      List<Map<String, dynamic>> listening,
      List<Map<String, dynamic>> circle,
      ColorScheme scheme,
      Color textColor,
      {required bool wide}) {
    final pad = wide
        ? const EdgeInsets.fromLTRB(6, 0, 6, 12)
        // Phone: room at the end for the corner record (a hidden player).
        : const EdgeInsets.only(bottom: 72);
    final k = wide ? 'wide-' : '';

    if (view == 'stories') {
      // The one Circle search box filters whichever section is maximised —
      // here, statuses by the name I know them by.
      final q = _searchQuery.trim();
      final groups = q.isEmpty
          ? _storyGroups
          : _storyGroups.where((g) {
              if (g.isMe) return true;
              final saved =
                  ContactNames.instance.nameFor((g.phone ?? '').trim()) ?? '';
              // Same forgiving match as the chats.
              return looseMatch(g.username, q) || looseMatch(saved, q);
            }).toList();
      return OzilyRefresh(
        onRefresh: _fetchStories,
        child: StoriesTray(
          apiBase: _apiBase,
          myUserId: _myUserId,
          myName: _username.isNotEmpty ? _username : 'You',
          myAvatarUrl: _myAvatar,
          groups: groups,
          onReload: _fetchStories,
          grid: true,
          searching: q.isNotEmpty,
          controller: _circleMaxScroll,
          onBackToAll: () => _goCircleView('all'),
        ),
      );
    }

    if (view == 'listening') {
      return OzilyRefresh(
        onRefresh: _onPullToRefresh,
        child: listening.isEmpty
            ? _emptyListening(scheme, _searchQuery.trim().isNotEmpty)
            : ListView.builder(
                key: PageStorageKey<String>('${k}listening-full'),
                controller: _circleMaxScroll,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: pad,
                itemCount: listening.length,
                itemBuilder: (_, i) =>
                    _friendEntry(listening, i, scheme, textColor),
              ),
      );
    }

    // 'chats' maximised = EVERY conversation in one full list (the live ones
    // first, as everywhere); 'all' keeps the listeners in their own zone.
    final chats = view == 'chats' ? [...listening, ...circle] : circle;
    final showListening = view == 'all' && listening.isNotEmpty;
    final list = Stack(children: [
      NotificationListener<UserScrollNotification>(
        // My own scrolling → don't yank the list for a new message now.
        onNotification: (_) {
          _lastUserScroll = DateTime.now();
          return false;
        },
        child: OzilyRefresh(
          onRefresh: _onPullToRefresh,
          child: chats.isNotEmpty
              ? ListView.builder(
                  // Back from a chat → right where I left the list.
                  key: PageStorageKey<String>(
                      view == 'chats' ? '${k}circle-full' : '${k}circle-list'),
                  controller: _circleScroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: pad,
                  itemCount: chats.length,
                  itemBuilder: (_, i) =>
                      _friendEntry(chats, i, scheme, textColor),
                )
              : (!showListening
                  ? _emptyConversations(scheme)
                  : ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: const [SizedBox(height: 220)],
                    )),
        ),
      ),
      // "↑ Top" once well down; "↑ 3 new" when chats got new messages
      // above me.
      if (chats.isNotEmpty)
        Positioned(
          right: 8,
          bottom: 14,
          child: _listTopChip(_circleScroll, scheme, countsNew: true),
        ),
    ]);
    if (view == 'chats') return list;
    return Column(children: [
      if (_myUserId != null) _collapsibleStories(scheme),
      if (showListening) ...[
        _listHeader(scheme, 'Listening now', listening.length),
        // Capped so a growing listener count scrolls WITHIN this zone instead
        // of pushing "Your circle" down — maximise it for the full list.
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: wide ? 220 : 190),
          child: ListView.builder(
            key: PageStorageKey<String>('${k}listening-list'),
            shrinkWrap: true,
            physics: const ClampingScrollPhysics(),
            padding: wide
                ? const EdgeInsets.symmetric(horizontal: 6)
                : EdgeInsets.zero,
            itemCount: listening.length,
            itemBuilder: (_, i) =>
                _friendEntry(listening, i, scheme, textColor),
          ),
        ),
      ],
      // Pinned "Your circle" header (fixed above the scrolling list).
      if (chats.isNotEmpty) _listHeader(scheme, 'Your circle'),
      Expanded(child: list),
    ]);
  }

  /// The Circle search hint follows the maximised section, so the box says
  /// what it will filter.
  String _circleSearchHintFor(String view) => switch (view) {
        'stories' => 'Search statuses…',
        'listening' => 'Search who\'s listening…',
        _ => 'Search chats & people…',
      };

  /// The 3D section switcher above every Circle view — one row:
  /// a sunken track with All · Status · Listening · Circle, the current one
  /// on a raised, lit "key" that SLIDES between segments (springy), each
  /// other segment showing what's waiting there (and breathing once when it
  /// grows). Tap → switch; tap the lit one or All → back to all; hold →
  /// peek. All is the one way back (no separate minimise button).
  /// Narrow → icons + counts.
  Widget _circleSwitcher(
      ColorScheme scheme,
      int storiesUnseen,
      List<Map<String, dynamic>> listening,
      List<Map<String, dynamic>> circle,
      Color textColor,
      String view,
      {bool neighbour = false, bool wide = false}) {
    final unread = _circleBadge();
    final isDark = scheme.brightness == Brightness.dark;
    final segs = <(String, IconData, String, int, String)>[
      ('all', Icons.dashboard_rounded, 'All', 0, ''),
      if (_myUserId != null)
        ('stories', Icons.auto_stories_rounded, 'Status', storiesUnseen,
            'new'),
      ('listening', Icons.headphones_rounded, 'Listening', listening.length,
          'live now'),
      ('chats', Icons.forum_rounded, 'Circle', unread, 'unread'),
    ];
    final sel = segs.indexWhere((s) => s.$1 == view).clamp(0, segs.length - 1);
    final pills = LayoutBuilder(builder: (context, cons) {
        // The track takes the row; the 🔍 action sits at its end (All is
        // the way back — no separate minimise button).
        // Desktop: the 🔍 lives in the column's title line, so the track
        // takes the whole row.
        final trackW = wide ? cons.maxWidth : cons.maxWidth - 38 - 6;
        final wideKeys = cons.maxWidth >= 560;
        _circleTrackFolded = trackW / segs.length < SlideTrack.labelWidth;
        return Row(children: [
          // Aluta's one sliding bar (Glow and search use the same).
          SizedBox(
            width: trackW,
            child: SlideTrack(
              count: segs.length,
              selected: sel,
              fold: true, // a very narrow phone: like Glow and search
              segment: (context, i, selected, labelled, onKey) => _switchSeg(
                scheme,
                segs[i],
                selected: selected,
                labelled: labelled,
                onThumb: onKey,
                tip: wideKeys
                    ? '   Alt+${HomePageState.kCircleViews.indexOf(segs[i].$1) + 1}'
                    : '',
                peek: () => _peekContent(
                    segs[i].$1, listening, circle, scheme, textColor),
              ),
            ),
          ),
          if (!wide) ...[
            const SizedBox(width: 6),
            _circleSearchButton(scheme, view, wideKeys),
          ],
        ]);
      });
    // Desktop: the search box is the column's title line, not this row —
    // never a second field on the same controller here.
    if (wide) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
        child: SizedBox(height: 38, child: pills),
      );
    }
    // Search: the row itself turns into the search box (like the message
    // composer reclaiming its row) — and back. Both stay mounted and
    // cross-fade, so nothing jumps and the box keeps its text.
    final searching = _circleSearching || _searchCtrl.text.isNotEmpty;
    const dur = Motion.standard;
    const curve = Curves.easeOutCubic;
    return Padding(
      // Exactly Harmony's search-pill spacing on each layout, so swiping
      // or looking across never shows the first row jump: desktop column
      // (6, 0, 6, 8), phone / web page (flush, 10 below).
      padding: wide
          ? const EdgeInsets.fromLTRB(6, 0, 6, 8)
          : const EdgeInsets.only(bottom: 10),
      child: SizedBox(
        height: 38,
        child: Stack(children: [
          // The hidden side is out of reach for taps, Tab focus and screen
          // readers alike (both stay mounted so nothing jumps).
          Positioned.fill(
            child: IgnorePointer(
              ignoring: searching,
              child: ExcludeFocus(
              excluding: searching,
              child: ExcludeSemantics(
              excluding: searching,
              child: AnimatedOpacity(
                opacity: searching ? 0 : 1,
                duration: dur,
                curve: curve,
                child: AnimatedSlide(
                  offset: searching ? const Offset(-0.06, 0) : Offset.zero,
                  duration: dur,
                  curve: curve,
                  child: pills,
                ),
              ),
              ),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !searching,
              child: ExcludeFocus(
              excluding: !searching,
              child: ExcludeSemantics(
              excluding: !searching,
              child: AnimatedOpacity(
                opacity: searching ? 1 : 0,
                duration: dur,
                curve: curve,
                child: AnimatedSlide(
                  offset: searching ? Offset.zero : const Offset(0.12, 0),
                  duration: dur,
                  curve: curve,
                  child: neighbour
                      ? _circleSearchReplica(scheme, view)
                      : _circleSearchBar(scheme, view, isDark),
                ),
              ),
              ),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  /// The 🔍 at the end of the switcher: searches the section that's open.
  Widget _circleSearchButton(ColorScheme scheme, String view, bool keys) {
    final what = switch (view) {
      'stories' => 'Search statuses',
      'listening' => "Search who's listening",
      'chats' => 'Search your circle',
      _ => 'Search chats & people',
    };
    final isDark = scheme.brightness == Brightness.dark;
    return Tooltip(
      message: keys ? '$what  (${_kMacKeys ? '⌘F' : 'Ctrl+F'})' : what,
      child: Material(
        color: isDark
            ? scheme.surfaceContainerHigh
            : scheme.surfaceContainerHighest,
        shape: CircleBorder(
            side: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.45))),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _openCircleSearch,
          child: SizedBox(
            width: 38,
            height: 38,
            child: Icon(Icons.search_rounded,
                size: 20, color: accentInk(scheme)),
          ),
        ),
      ),
    );
  }

  static bool get _kMacKeys => defaultTargetPlatform == TargetPlatform.macOS;

  /// The search box the row becomes: the open section's icon (so it's clear
  /// WHAT is being searched), the field, and × to close.
  Widget _circleSearchBar(ColorScheme scheme, String view, bool isDark) {
    final icon = switch (view) {
      'stories' => Icons.auto_stories_rounded,
      'listening' => Icons.headphones_rounded,
      'chats' => Icons.forum_rounded,
      _ => Icons.search_rounded,
    };
    // The whole pill is the field: tap anywhere on it to type. The pill's
    // own accent rim is the only focus sign (no theme box inside it).
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _circleSearchFocus.requestFocus,
      child: DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.xl),
        color: isDark
            ? scheme.surfaceContainerHigh
            : scheme.surfaceContainerHighest,
        border: Border.all(color: scheme.primary.withValues(alpha: 0.55)),
      ),
      child: Row(children: [
        const SizedBox(width: 12),
        Icon(icon, size: 18, color: accentInk(scheme)),
        const SizedBox(width: 8),
        Expanded(
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape):
                  _closeCircleSearch,
            },
            child: TextField(
              onTapOutside: unfocusOnTapOutside,
              controller: _searchCtrl,
              focusNode: _circleSearchFocus,
              onChanged: _filterFriends,
              textInputAction: TextInputAction.search,
              textAlignVertical: TextAlignVertical.center,
              style: TextStyle(fontSize: 14, color: scheme.onSurface),
              // Every edge + the fill set explicitly: the app theme's own
              // filled 12 px box with a red focus ring would otherwise draw
              // a second, smaller box inside the pill.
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
                hintText: _circleSearchHintFor(view),
                hintStyle: TextStyle(
                    fontSize: 14, color: scheme.onSurfaceVariant),
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: 'Close search',
          visualDensity: VisualDensity.compact,
          icon: Icon(Icons.close_rounded,
              size: 18, color: scheme.onSurfaceVariant),
          onPressed: _closeCircleSearch,
        ),
      ]),
      ),
    );
  }

  /// The same box on a page sliding in under a swipe: a picture only (no
  /// second text field on the same controller / focus).
  Widget _circleSearchReplica(ColorScheme scheme, String view) {
    final q = _searchCtrl.text;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.xl),
        color: scheme.surfaceContainerHigh,
        border: Border.all(color: scheme.primary.withValues(alpha: 0.55)),
      ),
      child: Row(children: [
        const SizedBox(width: 12),
        Icon(Icons.search_rounded, size: 18, color: accentInk(scheme)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(q.isEmpty ? _circleSearchHintFor(view) : q,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 14,
                  color: q.isEmpty
                      ? scheme.onSurfaceVariant
                      : scheme.onSurface)),
        ),
      ]),
    );
  }

  Widget _switchSeg(
    ColorScheme scheme,
    (String, IconData, String, int, String) s, {
    required bool selected,
    required bool labelled,
    required Color onThumb,
    required String tip,
    required Widget Function() peek,
  }) {
    final (key, icon, text, n, what) = s;
    final hot = n > 0 && !selected;
    // Tooltips use the shared view's full names ("Your circle", "Status &
    // Stories", "Listening now") — the segment shows the short one.
    final full = switch (key) {
      'stories' => 'Status & Stories',
      'listening' => 'Listening now',
      'chats' => 'Your circle',
      _ => 'All',
    };
    final message = (selected && key != 'all')
        ? 'Back to all'
        : (n > 0 && what.isNotEmpty ? '$full · $n $what' : full);
    return Tooltip(
      message: message + tip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // The lit one again → back to All; All again → glide to the top.
        onTap: () => !selected
            ? _goCircleView(key)
            : key == 'all'
                ? _scrollListToTop(_circleScroll)
                : _goCircleView('all'),
        // Hold → that section peeks over this one; let go → gone.
        onLongPressStart: selected
            ? null
            : (_) => _CirclePeek.show(context, peek(), text),
        onLongPressEnd: (_) => _CirclePeek.hide(),
        onLongPressCancel: _CirclePeek.hide,
        child: _PulseOnRise(
          value: n,
          color: scheme.primary,
          // Its colours follow the track's look (lit only under the water).
          child: Builder(builder: (ctx) {
            final lit = SlideTrackLook.lit(ctx, selected);
            final fg = lit
                ? onThumb
                : hot
                    ? accentInk(scheme)
                    : scheme.onSurfaceVariant;
            return SizedBox(
            height: 38,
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
                      child: Text(text,
                          maxLines: 1, overflow: TextOverflow.fade,
                          softWrap: false),
                    ),
                  ),
                ],
                if (hot) ...[
                  const SizedBox(width: 4),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      borderRadius: BorderRadius.circular(Radii.md),
                    ),
                    child: Text(n > 99 ? '99+' : '$n',
                        style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                            color: readableOn(scheme.primary))),
                  ),
                ],
              ],
            ),
          );
          }),
        ),
      ),
    );
  }

  /// What a held pill peeks: that section, read-only, in a floating card.
  Widget _peekContent(
      String key,
      List<Map<String, dynamic>> listening,
      List<Map<String, dynamic>> circle,
      ColorScheme scheme,
      Color textColor) {
    if (key == 'stories') {
      return StoriesTray(
        apiBase: _apiBase,
        myUserId: _myUserId,
        myName: _username.isNotEmpty ? _username : 'You',
        myAvatarUrl: _myAvatar,
        groups: _storyGroups,
        onReload: _fetchStories,
        grid: true,
      );
    }
    final rows = key == 'listening'
        ? listening
        : key == 'chats'
            ? [...listening, ...circle]
            : const <Map<String, dynamic>>[];
    if (rows.isEmpty) {
      return Center(
        child: Text(
            key == 'listening'
                ? 'Nobody is listening right now'
                : 'Nothing here yet',
            style: TextStyle(color: scheme.onSurfaceVariant)),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      itemCount: rows.length.clamp(0, 12),
      itemBuilder: (_, i) => _friendEntry(rows, i, scheme, textColor),
    );
  }

  /// Listening maximised, nobody live right now.
  Widget _emptyListening(ColorScheme scheme, bool searching) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(24, 48, 24, 0),
      children: [
        Icon(Icons.headphones_rounded,
            size: 36, color: scheme.onSurfaceVariant.withAlpha(150)),
        const SizedBox(height: 10),
        Text(
          searching
              ? 'No one listening matches that name'
              : 'Nobody in your circle is listening right now',
          textAlign: TextAlign.center,
          style: TextStyle(fontWeight: FontWeight.w700, color: scheme.onSurface),
        ),
        const SizedBox(height: 4),
        if (!searching)
          Text(
            'Play something — your friends see you here and can tune in.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
        const SizedBox(height: 14),
        Center(
          child: TextButton.icon(
            onPressed: () => _goCircleView('all'),
            icon: const Icon(Icons.dashboard_rounded, size: 16),
            label: const Text('Back to all'),
          ),
        ),
      ],
    );
  }

  /// The mobile CIRCLE "Status & Stories" tray — pinned at the top, but now
  /// COLLAPSIBLE. Its header is a tap target with a Hide/Show chevron; folding
  /// it away animates the tray shut and hands that height to the chat list.
  Widget _collapsibleStories(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: _toggleStories,
                borderRadius: BorderRadius.circular(Radii.sm),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 2, 6, 4),
                  child: Row(
                    children: [
                      Text(
                        'STATUS & STORIES',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.1,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        _storiesExpanded ? 'Hide' : 'Show',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: accentInk(scheme),
                        ),
                      ),
                      const SizedBox(width: 2),
                      AnimatedRotation(
                        turns: _storiesExpanded ? 0.0 : 0.5,
                        duration: Motion.quick,
                        child: Icon(Icons.keyboard_arrow_up_rounded,
                            size: 20, color: accentInk(scheme)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ]),
        AnimatedSize(
          duration: Motion.standard,
          curve: Curves.easeInOut,
          alignment: Alignment.topCenter,
          child: _storiesExpanded
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(6, 2, 6, 0),
                  child: StoriesTray(
                    apiBase: _apiBase,
                    myUserId: _myUserId,
                    myName: _username.isNotEmpty ? _username : 'You',
                    myAvatarUrl: _myAvatar,
                    groups: _storyGroups,
                    onReload: _fetchStories,
                    compact: true,
                  ),
                )
              : const SizedBox(width: double.infinity, height: 0),
        ),
        const SizedBox(height: 6),
        Container(height: 1, color: scheme.outlineVariant.withAlpha(45)),
        const SizedBox(height: 2),
      ],
    );
  }

  /// One layer toggle-pill for the mobile header: icon + label + badge, lit when
  /// active and calm when not. Tapping switches the whole friend body to it.
  Widget _layerTab(ColorScheme scheme, String key, String label, IconData icon,
      int badge,
      {bool compact = false,
      VoidCallback? onTap,
      GlobalKey? pillKey,
      int online = 0}) {
    final active = _friendLayer == key;
    // In the phone row the lit look (tint, rim, glow) is the water drop that
    // flows between the pills (LiquidPillRow), so the pill itself stays bare.
    final drop = pillKey != null;
    final lit = active && !drop;
    // Tight phones: the inactive pills drop their label (icon only).
    final showLabel = !compact || active;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Inactive pills read as real, tappable buttons too: a soft raised chip
    // with a brand-tinted hairline and an accent icon (not a faint outline).
    final idleBg = isDark
        ? scheme.surfaceContainerHigh
        : Color.alphaBlend(scheme.primary.withValues(alpha: 0.05), Colors.white);
    final idleFg = scheme.primary.withValues(alpha: isDark ? 0.85 : 0.78);
    return Tooltip(
      message: label,
      child: Material(
      color: Colors.transparent,
      child: Builder(builder: (pill) => InkWell(
        // Tapping the lit pill again → that list glides back to the top.
        // Otherwise the change ripples out from under THIS pill.
        onTap: onTap ??
            () => active
                ? _scrollLayerToTop(key)
                : _setFriendLayer(key, rippleFrom: _rippleXOf(pill)),
        borderRadius: BorderRadius.circular(Radii.xl),
        // In the phone row the water is the feedback — no ripple on top.
        splashFactory: drop ? NoSplash.splashFactory : null,
        highlightColor: drop ? Colors.transparent : null,
        // The badge FLOATS on the corner (Stack, no clip) instead of sitting
        // inline — so it adds zero width to the pill. A growing count (even
        // "99+") can never nudge the neighbouring pill; the two stay put.
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            AnimatedContainer(
              key: pillKey,
              // In step with the label unfolding (below) on tight phones.
              duration: compact ? _FoldLabel.duration : Motion.quick,
              // With the name: the pill changes as the water gets there.
              curve: compact ? _FoldLabel.curve : Curves.easeInOutCubic,
              padding: EdgeInsets.symmetric(
                  horizontal: showLabel ? 12 : 9, vertical: 7),
              decoration: BoxDecoration(
                color: lit
                    ? scheme.primary.withAlpha(30)
                    : active
                        ? Colors.transparent
                        : idleBg,
                borderRadius: BorderRadius.circular(Radii.xl),
                border: Border.all(
                  color: lit
                      ? scheme.primary.withAlpha(130)
                      : active
                          ? Colors.transparent
                          : scheme.primary
                              .withValues(alpha: isDark ? 0.40 : 0.30),
                  width: active ? 1 : 1.2,
                ),
                // Active lifts with an accent glow; idle sits on a soft shadow.
                boxShadow: active
                    ? !lit
                        ? const []
                        : [
                        BoxShadow(
                          color: scheme.primary.withValues(alpha: 0.26),
                          blurRadius: Depth.sm,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : [
                        BoxShadow(
                          color: Colors.black
                              .withValues(alpha: isDark ? 0.30 : 0.08),
                          blurRadius: Depth.sm,
                          offset: const Offset(0, 2),
                        ),
                      ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TweenAnimationBuilder<double>(
                    tween: Tween(end: showLabel ? 15 : 17),
                    duration: _FoldLabel.duration,
                    curve: _FoldLabel.curve,
                    builder: (_, size, _) => Icon(icon,
                        size: size, color: active ? scheme.primary : idleFg),
                  ),
                  // Tight phones: the label unfolds and fades in as the
                  // water arrives, fades and folds away as it leaves.
                  _FoldLabel(
                    shown: showLabel,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        label,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight:
                              active ? FontWeight.w800 : FontWeight.w600,
                          color: active ? scheme.onSurface : idleFg,
                        ),
                      ),
                    ),
                  ),
                  // How many of my people are online now: a small green
                  // "● N" inside the pill, after its name — part of the
                  // pill, not a sticker hanging off its edge.
                  if (online > 0)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: _onlineCountPill(online, inline: true),
                    ),
                ],
              ),
            ),
            if (badge > 0)
              Positioned(
                top: -6,
                right: -6,
                child: _hubBadgePill(scheme, badge),
              ),
          ],
        ),
      )),
      ),
    );
  }

  /// The little count pill used on the mobile layer pills AND the desktop column
  /// headers, so pending counts read the same everywhere.
  Widget _hubBadgePill(ColorScheme scheme, int count) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.primary,
        borderRadius: BorderRadius.circular(Radii.md),
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        style: TextStyle(
          color: scheme.onPrimary,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  /// CIRCLE badge — total unread across all DMs (Riverpod) + groups. This is the
  /// "pending to open" count that must reach the user at first glance.
  int _circleBadge() {
    final u = ref.watch(unreadProvider);
    int total = 0;
    for (final f in _allFriends) {
      final id = (f['id'] as num?)?.toInt();
      if (id != null) total += u.countFor(id);
    }
    for (final g in _groups) {
      // A muted group doesn't shout on the Circle tab either.
      final gid = (g['id'] as num?)?.toInt();
      if (gid != null && GroupMeta.instance.isMuted(gid)) continue;
      total += (g['unread_count'] as num?)?.toInt() ?? 0;
    }
    return total;
  }

  /// HARMONY badge — "pending to tune": distinct bonds in your Spaces who are
  /// listening RIGHT NOW (someone you could tune in with). Honest + live: it
  /// updates as presence changes, and reads 0 when nobody in your spaces is
  /// playing. (Live Rooms will add to this once C1 wires them up.)
  int _harmonyBadge() {
    // Steady: no badge popping on a pause or a song change.
    final presence = SteadyListening.instance;
    final seen = <int>{};
    for (final s in _spaces) {
      final members = (s['members'] as List?) ?? const [];
      for (final m in members) {
        if (m is Map) {
          final id = (m['id'] as num?)?.toInt();
          if (id != null &&
              id != _myUserId &&
              !seen.contains(id) &&
              presence.trackFor(id) != null) {
            seen.add(id);
          }
        }
      }
    }
    return seen.length;
  }
}

/// A Circle pill that BREATHES once when its count goes up (a new status,
/// someone started playing, a new unread) — the same gentle swell as the
/// ⌖ glow, never a flashing badge. Nothing moves in the list.
class _PulseOnRise extends StatefulWidget {
  const _PulseOnRise(
      {required this.value, required this.color, required this.child});
  final int value;
  final Color color;
  final Widget child;

  @override
  State<_PulseOnRise> createState() => _PulseOnRiseState();
}

class _PulseOnRiseState extends State<_PulseOnRise>
    with SingleTickerProviderStateMixin {
  AnimationController? _aMade;
  AnimationController get _a =>
      _aMade ??= (AnimationController(vsync: this, duration: kCalmBreath));

  @override
  void didUpdateWidget(_PulseOnRise old) {
    super.didUpdateWidget(old);
    if (widget.value > old.value) _a.forward(from: 0);
  }

  @override
  void dispose() {
    _aMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _a,
      child: widget.child,
      builder: (_, child) {
        final t = _a.value;
        if (t == 0 || t == 1) return child!;
        final i = calmBreath(t);
        final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
        return Transform.scale(
          scale: still ? 1 : 1 + 0.08 * i,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              shape: const StadiumBorder(),
              shadows: [
                BoxShadow(
                    color: widget.color.withValues(alpha: 0.45 * i),
                    blurRadius: Depth.md,
                    spreadRadius: 1),
              ],
            ),
            child: child,
          ),
        );
      },
    );
  }
}

/// Hold-to-peek: a Circle section floating over the current one while a
/// pill is held (read-only — the finger is still down); let go → gone.
class _CirclePeek {
  static OverlayEntry? _entry;

  static void show(BuildContext context, Widget content, String title) {
    hide();
    Haptics.hold(); // a long-press on a switcher segment
    final overlay = Overlay.of(context);
    final scheme = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    _entry = OverlayEntry(
      builder: (_) => Positioned.fill(
        child: IgnorePointer(
          child: ColoredBox(
            color: Colors.black.withValues(alpha: 0.25),
            child: Center(
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: Motion.quick,
                curve: Curves.easeOutBack,
                builder: (_, t, child) => Opacity(
                  opacity: t.clamp(0.0, 1.0),
                  child: Transform.scale(scale: 0.9 + 0.1 * t, child: child),
                ),
                child: Material(
                  color: scheme.surface,
                  elevation: Depth.high,
                  borderRadius: BorderRadius.circular(Radii.xl),
                  clipBehavior: Clip.antiAlias,
                  child: SizedBox(
                    width: (size.width < 472 ? size.width : 472.0) - 32,
                    height: size.height * 0.55,
                    child: Column(children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                        child: Row(children: [
                          Icon(Icons.visibility_rounded,
                              size: 16, color: scheme.primary),
                          const SizedBox(width: 6),
                          Text('Peek · $title',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800, fontSize: 13)),
                        ]),
                      ),
                      Expanded(child: content),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    overlay.insert(_entry!);
    // Safety net: whatever happens to the pill meanwhile (a rebuild, the
    // section switching under the finger), lifting the finger closes it.
    WidgetsBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  static void _onPointer(PointerEvent e) {
    if (e is PointerUpEvent || e is PointerCancelEvent) hide();
  }

  static void hide() {
    if (_entry == null) return;
    WidgetsBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    _entry?.remove();
    _entry = null;
  }
}

/// A Circle section change, in the user's chosen transition (Appearance →
/// Section transitions; default waveform wipe). The new view comes from the
/// side it lives on (← forward: All → Status → Listening → Circle; → back).
/// [forward] is set by HomePageState._goCircleView.
class _CircleFlip extends StatelessWidget {
  const _CircleFlip({required this.child});
  final Widget child;
  static bool forward = true;
  // Ripple starts at the switcher segment I picked (its centre, 0..1).
  static double? rippleFrom;

  @override
  Widget build(BuildContext context) => SectionSwitch(
      forward: forward, rippleFrom: rippleFrom, child: child);
}

/// A label that unfolds (its width grows from nothing) and then fades in —
/// and, going away, fades out first and then folds away. Used by the phone's
/// layer pills so a name never snaps in or out while the water moves.
class _FoldLabel extends StatefulWidget {
  const _FoldLabel({required this.shown, required this.child});
  final bool shown;
  final Widget child;

  // Long enough to wait for the water: the new name opens only as the
  // water arrives (not the instant you tap), the old one folds as it drains.
  static const duration = Duration(milliseconds: 780);

  /// The pill's own size and look follow the same timing as the space.
  static const curve = Interval(0.28, 0.78, curve: Curves.easeInOutCubic);

  @override
  State<_FoldLabel> createState() => _FoldLabelState();
}

class _FoldLabelState extends State<_FoldLabel>
    with SingleTickerProviderStateMixin {
  AnimationController? _cMade;
  AnimationController get _c =>
      _cMade ??= (AnimationController(
      vsync: this, duration: _FoldLabel.duration, value: widget.shown ? 1 : 0));
  // Coming: nothing for the first 28 % (the water is on its way), then the
  // space opens (28–78 %) and the words fade in (55–100 %). Going (played
  // backwards): the words fade first, then the space folds while the
  // water drains — never ahead of the water.
  late final Animation<double> _width = CurvedAnimation(
      parent: _c,
      curve: const Interval(0.28, 0.78, curve: Curves.easeInOutCubic));
  late final Animation<double> _fade = CurvedAnimation(
      parent: _c, curve: const Interval(0.55, 1, curve: Curves.easeOut));

  @override
  void didUpdateWidget(covariant _FoldLabel old) {
    super.didUpdateWidget(old);
    if (old.shown == widget.shown) return;
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduce) {
      _c.value = widget.shown ? 1 : 0;
    } else if (widget.shown) {
      _c.forward();
    } else {
      _c.reverse();
    }
  }

  @override
  void dispose() {
    _cMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (_, child) => _width.value == 0
            ? const SizedBox.shrink()
            : ClipRect(
                child: Align(
                  alignment: Alignment.centerLeft,
                  widthFactor: _width.value,
                  child: Opacity(opacity: _fade.value, child: child),
                ),
              ),
        child: widget.child,
      );
}
