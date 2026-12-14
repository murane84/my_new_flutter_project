part of '../relationship_space_page.dart';

// ── Our Space dashboard layout ──────────────────────────────────────────────
// A compact, STICKY hero on top (identity on the left, the bond's pulse and
// "Thinking of you" on the right — using the width instead of stacking five
// rows in the middle), and below it the cards scroll on their own.
//
//  • Desktop / wide (≥900, paired): two balanced columns — the "doing" column
//    (listen together, today's question, the monthly recap) beside a rail
//    (streak, the next plan, and the four feature tiles).
//  • Phone / narrow: one column in priority order.
extension _SpaceDashboardLayout on _RelationshipSpacePageState {
  Widget _spaceDashboard(
      ColorScheme scheme, String title, List<Map<String, dynamic>> moments) {
    final isPair = _partnerId != null;
    return LayoutBuilder(builder: (ctx, c) {
      final twoCol = c.maxWidth >= 900 && isPair;
      final pad = twoCol ? 20.0 : 14.0;
      final hero = Padding(
        padding: EdgeInsets.fromLTRB(pad, 8, pad, 8),
        child: _compactHero(scheme, title, roomy: c.maxWidth >= 640),
      );

      final banners = <Widget>[
        _anniversaryCard(scheme),
        _pendingPartnerBanner(scheme),
        _bringAlongBanner(scheme),
        _milestoneBanner(scheme),
        _weekSongCard(scheme),
        _wordsCard(scheme),
      ];

      // Each dashboard card by its key, so the order can be the couple's own.
      // A card whose size changes as fresh data lands (today's question,
      // the streak, the recap) grows or folds smoothly in place instead of
      // making everything below it jump.
      Widget card(String k) => AnimatedSize(
            duration: Motion.standard,
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: switch (k) {
              'listen' =>
                isPair ? _presenceHero(scheme) : const SizedBox.shrink(),
              'question' =>
                isPair ? _dailyQuestionCard(scheme) : const SizedBox.shrink(),
              'streak' =>
                isPair ? _streakCard(scheme) : const SizedBox.shrink(),
              'recap' => isPair ? _recapCard(scheme) : const SizedBox.shrink(),
              'plan' => _upcomingPlanBanner(scheme),
              _ => const SizedBox.shrink(),
            },
          );

      final Widget scroller;
      if (twoCol) {
        // Desktop: balanced columns, each in the couple's saved order.
        const leftKeys = {'listen', 'question', 'recap'};
        final left = _cardOrder.where(leftKeys.contains).toList();
        final right = _cardOrder.where((k) => !leftKeys.contains(k)).toList();
        scroller = ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          // (room at the end for the floating ＋, as on the phone)
          padding: EdgeInsets.fromLTRB(pad, 10, pad, isPair ? 84 : 24),
          children: [
            ...banners,
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 58,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [for (final k in left) card(k)],
                  ),
                ),
                const SizedBox(width: 18),
                Expanded(
                  flex: 42,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final k in right) card(k),
                      _tilesSection(scheme, moments),
                    ],
                  ),
                ),
              ],
            ),
          ],
        );
      } else {
        // Phone: hold a card, then drag it to where you want it.
        scroller = ReorderableListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(pad, 10, pad, isPair ? 84 : 20),
          buildDefaultDragHandles: false,
          header: Column(mainAxisSize: MainAxisSize.min, children: banners),
          footer: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: _tilesSection(scheme, moments),
          ),
          proxyDecorator: (child, _, anim) => AnimatedBuilder(
            animation: anim,
            builder: (_, c) => Transform.scale(
              scale: 1 + 0.03 * Curves.easeOut.transform(anim.value),
              child: Material(
                color: Colors.transparent,
                elevation: Depth.mid * anim.value,
                shadowColor: _accent.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(Radii.xl),
                child: c,
              ),
            ),
            child: child,
          ),
          itemCount: _cardOrder.length,
          // newIndex already accounts for the removed item.
          onReorderItem: (from, to) {
            final next = List.of(_cardOrder);
            next.insert(to, next.removeAt(from));
            _saveCardOrder(next);
          },
          itemBuilder: (_, i) {
            final k = _cardOrder[i];
            return ReorderableDelayedDragStartListener(
              key: ValueKey('card-$k'),
              index: i,
              child: card(k),
            );
          },
        );
      }

      // One ＋ for everything you can add, floating over the cards.
      final Widget list = !isPair
          ? scroller
          : Stack(
              children: [
                Positioned.fill(child: scroller),
                Positioned(
                  right: pad + 2,
                  bottom: 16,
                  child: _quickAddButton(),
                ),
              ],
            );

      final page = Column(
        children: [
          hero,
          // Cards scroll independently under the pinned hero and soften as
          // they slide beneath it.
          Expanded(
            // Settings take this area in place, the hero staying put above —
            // with the same chosen transition as every other Our Space move.
            child: SectionSwitch(
              forward: _placeForward(),
              child: _settingsOpen
                  ? KeyedSubtree(
                      key: const ValueKey('space-settings'),
                      child: _settingsPanel())
                  : KeyedSubtree(
                      key: const ValueKey('space-cards'),
                      // (soft top edge on computers; plain on phones —
                      // the mask cost a full extra layer per scroll frame)
                      child: ListEdgeFade(
              shaderCallback: (r) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black],
                stops: [0.0, 0.035],
              ).createShader(r),
              child: list,
            ),
                    ),
            ),
          ),
        ],
      );
      // Phones: the same drawer as the sections (Overview · sections ·
      // Settings · Thinking of you), opened from the header's ☰.
      return c.maxWidth < 720 ? _withNavDrawer(scheme, page, c.maxWidth) : page;
    });
  }

  /// The floating ＋: pin a moment, write in the diary, seal a capsule or add
  /// a song — from one place, without opening each section first.
  Widget _quickAddButton() => Builder(
        builder: (bctx) => Tooltip(
          message: 'Add something',
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color.lerp(_accent, Colors.white, 0.28)!,
                  _accent,
                  Color.lerp(_accent, Colors.black, 0.16)!,
                ],
              ),
              border: Border.all(color: Colors.white.withValues(alpha: 0.4)),
              boxShadow: [
                BoxShadow(
                  color: _accent.withValues(alpha: 0.45),
                  blurRadius: Depth.md,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () {
                  final box = bctx.findRenderObject() as RenderBox?;
                  if (box == null) return;
                  showGenieMenu(
                    bctx,
                    anchor: box.localToGlobal(Offset.zero) & box.size,
                    width: 236,
                    entries: [
                      GenieMenuEntry(
                          icon: Icons.favorite_border_rounded,
                          label: 'Pin a moment',
                          onTap: _sendMoment),
                      GenieMenuEntry(
                          icon: Icons.edit_rounded,
                          label: 'Write in our diary',
                          onTap: () => _addDiaryEntry()),
                      GenieMenuEntry(
                          icon: Icons.schedule_send_rounded,
                          label: 'Seal a capsule',
                          onTap: _composeCapsule),
                      GenieMenuEntry(
                          icon: Icons.playlist_add_rounded,
                          label: 'Add a song',
                          onTap: _addToPlaylist),
                      // Our Wallet Diary, like the other functions here.
                      if (_partnerId != null)
                        GenieMenuEntry(
                            icon: Icons.account_balance_wallet_rounded,
                            label: 'Our Wallet Diary',
                            onTap: () => _goSection('wallet')),
                    ],
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.all(15),
                  child:
                      Icon(Icons.add_rounded, color: readableOn(_accent), size: 26),
                ),
              ),
            ),
          ),
        ),
      );

  /// The compact hero. [roomy]: one row — avatars · name + days · pulse chips
  /// · Thinking of you. Narrow: avatars + name with a round Thinking-of-you
  /// button, and the pulse chips on a second row.
  Widget _compactHero(ColorScheme scheme, String title, {required bool roomy}) {
    final others = _others;
    final hasPartner = others.isNotEmpty;
    final stats = (_space['stats'] as Map?) ?? const {};
    final days = (stats['days_in_song'] as num?)?.toInt() ?? 0;
    // The one streak of the page — the In-tune streak the card below tells
    // (anything done together), not a second listening-only count.
    final streak = _streak?['bonded'] == true
        ? (_streak?['current_days'] as num?)?.toInt() ?? 0
        : 0;
    final hasStats = hasPartner && (days > 0 || streak > 0);
    final daysTogether = hasPartner ? _daysTogether() : null;
    // Alive right now: their record turns while they play, and the line
    // under the name says so. (Only what's live — "online" from the last
    // load could be hours old on an open page, so it isn't claimed here.)
    final pid = _partnerId;
    final playing = pid != null && SteadyListening.instance.isPlaying(pid);
    final live = hasPartner && playing
        ? '🎧 $_partnerFirstName is listening'
        : null;

    // Every word on the banner uses one ink that reads on THIS theme (white
    // on most, near-black on pale ones like butter or petal).
    final ink = readableOn(_accent);
    final inkIsLight = ink == Colors.white;
    final shadow = Shadow(
        color: inkIsLight ? const Color(0x38000000) : const Color(0x00000000),
        blurRadius: Depth.xs,
        offset: const Offset(0, 1));

    final identity = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasPartner && roomy)
          Text('OUR WORLD',
              style: TextStyle(
                  color: ink.withValues(alpha: 0.85),
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 2.2,
                  shadows: [shadow])),
        Text(title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                color: ink,
                fontSize: roomy ? 19 : 17,
                fontWeight: FontWeight.w800,
                shadows: [shadow])),
        const SizedBox(height: 2),
        Text(
          [
            if (daysTogether != null)
              '$daysTogether day${daysTogether == 1 ? '' : 's'} together',
            // (a phone has room for one of them: "since …" was cut to
            // "since Aug 14, …" — the days already tell it there)
            if (live != null)
              live
            else if (roomy || daysTogether == null)
              'since ${_closeSince()}',
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
              color: ink.withValues(alpha: 0.92),
              fontSize: roomy ? 12.5 : 11.5,
              fontWeight: FontWeight.w600,
              shadows: [shadow]),
        ),
      ],
    );

    Widget chip(String emoji, String value, String label) => Container(
          padding: EdgeInsets.symmetric(
              horizontal: roomy ? 12 : 10, vertical: roomy ? 8 : 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.lg),
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.white.withValues(alpha: 0.30),
                Colors.white.withValues(alpha: 0.12),
              ],
            ),
            border: Border.all(color: Colors.white.withValues(alpha: 0.45)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.12),
                blurRadius: Depth.sm,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(emoji,
                  style: TextStyle(
                      fontSize: roomy ? 14 : 12, shadows: [shadow])),
              const SizedBox(width: 6),
              Text(value,
                  style: TextStyle(
                      color: ink,
                      fontWeight: FontWeight.w800,
                      fontSize: roomy ? 16 : 13.5,
                      shadows: [shadow])),
              const SizedBox(width: 5),
              Text(label,
                  style: TextStyle(
                      color: ink.withValues(alpha: 0.92),
                      fontSize: roomy ? 11.5 : 11,
                      shadows: [shadow])),
            ],
          ),
        );

    // [spread]: on its own row (phones) the two chips sit at the two edges,
    // balanced like the banner buttons, instead of both leaning left.
    Widget pulseOf({bool spread = false}) => AnimatedOpacity(
      opacity: hasStats ? 1 : 0,
      duration: Motion.emphasized,
      curve: Curves.easeOut,
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        alignment: spread ? WrapAlignment.spaceBetween : WrapAlignment.start,
        children: [
          // Only what's there: never a "0" on the banner.
          if (streak > 0)
            chip('🔥', '$streak', streak == 1 ? 'day in tune' : 'days in tune'),
          if (days > 0)
            chip('🎧', '$days', days == 1 ? 'day in a song' : 'days in a song'),
        ],
      ),
    );

    // "Thinking of you" — a frosted white key on the banner.
    Widget thinking({required bool round}) => Tooltip(
          message: 'Thinking of you',
          child: Material(
            color: ink,
            shape: round ? const CircleBorder() : const StadiumBorder(),
            elevation: Depth.low,
            shadowColor: Colors.black.withValues(alpha: 0.3),
            child: InkWell(
              customBorder:
                  round ? const CircleBorder() : const StadiumBorder(),
              onTap: _nudging ? null : _nudge,
              child: Padding(
                padding: round
                    ? const EdgeInsets.all(10)
                    : const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _nudging
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: readableTint(_accent, Colors.white)))
                        : Icon(Icons.chat_bubble_rounded,
                            size: 16, color: readableTint(_accent, Colors.white)),
                    if (!round) ...[
                      const SizedBox(width: 8),
                      Text('Thinking of you',
                          style: TextStyle(
                              color: readableTint(_accent, Colors.white),
                              fontWeight: FontWeight.w800,
                              fontSize: 13)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );

    final avatars = _heroAvatars(others,
        radius: roomy ? 24 : 20, spinning: playing, ring: ink);

    final content = roomy
        ? Row(
            children: [
              avatars,
              const SizedBox(width: 14),
              Expanded(child: identity),
              if (hasPartner) ...[
                const SizedBox(width: 12),
                pulseOf(),
                const SizedBox(width: 14),
                thinking(round: false),
              ],
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  avatars,
                  const SizedBox(width: 12),
                  Expanded(child: identity),
                  if (hasPartner) ...[
                    const SizedBox(width: 8),
                    thinking(round: true),
                  ],
                ],
              ),
              if (hasPartner) ...[
                const SizedBox(height: 10),
                SizedBox(width: double.infinity, child: pulseOf(spread: true)),
              ],
            ],
          );

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.xl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            _accent.withValues(alpha: 0.95),
            _accent.withValues(alpha: 0.62),
          ],
        ),
        boxShadow: [
          BoxShadow(
            color: _accent.withValues(alpha: 0.30),
            blurRadius: Depth.lg,
            spreadRadius: -6,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Stack(
        children: [
          // Top-lit sheen so the banner reads as a lit, curved surface.
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Radii.xl),
                  gradient: RadialGradient(
                    center: const Alignment(-0.6, -1.2),
                    radius: 1.3,
                    colors: [
                      Colors.white.withValues(alpha: 0.22),
                      Colors.white.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.symmetric(
                horizontal: roomy ? 20 : 14, vertical: roomy ? 14 : 12),
            child: content,
          ),
        ],
      ),
    );
  }

  /// Me + the other, slightly overlapped, in bevelled white rings.
  /// [spinning]: their record edge turns (in [ring]) while they play — the
  /// same signal as in the friend list.
  Widget _heroAvatars(List<Map<String, dynamic>> others,
      {required double radius, bool spinning = false, Color? ring}) {
    final rightUrl =
        others.isNotEmpty ? _full(others.first['avatar_url']) : null;
    final rightName =
        others.isNotEmpty ? ContactNames.instance.displayName(of: others.first, registered: (others.first['username'] ?? '').toString()) : '';
    final me = _ringed(
      child: InitialsAvatar(
        name: (widget.myName ?? 'You').isEmpty ? 'You' : widget.myName!,
        radius: radius,
        imageUrl: widget.myAvatarUrl,
      ),
    );
    if (others.isEmpty) return me;
    // Room for the turning edge is kept either way, so nothing shifts when
    // it starts or stops.
    const edge = 3.0;
    final d = radius * 2 + 6;
    final them = _ringed(
      child: InitialsAvatar(
          name: rightName.isEmpty ? '?' : rightName,
          radius: radius,
          imageUrl: rightUrl),
    );
    return SizedBox(
      width: d * 1.62 + edge,
      height: d + edge * 2,
      child: Stack(
        children: [
          Positioned(left: 0, top: edge, child: me),
          Positioned(
            right: 0,
            top: 0,
            child: AnimatedSwitcher(
              duration: Motion.emphasized,
              child: spinning
                  ? SpinningVinylRing(
                      key: const ValueKey('turning'),
                      ring: edge,
                      color: ring ?? _accent,
                      child: them)
                  : Padding(
                      key: const ValueKey('still'),
                      padding: const EdgeInsets.all(edge),
                      child: them),
            ),
          ),
        ],
      ),
    );
  }
}
