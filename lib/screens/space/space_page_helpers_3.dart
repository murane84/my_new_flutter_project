part of '../relationship_space_page.dart';

// Split out of relationship_space_page.dart (pure code movement, no behaviour change):
// helper methods of _RelationshipSpacePageState that don't call setState, moved into a
// private extension. A library `part`, so it shares the page's imports
// and reaches every private field and method.

extension _SpacePageHelpers3 on _RelationshipSpacePageState {
  // ── pending partner (bond not yet mutual) ────────────────────────────────
  Widget _pendingPartnerBanner(ColorScheme scheme) {
    final status = (_space['status'] ?? 'active').toString();
    if (status != 'pending_partner' && status != 'partner_left') {
      return const SizedBox.shrink();
    }
    final left = status == 'partner_left';
    final name = _partnerFirstName;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: _auraCard(scheme),
        child: Row(
          children: [
            Icon(left ? Icons.link_off_rounded : Icons.hourglass_top_rounded,
                size: 18, color: _accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                left
                    ? '$name unpinned this Space. Your memories stay here; '
                        'it becomes two-way again if you both pin it.'
                    : 'Waiting for $name to accept — this becomes a two-way '
                        'Space once they join.',
                style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── our song this week ────────────────────────────────────────────────────
  /// The song we listened to together on the most days this week — a small
  /// card with ▶ Play (from my songs) and 💝 Dedicate it back.
  Widget _weekSongCard(ColorScheme scheme) {
    final ws = (_space['stats'] as Map?)?['week_song'];
    if (ws is! Map) return const SizedBox.shrink();
    final title = (ws['title'] ?? '').toString().trim();
    final days = (ws['days'] as num?)?.toInt() ?? 0;
    if (title.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
        decoration: _auraCard(scheme, tint: 0.10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _eyebrow(Icons.music_note_rounded, 'Our song this week'),
            const SizedBox(height: 6),
            Text('“$title”',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface)),
            Text('You listened to it together on $days days',
                style:
                    TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            const SizedBox(height: 6),
            Wrap(spacing: 4, children: [
              if (!kIsWeb)
                TextButton.icon(
                  onPressed: () {
                    final ok = playLoadedSongByTitle(title);
                    showToast(
                        context,
                        ok
                            ? 'Playing “$title” 💞'
                            : '“$title” isn’t in your loaded songs yet',
                        type: ToastType.info);
                  },
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: const Text('Play'),
                ),
              TextButton.icon(
                onPressed: _composeDedication,
                icon: const Text('💝'),
                label: const Text('Dedicate it back'),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  // ── milestones ───────────────────────────────────────────────────────────
  /// 💞 The bond's day (brand strategy: Aluta keeps the relationship's
  /// history): on each anniversary of the bond, and on its 100th, 500th and
  /// 1000th day, a quiet card at the top of Our Space — one tap sends a
  /// "thinking of you" for the day. Never a push asking them to come back.
  /// Today is the bond's day (a yearly anniversary, or its 100th / 500th /
  /// 1000th day) — the anniversary card shows, and the milestone banner
  /// stands back for it (one card per moment, never two).
  bool get _bondDayToday {
    if (_partnerId == null) return false;
    final raw = (_space['close_since'] ?? _space['stats']?['close_since'] ?? '')
        .toString();
    final since = DateTime.tryParse(raw)?.toLocal();
    if (since == null) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final start = DateTime(since.year, since.month, since.day);
    final days = today.difference(start).inDays;
    if (days <= 0) return false;
    final yearly = today.year > start.year &&
        today.month == start.month &&
        today.day == start.day;
    return yearly || days == 100 || days == 500 || days == 1000;
  }

  Widget _anniversaryCard(ColorScheme scheme) {
    if (!_bondDayToday) return const SizedBox.shrink();
    final raw = (_space['close_since'] ?? _space['stats']?['close_since'] ?? '')
        .toString();
    final since = DateTime.tryParse(raw)?.toLocal();
    if (since == null) return const SizedBox.shrink();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final start = DateTime(since.year, since.month, since.day);
    final days = today.difference(start).inDays;
    if (days <= 0) return const SizedBox.shrink();
    final years = today.year - start.year;
    final yearly = years > 0 &&
        today.month == start.month &&
        today.day == start.day;
    final round = days == 100 || days == 500 || days == 1000;
    if (!yearly && !round) return const SizedBox.shrink();
    // Counted from the bond on Aluta, so it says so — a couple together for
    // ten years who bonded here last year must not read "one year together".
    final title = yearly
        ? (years == 1
            ? 'One year of your bond on Ozily'
            : '$years years of your bond on Ozily')
        : '$days days of your bond on Ozily';
    final sw = yearly
        ? (years == 1
            ? 'Mwaka mmoja pamoja kwenye Ozily'
            : 'Miaka $years pamoja kwenye Ozily')
        : 'Siku $days pamoja kwenye Ozily';
    final ink = readableOn(_accent);
    // What Aluta kept for them — only what's really recorded: their song and
    // the days they listened together.
    final stats = (_space['stats'] as Map?) ?? const {};
    final song = ((stats['your_song'] as Map?)?['title'] ?? '').toString();
    final daysTogether = (stats['days_in_song'] as num?)?.toInt() ?? 0;
    final kept = <String>[
      if (song.trim().isNotEmpty) '♪ Your song: ${song.trim()}',
      if (daysTogether > 0)
        '$daysTogether day${daysTogether == 1 ? '' : 's'} you listened together',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.lg),
          gradient: _accentBannerFill,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
        Row(
          children: [
            const Text('💞', style: TextStyle(fontSize: 28)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Today: $title',
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                          color: ink)),
                  const SizedBox(height: 2),
                  Text('$sw · since ${_closeSince()}',
                      style: TextStyle(
                          fontSize: 12.5,
                          color: ink.withValues(alpha: 0.9))),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: ink),
              onPressed: _nudge,
              child: const Text('Send love'),
            ),
          ],
        ),
            for (final line in kept)
              Padding(
                padding: const EdgeInsets.only(left: 40, top: 4),
                child: Text(line,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: ink.withValues(alpha: 0.92))),
              ),
          ],
        ),
      ),
    );
  }

  Widget _milestoneBanner(ColorScheme scheme) {
    final reached = (_space['stats'] as Map?)?['milestone_reached'];
    if (reached is! Map) return const SizedBox.shrink();
    final kind = (reached['kind'] ?? '').toString();
    // The anniversary card already holds today's bond day.
    if (kind == 'anniversary' && _bondDayToday) return const SizedBox.shrink();
    final label = (reached['label'] ?? '').toString();
    final emoji = kind == 'streak' ? '🔥' : '💫';
    final line = kind == 'streak'
        ? "You're on a roll together"
        : 'A milestone worth marking';
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.lg),
          gradient: _accentBannerFill,
        ),
        child: Row(
          children: [
            Text(emoji, style: const TextStyle(fontSize: 26)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                          color: readableOn(_accent))),
                  const SizedBox(height: 2),
                  Text(line,
                      style: TextStyle(
                          fontSize: 12,
                          color: readableOn(_accent).withValues(alpha: 0.9))),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _nextMilestoneHint(ColorScheme scheme) {
    final next = (_space['stats'] as Map?)?['next_milestone'];
    if (next is! Map) return const SizedBox.shrink();
    final remaining = (next['remaining'] as num?)?.toInt() ?? 0;
    final label = (next['label'] ?? '').toString();
    final kind = (next['kind'] ?? '').toString();
    if (remaining <= 0 || label.isEmpty) return const SizedBox.shrink();
    final emoji = kind == 'streak' ? '🔥' : '💫';
    // Optional progress bar: parse the target (first number in the label) and
    // show how far along the bond already is toward it.
    final match = RegExp(r'\d+').firstMatch(label);
    final target = match != null ? int.tryParse(match.group(0)!) : null;
    double? progress;
    if (target != null && target > 0 && remaining < target) {
      progress = ((target - remaining) / target).clamp(0.0, 1.0);
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
      decoration: BoxDecoration(
        color: _accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(Radii.md),
        border: Border.all(color: _accent.withValues(alpha: 0.28)),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.auto_awesome_rounded, size: 14, color: _accent),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  '$remaining more day${remaining == 1 ? '' : 's'} to $label $emoji',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface),
                ),
              ),
            ],
          ),
          if (progress != null) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(Radii.sm),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 5,
                backgroundColor: _accent.withValues(alpha: 0.15),
                valueColor: AlwaysStoppedAnimation<Color>(_accent),
              ),
            ),
          ],
        ],
      ),
    );
  }


  /// The "your song" + milestones card. Now shown at the top of Our Playlist
  /// (the standalone Song & milestones section was merged in), and opaque so
  /// the wallpaper never washes out the stats.
  Widget _songMilestoneCard(ColorScheme scheme) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final stats = (_space['stats'] as Map?) ?? const {};
    final next = stats['next_milestone'];
    final hasHint =
        next is Map && ((next['remaining'] as num?)?.toInt() ?? 0) > 0;
    final days = (stats['days_in_song'] as num?)?.toInt() ?? 0;
    final streak = (stats['listen_streak'] as num?)?.toInt() ?? 0;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.xl),
        color: isDark
            ? scheme.surfaceContainerHigh
            : scheme.surfaceContainerHighest,
        border: Border.all(color: _accent.withValues(alpha: 0.20)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _topSongsInner(scheme),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                  child: _detailStat(scheme, '🎧', '$days',
                      days == 1 ? 'day in a song' : 'days in a song')),
              const SizedBox(width: 10),
              Expanded(
                  child: _detailStat(scheme, '🔥', '$streak',
                      streak == 1 ? 'day streak' : 'day streak')),
            ],
          ),
          if (hasHint) ...[
            const SizedBox(height: 10),
            _nextMilestoneHint(scheme),
          ],
        ],
      ),
    );
  }

  // The couple's most-played tracks (top 3 by shared-listen days), ranked.
  Widget _topSongsInner(ColorScheme scheme) {
    final stats = (_space['stats'] as Map?) ?? const {};
    final songs = ((stats['top_songs'] as List?) ?? const [])
        .whereType<Map>()
        .where((m) => (m['title'] ?? '').toString().trim().isNotEmpty)
        .take(3)
        .toList();
    final multi = songs.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: _accent.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(Radii.md),
              ),
              child: Icon(Icons.music_note_rounded, color: _accent, size: 20),
            ),
            const SizedBox(width: 12),
            Text(multi ? 'YOUR TOP SONGS' : 'YOUR SONG',
                style: TextStyle(
                    fontSize: 9.5,
                    letterSpacing: 0.8,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurfaceVariant)),
          ],
        ),
        const SizedBox(height: 10),
        if (songs.isEmpty)
          Text(
            'The tracks you two play most show here as you listen together.',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          )
        else
          for (int i = 0; i < songs.length; i++)
            Padding(
              padding: EdgeInsets.only(bottom: i == songs.length - 1 ? 0 : 8),
              child: _topSongRow(scheme, i, songs[i]),
            ),
      ],
    );
  }

  Widget _topSongRow(ColorScheme scheme, int i, Map song) {
    final title = (song['title'] ?? '').toString();
    final count = (song['count'] as num?)?.toInt() ?? 0;
    final lead = i == 0;
    return Row(
      children: [
        Container(
          width: 22,
          height: 22,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: lead ? _accent : _accent.withValues(alpha: 0.14),
            shape: BoxShape.circle,
          ),
          child: Text('${i + 1}',
              style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: lead ? Colors.white : _accent)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontWeight: lead ? FontWeight.w700 : FontWeight.w600,
                  fontSize: lead ? 14 : 13,
                  color: scheme.onSurface)),
        ),
        if (count > 0) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: _accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(count == 1 ? '1 day' : '$count days',
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: _accent)),
          ),
        ],
      ],
    );
  }

  // ── tune in together ──────────────────────────────────────────────────────
  /// When the partner is playing something right now (live "now playing"
  /// presence), invite the user to sync up in one tap. Disappears the moment
  /// they stop. This is the "③ tune-in" beat — catch the bond in a listening
  /// mood and turn it into a shared session.
  // ── "Our World" presence hero (§5.9) ──────────────────────────────────────
  // The now-listening presence is the hub's hero: when the partner is playing,
  // the rich live card; otherwise a gentle invite to start listening together,
  // so the hero is ALWAYS present (never a blank gap) and always points back at
  // the one thing only Aluta can do.
  // Read steadily (like Harmony's hero): a start shows once it holds, a
  // stop lingers as "paused" for a little while — and the switch between
  // the live card and the invite eases (size + fade) instead of snapping.
  /// We two are in a Listen Together session right now: I invited them
  /// (they're my session's peer), or I'm listening to them (they host).
  bool get _togetherNow {
    final s = activeLiveSession;
    final pid = _partnerId;
    if (pid == null || s == null) return false;
    if (!providerContainer.read(liveSessionProvider).active) return false;
    final withThem = s.isHost ? s.peerId : (s.peerId ?? s.controller.hostUserId);
    return withThem == pid;
  }

  Widget _presenceHero(ColorScheme scheme) {
    final pid = _partnerId;
    final track = pid == null ? null : SteadyListening.instance.trackFor(pid);
    final active =
        track != null && (track['title'] ?? '').toString().trim().isNotEmpty;
    final together = _togetherNow;
    return AnimatedSize(
      duration: Motion.emphasized,
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: Motion.emphasized,
        child: KeyedSubtree(
          key: ValueKey(together
              ? 'together'
              : active
                  ? 'tune-in'
                  : 'invite'),
          child: _presenceHeroInner(scheme),
        ),
      ),
    );
  }

  Widget _presenceHeroInner(ColorScheme scheme) {
    final pid = _partnerId;
    if (pid == null) return const SizedBox.shrink();
    // Already listening together: say so, with the way back in — never an
    // invite to start what's already running.
    if (_togetherNow) return _togetherCard(scheme);
    final track = SteadyListening.instance.trackFor(pid);
    final active =
        track != null && (track['title'] ?? '').toString().trim().isNotEmpty;
    if (active) return _tuneInCard(scheme);
    // Nobody's playing — a calm invite rather than an empty space.
    final name = _partnerFirstName;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Radii.lg),
          onTap: _listenTogether,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: _auraCard(scheme),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _accent.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.headphones_rounded,
                      color: _accent, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Listen together',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              color: scheme.onSurface)),
                      const SizedBox(height: 2),
                      Text('Nobody\'s playing right now — tap to share a song '
                          'with $name in sync',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                // An open invite, not the page's call to action: a soft key
                // (the filled one is kept for what's waiting on you).
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: _accent.withValues(alpha: 0.16),
                      shape: BoxShape.circle),
                  child: Icon(Icons.play_arrow_rounded,
                      color: _accent, size: 22),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _togetherCard(ColorScheme scheme) {
    final s = activeLiveSession;
    if (s == null) return const SizedBox.shrink();
    final song = s.title.trim();
    final name = _partnerFirstName;
    final ink = readableOn(_accent);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Radii.lg),
          onTap: _openTogether,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: Color.alphaBlend(
                  _accent.withValues(alpha: 0.18), scheme.surface),
              borderRadius: BorderRadius.circular(Radii.lg),
              border: Border.all(color: _accent.withValues(alpha: 0.45)),
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration:
                      BoxDecoration(color: _accent, shape: BoxShape.circle),
                  child: Icon(Icons.graphic_eq_rounded, color: ink, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Listening together now',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              color: scheme.onSurface)),
                      const SizedBox(height: 2),
                      Text(
                          song.isEmpty
                              ? 'You and $name, in sync'
                              : '$song · with $name',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton(
                  onPressed: _openTogether,
                  style: FilledButton.styleFrom(
                    backgroundColor: _accent,
                    foregroundColor: ink,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('Open'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openTogether() {
    if (activeLiveSession == null) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => LiveSessionScreen.resume(),
    ));
  }

  Widget _tuneInCard(ColorScheme scheme) {
    final pid = _partnerId;
    if (pid == null) return const SizedBox.shrink();
    final track = SteadyListening.instance.trackFor(pid);
    if (track == null) return const SizedBox.shrink();
    final paused = SteadyListening.instance.isPaused(pid);
    final t = (track['title'] ?? '').toString().trim();
    final a = (track['artist'] ?? '').toString().trim();
    if (t.isEmpty) return const SizedBox.shrink();
    final line = a.isNotEmpty ? '$t — $a' : t;
    final name = _others.isNotEmpty ? _partnerFirstName : 'They';
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        // Opaque tinted fill so the now-playing tile never washes out over a
        // wallpaper (same treatment as the 'Thinking of you' pill).
        decoration: BoxDecoration(
          color: Color.alphaBlend(
              _accent.withValues(alpha: 0.16), scheme.surface),
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(color: _accent.withValues(alpha: 0.35)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.10),
              blurRadius: Depth.sm,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: _accent.withValues(alpha: 0.9),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.graphic_eq_rounded,
                  color: readableOn(_accent), size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(paused ? '$name paused' : '$name is listening now',
                      style: TextStyle(
                          fontSize: 11.5, color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 2),
                  Text(line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface)),
                ],
              ),
            ),
            const SizedBox(width: 10),
            FilledButton(
              onPressed: paused ? null : _listenTogether,
              style: FilledButton.styleFrom(
                backgroundColor: _accent,
                foregroundColor: readableOn(_accent),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              ),
              child: const Text('Tune in'),
            ),
          ],
        ),
      ),
    );
  }

  // ── Love capsule (§5.5) ──────────────────────────────────────────────────
  Widget _capsuleEmpty(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 30, 16, 20),
      child: Column(
        children: [
          Icon(Icons.card_giftcard_rounded,
              size: 40, color: _accent.withValues(alpha: 0.6)),
          const SizedBox(height: 12),
          Text('No capsules yet',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: scheme.onSurface)),
          const SizedBox(height: 4),
          Text(
              'Seal a song + a message to unlock at a moment you choose — '
              'a birthday, an anniversary, or just "9 PM tonight, together".',
              textAlign: TextAlign.center,
              style:
                  TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
        ],
      ),
    );
  }

  String _capsuleCountdown(DateTime unlockLocal) {
    final diff = unlockLocal.difference(DateTime.now());
    if (diff.isNegative) return 'Unlocked';
    if (diff.inDays >= 1) {
      return 'Unlocks in ${diff.inDays}d ${diff.inHours % 24}h';
    }
    if (diff.inHours >= 1) {
      return 'Unlocks in ${diff.inHours}h ${diff.inMinutes % 60}m';
    }
    if (diff.inMinutes >= 1) return 'Unlocks in ${diff.inMinutes}m';
    return 'Unlocks any moment now';
  }

  Widget _capsuleCard(ColorScheme scheme, Map<String, dynamic> c) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final id = (c['id'] as num).toInt();
    final locked = c['locked'] == true;
    final mine = c['mine'] == true;
    final opened = c['opened'] == true;
    final mode = (c['mode'] ?? 'message').toString();
    final creator = (c['creator'] as Map?)?.cast<String, dynamic>();
    final who =
        mine ? 'You' : (ContactNames.instance.displayName(of: creator, registered: (creator?['username'] ?? 'Your partner').toString()));
    final unlockAt =
        DateTime.tryParse((c['unlock_at'] ?? '').toString())?.toLocal();
    final title = (c['track_title'] ?? '').toString();
    final artist = (c['track_artist'] ?? '').toString();
    final message = (c['message'] ?? '').toString();
    final sync = mode == 'sync_listen';

    return Container(
      margin: const EdgeInsets.only(bottom: 11),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark
            ? scheme.surfaceContainerHigh
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(Radii.xl),
        border: Border.all(
            color: _accent.withValues(alpha: locked ? 0.30 : 0.45),
            width: locked ? 1 : 1.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: _accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(Radii.md),
                ),
                child: Icon(
                    locked
                        ? Icons.lock_clock_rounded
                        : Icons.card_giftcard_rounded,
                    color: _accent,
                    size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(mine ? 'Sealed by you' : 'A capsule from $who',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 13.5,
                            color: scheme.onSurface)),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Icon(
                            sync
                                ? Icons.headphones_rounded
                                : Icons.mail_rounded,
                            size: 12,
                            color: scheme.onSurfaceVariant),
                        const SizedBox(width: 5),
                        Text(sync ? 'Listen together' : 'A message',
                            style: TextStyle(
                                fontSize: 11,
                                color: scheme.onSurfaceVariant)),
                        // Mine: the shared book — closed while it waits,
                        // open in colour once they've opened it.
                        if (mine) ...[
                          const SizedBox(width: 6),
                          BookTick(
                            state: opened
                                ? BookState.read
                                : BookState.delivered,
                            muted: scheme.onSurfaceVariant,
                            color: accentInk(scheme),
                            kind: sync ? BookKind.music : BookKind.text,
                            size: 18,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              if (locked && mine)
                IconButton(
                  tooltip: 'Cancel',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.close_rounded,
                      size: 18, color: scheme.onSurfaceVariant),
                  onPressed: () => _cancelCapsule(id),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (locked) ...[
            Container(
              width: double.infinity,
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(
                color: _accent.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(Radii.md),
              ),
              child: Column(
                children: [
                  Text(unlockAt != null ? _capsuleCountdown(unlockAt) : 'Sealed',
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          color: _accent)),
                  if (unlockAt != null) ...[
                    const SizedBox(height: 3),
                    Text(
                        DateFormat('EEE, MMM d · h:mm a').format(unlockAt),
                        style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant)),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
                mine
                    ? 'Sealed until then — your partner can’t see it yet 💌'
                    : 'Sealed until then — the song & message stay a surprise 💌',
                style: TextStyle(
                    fontSize: 11.5, color: scheme.onSurfaceVariant)),
            // I sealed it, so I may read it any time (the server sends the
            // contents to me only).
            if (mine && c['preview'] == true)
              _CapsulePeek(
                title: title,
                artist: artist,
                message: message,
                accent: _accent,
                until: unlockAt,
              ),
          ] else if (!opened) ...[
            Row(
              children: [
                const Text('🎁', style: TextStyle(fontSize: 22)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('It\'s unlocked — ready to open',
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface)),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => _openCapsule(id),
                style: FilledButton.styleFrom(
                    backgroundColor: _accent, foregroundColor: readableOn(_accent)),
                icon: const Icon(Icons.lock_open_rounded, size: 18),
                label: const Text('Open the capsule'),
              ),
            ),
          ] else ...[
            if (title.isNotEmpty)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: _accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(Radii.md),
                ),
                child: Row(
                  children: [
                    Icon(Icons.music_note_rounded, size: 16, color: _accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12.5,
                                  color: scheme.onSurface)),
                          if (artist.isNotEmpty)
                            Text(artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (message.isNotEmpty) ...[
              const SizedBox(height: 10),
              // Tender words read like handwriting (Harmony Italic when
              // Harmony is on).
              Text(message,
                  style: TextStyle(
                      fontSize: 14,
                      height: 1.4,
                      fontStyle: FontStyle.italic,
                      color: scheme.onSurface)),
            ],
            if (sync) ...[
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _pressPlayTogether,
                  style: OutlinedButton.styleFrom(
                      backgroundColor: scheme.surfaceContainerHighest,
                      foregroundColor: _accent,
                      side: BorderSide(
                          color: _accent.withValues(alpha: 0.6))),
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: const Text('Press play together'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Future<void> _openCapsule(int capsuleId) async {
    final res = await ApiService().openCapsule(_id, capsuleId);
    if (!mounted) return;
    if (res != null) {
      await _load();
    } else {
      showToast(context, 'Could not open it — try again',
          type: ToastType.error);
    }
  }

  Future<void> _cancelCapsule(int capsuleId) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel this capsule?'),
        content: const Text(
            'It will be deleted and never unlock. This can\'t be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep it')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Cancel capsule')),
        ],
      ),
    );
    if (ok != true) return;
    final done = await ApiService().deleteCapsule(_id, capsuleId);
    if (!mounted) return;
    if (done) {
      showToast(context, 'Capsule cancelled', type: ToastType.info);
      await _load();
    } else {
      showToast(context, 'Could not cancel it', type: ToastType.error);
    }
  }

  Widget _dedicationsBody(ColorScheme scheme) {
    final items = ((_space['dedications'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    if (items.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(Radii.lg),
          border:
              Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
        ),
        child: Column(
          children: [
            Icon(Icons.favorite_border_rounded, color: _accent, size: 28),
            const SizedBox(height: 10),
            Text('No dedications yet',
                style: TextStyle(
                    fontWeight: FontWeight.w700, color: scheme.onSurface)),
            const SizedBox(height: 4),
            Text('Send a song as a feeling — tap Dedicate.',
                textAlign: TextAlign.center,
                style:
                    TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ],
        ),
      );
    }
    return Column(
      children: [for (final d in items) _dedicationCard(scheme, d)],
    );
  }

  Widget _dedicationCard(ColorScheme scheme, Map<String, dynamic> d) {
    final mine = d['mine'] == true;
    final unopened = !mine && d['opened'] != true;
    final title = (d['track_title'] ?? '').toString();
    final artist = (d['track_artist'] ?? '').toString();
    final mood = (d['mood'] ?? '').toString();
    final partnerName = _partnerShown(
        ((_space['question'] as Map?)?['partner_name'] ?? 'Partner')
            .toString());
    final who = mine
        ? 'To $partnerName'
        : 'From ${_personShown(d['from_id'], d['from_username'], fallback: partnerName)}';
    return GestureDetector(
      onTap: () => _openDedicationDetail(d),
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: unopened
              ? Color.alphaBlend(_accent.withValues(alpha: 0.14), scheme.surface)
              : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(Radii.lg),
          border: unopened
              ? Border.all(color: _accent.withValues(alpha: 0.5))
              : null,
        ),
        child: Row(
          children: [
            Icon(mine ? Icons.send_rounded : Icons.favorite_rounded,
                size: 20, color: _accent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Text(who,
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: _accent)),
                    if (mine) ...[
                      const SizedBox(width: 6),
                      BookTick(
                        state: d['opened'] == true
                            ? BookState.read
                            : BookState.delivered,
                        muted: scheme.onSurfaceVariant,
                        color: _accent,
                        kind: BookKind.music,
                        size: 18,
                      ),
                    ],
                    if (unopened) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: _accent,
                          borderRadius: BorderRadius.circular(Radii.sm),
                        ),
                        child: Text('New',
                            style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                color: readableOn(_accent))),
                      ),
                    ],
                  ]),
                  const SizedBox(height: 2),
                  Text(artist.isNotEmpty ? '$title — $artist' : title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: scheme.onSurface)),
                  if (mood.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(mood,
                          style: TextStyle(
                              fontSize: 11.5,
                              color: scheme.onSurfaceVariant)),
                    ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                color: scheme.onSurfaceVariant, size: 20),
          ],
        ),
      ),
    );
  }

  Future<void> _openDedicationDetail(Map<String, dynamic> d) async {
    final id = (d['id'] as num?)?.toInt();
    final mine = d['mine'] == true;
    if (id != null && !mine && d['opened'] != true) {
      await ApiService().openDedication(_id, id);
      spacesListStale.value++;
    }
    if (!mounted) return;
    final scheme = Theme.of(context).colorScheme;
    final title = (d['track_title'] ?? '').toString();
    final artist = (d['track_artist'] ?? '').toString();
    final mood = (d['mood'] ?? '').toString();
    final note = (d['note'] ?? '').toString();
    final voiceUrl = (d['voice_note_url'] ?? '').toString();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(mine ? 'Your dedication' : 'A dedication for you 💝'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: TextStyle(
                    fontWeight: FontWeight.w800, color: scheme.onSurface)),
            if (artist.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(artist,
                    style: TextStyle(color: scheme.onSurfaceVariant)),
              ),
            if (mood.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(mood, style: TextStyle(color: _accent)),
            ],
            if (note.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('“$note”',
                  style: TextStyle(
                      fontStyle: FontStyle.italic, color: scheme.onSurface)),
            ],
            if (voiceUrl.isNotEmpty) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: _DedVoicePlayer(url: voiceUrl, accent: _accent),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: _accent),
            onPressed: () {
              Navigator.pop(ctx);
              _playCrateTrack({
                'title': title,
                'ref': (d['track_ref'] ?? '').toString(),
              });
            },
            icon: const Icon(Icons.headphones_rounded, size: 18),
            label: const Text('Listen together'),
          ),
        ],
      ),
    );
    if (mounted) _load();
  }

  // Open the full mixtape for a month: fetch the playable recap, then push the
  // player screen.
  Future<void> _openMixtape(String month) async {
    showToast(context, 'Opening your mixtape…', type: ToastType.info);
    final full = await ApiService().getRecap(_id, month);
    if (!mounted) return;
    if (full == null || full['is_empty'] == true) {
      showToast(context, 'Nothing to play for that month yet',
          type: ToastType.info);
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => _MixtapeScreen(
        recap: full,
        apiBase: widget.apiBase,
        accent: spaceThemeColor((_space['theme'] as String?) ?? 'coral'),
        onPlaySong: (t) => _playCrateTrack(t),
      ),
    ));
    // Played: the card quietens (see _recapCard).
    if (mounted) _markRecapPlayed(month);
  }

  bool _hasStreakUnlock(String kind) {
    final u = (_streak?['unlocks'] as List?) ?? const [];
    return u.map((e) => e.toString()).contains(kind);
  }

  void _showUnlockToast(List nu) {
    const lines = {
      'theme_in_tune': 'You unlocked a shared theme 💞',
      'disc_anniversary': 'You unlocked the Anniversary Vinyl disc 💿',
    };
    final first = nu.first.toString();
    showToast(context, lines[first] ?? 'You earned a new reward together 🎵',
        type: ToastType.success);
  }

  String _stageForMilestone(int m) {
    if (m >= 30) return 'In tune';
    if (m >= 14) return 'Deeply connected';
    if (m >= 7) return 'Growing';
    return 'Connected';
  }

  // "Our <Month> is ready" — the Monthly Mixtape card. Shown only when a
  // finished month has shared content; taps open the playable recap.
  Widget _recapCard(ColorScheme scheme) {
    final r = _recapReady;
    if (r == null) return const SizedBox.shrink();
    final label = (r['label'] ?? 'Last month').toString();
    final nums = (r['numbers'] as Map?)?.cast<String, dynamic>() ?? const {};
    int n(String k) => (nums[k] as num?)?.toInt() ?? 0;
    final cover = (r['cover_ref'] ?? '').toString().trim();
    final coverUrl =
        cover.isEmpty ? null : (resolveAvatarUrl(cover, widget.apiBase) ?? cover);
    final bits = <String>[];
    if (n('songs') > 0) bits.add('${n('songs')} song${n('songs') == 1 ? '' : 's'}');
    if (n('photos') > 0) {
      bits.add('${n('photos')} photo${n('photos') == 1 ? '' : 's'}');
    }
    if (n('moments') > 0) {
      bits.add('${n('moments')} moment${n('moments') == 1 ? '' : 's'}');
    }
    final summary = bits.isEmpty ? 'A month of the two of you' : bits.join(' · ');
    final month = (r['month'] ?? '').toString();
    // Once played on this device, it stays as a quiet way back in (the only
    // one on the page) instead of announcing itself as new all month.
    final played = _recapPlayed == month;

    return GestureDetector(
      onTap: () => _openMixtape(month),
      child: Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(14),
        decoration: _auraCard(scheme, tint: played ? 0.04 : 0.10),
        child: Row(
          children: [
            // Mini cover: the month's first photo, or a vinyl tile.
            ClipRRect(
              borderRadius: BorderRadius.circular(Radii.md),
              child: SizedBox(
                width: 54,
                height: 54,
                child: coverUrl != null
                    // (🔒 a sealed photo opens on this device)
                    ? Image(
                        image: authNetworkImageProvider(
                            coverUrl, mediaAuthHeaders(coverUrl)),
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => _recapVinyl(scheme))
                    : _recapVinyl(scheme),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.album_rounded, size: 15, color: _accent),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text('Our $label',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: scheme.onSurface)),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: _accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(Radii.xl),
                        ),
                        child: Text(played ? 'replay' : 'is ready',
                            style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: _accent)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5, color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                  color: played ? _accent.withValues(alpha: 0.16) : _accent,
                  shape: BoxShape.circle),
              child: Icon(Icons.play_arrow_rounded,
                  color: played ? _accent : readableOn(_accent), size: 24),
            ),
          ],
        ),
      ),
    );
  }

  Widget _recapVinyl(ColorScheme scheme) {
    return Container(
      color: Color.alphaBlend(_accent.withValues(alpha: 0.22), scheme.surface),
      alignment: Alignment.center,
      child: Icon(Icons.music_note_rounded, color: _accent, size: 26),
    );
  }

  /// The one thing to do together today, for the streak card's button:
  /// today's question when it's still waiting on me (it's right there on
  /// the page), else a moment for them. Listening has its own card above.
  (String, IconData, VoidCallback) _streakInvite() {
    final q = (_space['question'] as Map?)?.cast<String, dynamic>();
    final body = ((q?['prompt'] as Map?)?['body'] ?? '').toString();
    final waiting = q != null && body.isNotEmpty && q['answered'] != true;
    if (waiting && _cardOrder.contains('question')) {
      return ("Answer today's question", Icons.favorite_rounded,
          _goToQuestion);
    }
    return ('Pin a moment for $_partnerFirstName',
        Icons.push_pin_rounded, _sendMoment);
  }

  /// Bring today's question into view and, for a written one, its field.
  void _goToQuestion() {
    final ctx = _qCardKey.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(ctx,
            duration: Motion.emphasized,
            curve: Curves.easeOutCubic,
            alignment: 0.15)
        .then((_) {
      // (a mood / song question has no field: just the card)
      if (mounted && _qFocus.context != null) _qFocus.requestFocus();
    });
  }

  Widget _streakCard(ColorScheme scheme) {
    final s = _streak;
    if (s == null || s['bonded'] != true) return const SizedBox.shrink();
    final current = (s['current_days'] as num?)?.toInt() ?? 0;
    final longest = (s['longest_days'] as num?)?.toInt() ?? 0;
    final stage = (s['stage'] ?? 'New').toString();
    final alive = s['alive'] == true;
    final next = (s['next_milestone'] as num?)?.toInt();
    final toNext = (s['days_to_next'] as num?)?.toInt();
    final on = current > 0;

    // Had one before: pick it back up (never "New" beside a best of 8).
    final again = !on && longest > 0;
    String sub;
    double progress;
    if (next != null && toNext != null) {
      sub = on
          ? '$toNext day${toNext == 1 ? '' : 's'} to ${_stageForMilestone(next)}'
          : again
              ? 'Your best was $longest day${longest == 1 ? '' : 's'} — '
                  'one thing together today starts it again'
              : 'Do something together today to begin';
      progress = next > 0 ? (current / next).clamp(0.0, 1.0) : 0.0;
    } else {
      sub = 'In tune — your deepest run yet';
      progress = 1.0;
    }

    final invite = _streakInvite();
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: _auraCard(scheme),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.local_fire_department_rounded,
                  size: 20,
                  color: on ? _accent : scheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  on
                      ? '$current day${current == 1 ? '' : 's'} in tune'
                      : again
                          ? 'Pick it back up'
                          : 'Start your streak',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: scheme.onSurface),
                ),
              ),
              // The stage is earned: shown while a streak runs.
              if (on)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: _accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(Radii.xl),
                  ),
                  child: Text(stage,
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: _accent)),
                ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.sm),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              backgroundColor: scheme.surfaceContainerHighest,
              valueColor: AlwaysStoppedAnimation<Color>(_accent),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(sub,
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant)),
              ),
              if (on && !alive)
                Text('Act today to keep it 🔥',
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: _accent))
              else if (on && longest > current)
                Text('Best: $longest',
                    style: TextStyle(
                        fontSize: 11.5, color: scheme.onSurfaceVariant)),
            ],
          ),
          // Not going today: one easy thing to do together, right here.
          if (!on || !alive) ...[
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                backgroundColor: _accent.withValues(alpha: 0.16),
                foregroundColor: _accent,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: invite.$3,
              icon: Icon(invite.$2, size: 17),
              label: Text(invite.$1),
            ),
          ],
        ],
      ),
    );
  }
}


/// "Peek at it" on a capsule I sealed: shows me the song + message, with a
/// reminder that only I can see them until it opens.
class _CapsulePeek extends StatefulWidget {
  const _CapsulePeek({
    required this.title,
    required this.artist,
    required this.message,
    required this.accent,
    required this.until,
  });

  final String title;
  final String artist;
  final String message;
  final Color accent;
  final DateTime? until;

  @override
  State<_CapsulePeek> createState() => _CapsulePeekState();
}

class _CapsulePeekState extends State<_CapsulePeek> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final a = widget.accent;
    final until = widget.until;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 6),
        TextButton.icon(
          style: TextButton.styleFrom(
              foregroundColor: a,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6)),
          onPressed: () => setState(() => _open = !_open),
          icon: Icon(
              _open
                  ? Icons.visibility_off_rounded
                  : Icons.visibility_rounded,
              size: 16),
          label: Text(_open ? 'Hide it again' : 'Peek at it'),
        ),
        AnimatedSize(
          duration: Motion.standard,
          curve: Curves.easeOutCubic,
          child: !_open
              ? const SizedBox(width: double.infinity)
              : Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: 4),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: a.withValues(alpha: 0.07),
                    borderRadius: BorderRadius.circular(Radii.md),
                    border: Border.all(color: a.withValues(alpha: 0.25)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                          until == null
                              ? 'Only you can see this until it opens'
                              : 'Only you can see this until '
                                  '${DateFormat('EEE, MMM d · h:mm a').format(until)}',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: a)),
                      if (widget.title.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Icon(Icons.music_note_rounded, size: 15, color: a),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                  widget.artist.isEmpty
                                      ? widget.title
                                      : '${widget.title} — ${widget.artist}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12.5,
                                      color: scheme.onSurface)),
                            ),
                          ],
                        ),
                      ],
                      if (widget.message.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(widget.message,
                            style: TextStyle(
                                fontSize: 13.5,
                                height: 1.4,
                                color: scheme.onSurface)),
                      ],
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}
